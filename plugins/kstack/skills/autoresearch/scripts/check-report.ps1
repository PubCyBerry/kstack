# Same checks as check-report.sh for hosts without Git Bash; both run check.js in a headless browser.
. "$PSScriptRoot/common.ps1"; function Die($m) { [Console]::Error.WriteLine("check-report: $m"); exit 1 }; function Say($m) { [Console]::Out.WriteLine($m) }
if ($args[0] -eq '--review') {
  $r = $args[1]; $h = & git hash-object $args[2]; if (-not (Test-Path $r)) { Die "검수 기록이 없습니다: $r" }; $t = Read-Text $r; if (-not $t.Contains($h)) { Die "검수 기록이 현재 보고서의 것이 아닙니다. 첫 줄에 보고서의 hash $($h)를 적으십시오." }
  $common = "$PSScriptRoot/../../write-document/references/research-report.md"; if (-not (Test-Path $common)) { Die "write-document skill이 필요합니다: $common" }
  $keys = @(Read-Rows $common | ForEach-Object { if ($_ -cmatch '^\| ([A-Z]\d+) ') { $Matches[1] } }) + @(Read-Rows "$PSScriptRoot/../references/report-rules.md" | ForEach-Object { if ($_ -cmatch '^\| ([A-Z]\d+) .*검수') { $Matches[1] } })
  $n = 0; foreach ($k in $keys) { if ($t -cmatch "(?m)^[-|* ]*$k[ :|]+통과") { continue }; $n++; if ($t -cmatch "(?m)^[-|* ]*$k[ :|].*$") { Say $Matches[0] } else { Say "$k 판정 없음" } }
  if ($n) { Die "검수에서 해결되지 않은 항목 $($n)개" }; Say '검수 통과'; exit 0
}
$html = $args[0]; if (-not $html -or -not (Test-Path $html)) { Die '사용법: check-report.ps1 <report.html> [--data <json>] [--shots <폴더>]' }; $data = ''; $shots = ''
for ($i = 1; $i -lt $args.Count; $i += 2) { switch ($args[$i]) { '--data' { $data = $args[$i + 1] } '--shots' { $shots = $args[$i + 1] } default { Die "알 수 없는 옵션: $($args[$i])" } } }
$B = $env:AR_BROWSER; if (-not $B) { $B = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1 }; if (-not $B) { Die 'Chrome이나 Edge가 필요합니다. 경로를 AR_BROWSER로 지정할 수 있습니다.' }
$tmp = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid()); [void][IO.Directory]::CreateDirectory($tmp); $abs = (Resolve-Path $html).ProviderPath
function Browse($name, $extra) { $p = New-Object Diagnostics.ProcessStartInfo $B, "--headless=new --disable-gpu --no-first-run --hide-scrollbars --force-prefers-reduced-motion --allow-file-access-from-files --user-data-dir=`"$tmp\$name`" $extra"; $p.UseShellExecute = $false; $p.RedirectStandardOutput = $true; $p.RedirectStandardError = $true; $p.StandardOutputEncoding = $utf8; $x = [Diagnostics.Process]::Start($p); $o = $x.StandardOutput.ReadToEndAsync(); [void]$x.StandardError.ReadToEndAsync(); if (-not $x.WaitForExit(90000)) { $x.Kill(); return '' }; $o.Result }
$expect = if ($data) { Read-Text $data } else { 'null' }; Write-Text "$tmp\check.html" ('<!doctype html><meta charset="utf-8"><body style="margin:0"><pre id="result"></pre><script type="text/plain" id="report">' + (Read-Text $abs).Replace('</script', '<\/script') + '</script><script>window.EXPECT=' + $expect + '</script><script>' + (Read-Text "$PSScriptRoot/check.js") + '</script>')
$uri = ([Uri]$abs).AbsoluteUri; if ($shots) {
  [void][IO.Directory]::CreateDirectory($shots); $s = (Resolve-Path $shots).ProviderPath; Get-ChildItem $s -File | Where-Object { $_.Name -match '^(1440-\d+|390|dark|demo)\.png$' } | Remove-Item; $page = "$(([Uri](Join-Path $PSScriptRoot 'shots.html')).AbsoluteUri)#src=$uri"; $high = Browse h "--window-size=1500,1000 --virtual-time-budget=8000 --dump-dom $page"
  function Screens($w) { $h = if ($high -match "HEIGHT $w (\d+);") { [int]$Matches[1] } else { 2000 }; [Math]::Min(12, [Math]::Ceiling($h / 2000)) }
  function Shot($n, $w, $scale, $scheme, $q) { [void](Browse "s$n" "--window-size=$w,2000 --force-device-scale-factor=$scale --blink-settings=preferredColorScheme=$scheme --virtual-time-budget=8000 --screenshot=`"$s\$n.png`" $page&$q") }
  $k = if ($high -match 'DEMO (\d+);') { [Math]::Min(4, [int]$Matches[1]) } else { 0 }; if ($k) { [void](Browse demo "--window-size=2724,$($k * 772 - 12) --force-device-scale-factor=0.6 --virtual-time-budget=12000 --screenshot=`"$s\demo.png`" $page&w=900&demo=$k") }
  $d = Screens 1440; $m = Screens 390; Shot 390 ($m * 402 - 12) 1 1 "w=390&from=0&n=$m"; Shot dark ($d * 1452 - 12) 0.5 0 "w=1440&from=0&n=$d"; for ($i = 1; $i -le $d; $i++) { Shot "1440-$i" 1440 1 1 "w=1440&from=$($i - 1)&n=1" }; Say "캡처: $s"
}
$out = Browse c "--window-size=1500,1000 --virtual-time-budget=60000 --dump-dom $(([Uri]"$tmp\check.html").AbsoluteUri)"; Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
if ($out -notmatch '(?s)<pre id="result">(.*?)CHECK-DONE (\d+)') { Die "브라우저에서 검사가 끝나지 않았습니다. $($out.Substring(0, [Math]::Min(300, $out.Length)))" }; $n = [int]$Matches[2]; if (-not $n) { Say '자동 검사 통과'; exit 0 }; Say ([Net.WebUtility]::HtmlDecode($Matches[1]).Trim()); Die "자동 검사 위반 $($n)건"
