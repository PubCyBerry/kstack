# PreToolUse hook for hosts without Git Bash. Same rules as guard.sh.
. "$PSScriptRoot/common.ps1"; $h = Read-Hook
if ($h.sid -notmatch '^[A-Za-z0-9_-]+$') { exit 0 }
$reg = "$ArHome/active/$($h.sid)"; if (-not (Test-Path $reg)) { exit 0 }
function Deny($m) { [Console]::Error.WriteLine("autoresearch: $m"); exit 2 }
if (-not $h.tool) { Deny 'hook 입력을 해석하지 못했습니다.' }
$state = ''; $phase = ''; $swarm = $false; $repo = ''; $trees = @(); $scope = @(); $hide = @((Format-Path $ArHome))
foreach ($l in Read-Rows $reg) { $k, $v = $l -split '=', 2; switch ($k) { state { $state = $v } phase { $phase = $v } swarm { $swarm = $true } repo { $repo = Format-Path $v } tree { $trees += Format-Path $v } scope { $scope += $v.ToLowerInvariant() } hide { $hide += Format-Path $v } } }
if ($h.tool -in 'Read', 'Edit', 'Write', 'NotebookEdit') {
  $p = Format-Path $h.path; if ($p -match '/\.\.(/|$)') { Deny "경로에 '..'를 쓸 수 없습니다." }
  foreach ($x in $hide) { if ($p -eq $x -or $p.StartsWith("$x/")) { Deny '실행기의 기록과 감사용 입력, 봉인 입력은 열람하거나 수정할 수 없습니다.' } }
  if ($h.tool -eq 'Read') { exit 0 }
  if ($repo -and -not $p.StartsWith("$repo/") -and ($p -match '/temp/claude/' -or $p.StartsWith('/tmp/'))) { exit 0 }
  foreach ($t in $trees) {
    if (-not $p.StartsWith("$t/")) { continue }; $rel = $p.Substring($t.Length + 1); if ($rel.StartsWith('.ar-report/')) { exit 0 }
    if ($phase -eq 'draft') { if ($rel.StartsWith('.autoresearch/')) { exit 0 }; Deny '자격 시험을 통과하기 전에는 .autoresearch/ 안의 계약서와 평가 코드만 작성할 수 있습니다.' }
    if ($rel.StartsWith('.autoresearch/')) { Deny '승인된 계약서와 평가 코드는 수정할 수 없습니다.' }
    foreach ($s in $scope) { if ($rel -like $s) { exit 0 } }; Deny "계약서의 수정 범위를 벗어난 파일입니다: $rel"
  }
  Deny "실험용 worktree 밖의 파일은 수정할 수 없습니다: $trees"
}
$hiddenDir = '실행기의 기록이나 감사용 입력, 봉인 입력이 포함된 폴더'
function Resolve-Full($p, $from) { # an absolute path without . or .., relative to $from and cut at the first glob
  $v = Format-Path $p; if ("$p" -notmatch '^([/\\~]|[A-Za-z]:)') { $v = (Format-Path $from) + '/' + $v }
  $o = New-Object Collections.Generic.List[string]; foreach ($s in $v -split '/') { if ($s -match '[*?[{]') { break }; if ($s -eq '..') { if ($o.Count) { $o.RemoveAt($o.Count - 1) } } elseif ($s -and $s -ne '.') { $o.Add($s) } }; $(if ($v -match '^[a-z]:') { '' } else { '/' }) + ($o -join '/')
}
function Test-Under($p, $dirs) { foreach ($d in $dirs) { if ($p -eq $d -or $p.StartsWith("$d/")) { return $true } }; $false }
function Test-Search($p, $from = $h.cwd) { # true if $p is a hidden path, or a folder above or below one
  if (-not $from -and "$p" -notmatch '^([/\\~]|[A-Za-z]:)') { return $true }; $v = Resolve-Full $p $from; (Test-Under $v $hide) -or @($hide | Where-Object { $_.StartsWith($v.TrimEnd('/') + '/') }).Count -gt 0
}
function Deny-Main($w) { if ("$at".Contains('$')) { Deny '이동한 폴더를 확인할 수 없어 거부했습니다. cd에 실험용 worktree의 절대 경로를 사용하십시오.' }; Deny "기본 작업 폴더의 파일은 수정할 수 없습니다: $w" }
function Test-Main($p, $from) { # true if $p, relative to the folder the command runs in, is in the main checkout and not in an experiment worktree
  if (-not $repo -or $p -match '^([$&]|nul$)' -or (-not $from -and $p -notmatch '^(/|~|[a-z]:)')) { return $false }; $v = Resolve-Full $p $from; (Test-Under $v @($repo)) -and -not (Test-Under $v $trees) }
if ($h.tool -eq 'Grep' -and (Test-Search $(if ($h.path) { $h.path } else { '.' }))) { Deny "$($hiddenDir)는 검색할 수 없습니다. 검색할 폴더를 좁히십시오." }
if ($h.tool -in 'CronCreate', 'ScheduleWakeup', 'Bash', 'PowerShell', 'Monitor') {
  $low = ($h.text -replace $(if ($h.tool -eq 'PowerShell') { '\x60"' } else { '\\"' }), ' ' -replace '\\', '/').ToLowerInvariant(); $quoted = '("[^"]*"|''[^'']*'')'; $tick = [string][char]96
  if ($low -match '(승인|approve)\s+[0-9a-f]{6}([^0-9a-f]|$)|autoresearch\s+해제|approve\.(sh|ps1)') { Deny '승인은 사용자가 직접 입력한 문구로만 기록됩니다.' }
  if ($h.tool -in 'CronCreate', 'ScheduleWakeup') { exit 0 }
  foreach ($x in $hide) { $alt = if ($x -match '^([a-z]):/(.*)$') { "/$($Matches[1])/$($Matches[2])" } else { $x }; if ($low.Contains($x) -or $low.Contains($alt)) { Deny '실행기의 기록과 감사용 입력, 봉인 입력의 경로가 포함된 명령입니다.' } }
  foreach ($x in '.kstack', 'ar_home', 'core.hookspath', '--no-verify', 'claude_code_session_id') { if ($low.Contains($x)) { Deny '실행기의 설정을 우회하는 명령입니다.' } }
  $shell = '(^|[^a-z0-9_.-])((ba|z|da|k)?sh|powershell|pwsh|xargs|eval|source|iex|invoke-expression)(\.exe)?([^a-z0-9_]|$)'
  # A here-document is data unless a shell reads it or it holds a substitution that runs. Read-Hook turned its newlines into " ; ".
  $low = [regex]::Replace("$low ;", '(?<pre>[^;]*)<<-?\s*(?<q>["'']?)(?<tag>[a-z0-9_]+)["'']?(?<first>.*?) ; (?<body>.*?)(?<=;) ?\k<tag> ;', { param($m) $g = $m.Groups; $b = $g['body'].Value; $f = $g['first'].Value
      if ("$($g['pre'].Value) $f" -match $shell -or (-not $g['q'].Value -and ($b.Contains('$(') -or $b.Contains($tick)))) { "$($g['pre'].Value)<<$f ; $b ;" } else { "$($g['pre'].Value)<< text $f ;" } }) -replace ' ;$', ''
  # Text given to ar.sh options, search patterns, and echo is not a command. A substitution inside double quotes still runs, so it stays.
  $piped = $low -match '\|\s*([^|;&\s]*/)?((ba|z|da|k)?sh|powershell|pwsh|xargs|iex|invoke-expression)([^a-z0-9_]|$)'
  $scan = [regex]::Replace($low, "(--(?:approach|title|why|source|reason|hypothesis)[\s=]+|ar\.(?:sh|ps1)[""']?\s+(?:-c\s+(?:""[^""]*""|'[^']*'|\S+)\s+)?(?:note|assign\s+\d+)\s+|(?:rg|[ef]?grep|echo|printf)(?:\s+-\S+)*\s+)$quoted", { param($m) $k = $m.Groups[1].Value; $q = $m.Groups[2].Value
      $k + $(if ($k -match '--files|--regexp=' -or ($piped -and $k -match '^(echo|printf)')) { $q } elseif ($q[0] -eq '"' -and ($q.Contains('$(') -or $q.Contains($tick))) { " $($q.Trim('"')) " } else { ' text ' }) })
  # Simple assignments, such as w=/path; cd "$w", are filled in.
  foreach ($m in [regex]::Matches($scan, '(?:^|[;|&])\s*(?:export\s+)?\$?([a-z_][a-z0-9_]*)\s?=\s?(' + $quoted + '|[^\s;|&"'']+)')) { $v = $m.Groups[2].Value -replace '["'']', ''; if ($v -match '[$\x60]') { continue }; $k = $m.Groups[1].Value; $scan = [regex]::Replace($scan, ('\$(\{' + $k + '\}|' + $k + '(?![a-z0-9_]))'), { param($x) $v }) }
  if (($scan -replace '(--[a-z-]+[\s=]+|(rg|[ef]?grep)(\s+-\S+)*\s+)["'']?claude', ' ') -match '(^|[^a-z0-9_./-])claude(\.exe|\.cmd)?["'']?\s+[^\s;|&)]|(^|[;|&(])\s*claude(\.exe|\.cmd)?\s*($|[;|&)])') { Deny 'claude를 다시 호출할 수 없습니다.' }
  # gh changes the remote repository, so only its read commands are allowed.
  foreach ($m in [regex]::Matches($scan, '(?:^|[^a-z0-9_./-]|/bin/)gh(?:\.exe)?["'']?\s+([^;|]*)')) { $v = $m.Groups[1].Value
    $safe = if ($v -match '^api\s') { -not ($v -match '\s(-x|--method)[\s=]*(post|put|patch|delete)' -or ($v -match '\s(-f|--field|--raw-field|--input)' -and $v -notmatch '\s(-x|--method)[\s=]*get')) } else { $v -match '^(search|status|help|version|--version|auth\s+status|[a-z-]+\s+(list|view|diff|checks|status|watch|download|clone))([\s&]|$)' }
    if (-not $safe) { Deny '실험 중에는 gh로 원격 저장소를 변경할 수 없습니다.' } }
  # Paths: a folder that contains a hidden path, and changes to the main checkout.
  # Inside quotes > ; | & are text, except in bash -c "...", and in a POSIX shell * ? [ { ~ are not expanded.
  $bare = [regex]::Replace($scan, "((?:sh|powershell)(?:\.exe)?(?:\s+-\S+)*?\s+-c(?:ommand)?\s+)?$quoted", { param($m) $q = $m.Groups[2].Value; if ($m.Groups[1].Success) { "$($m.Groups[1].Value) ; $($q.Substring(1, $q.Length - 2)) ; " } elseif ($q -match '[>;|&]') { ' text ' } elseif ($h.tool -eq 'PowerShell') { $q } else { $q -replace '[*?[{~]', '_' } }); $at = "$($h.cwd)"
  foreach ($part in ($bare -replace '\$\{home\}|\$home|\$env:userprofile', '~') -split '[;|&]') {
    $walks = $part -match '(^|[^a-z0-9_./-])(rg|[ef]?grep|findstr|select-string|sls|cd|pushd|set-location|find)(\.exe)?\s'
    $writes = if ($part -match '(^|[^a-z0-9_./-])(rm|mv|cp|touch|tee|truncate|rsync|ln|dd|patch|(sed|perl)(\s+-\S+)*\s+(-[a-z]*i|--in-place)|(set|add|clear)-content|out-file|(remove|move|copy|new)-item)[^a-z]') { $Matches[2] } else { '' }; $tail = if ($writes) { $part.Substring($part.IndexOf($writes) + $writes.Length) } else { '' }
    foreach ($m in [regex]::Matches($part, '>+\s*["'']?([^>\s"'')]+)')) { if (Test-Main $m.Groups[1].Value $at) { Deny-Main $m.Groups[1].Value } }
    $into = ''; $cmdAt = '(^|[^a-z0-9_./-])'; if ($part -match "$cmdAt(curl|wget|iwr|invoke-webrequest)(\.exe)?\s") { $into = '-[a-z]*o|--output|--output-document|-outfile' }; if ($part -match "$($cmdAt)tar\s+(-?[a-z]*x|--extract|.*\s(-[a-z]*x|--extract))") { $into = '-c|--directory' }; if ($part -match "$($cmdAt)unzip\s") { $into = '-d' }
    if ($part -match "$cmdAt(cp|copy-item|expand-archive|mv|move-item|install|ln)\s") { $into = '-destination|-destinationpath|-t|--target-directory' }
    if ($into) { foreach ($m in [regex]::Matches($part, "\s(?:$into)[\s=]+[""']?([^\s""']+)")) { $w = $m.Groups[1].Value; if (-not $w.StartsWith('-') -and (Test-Main $w $at)) { Deny-Main $w } } }
    if ($part -match '^[\s(]*install\s+(.*)$') { $writes = 'install'; $tail = $Matches[1] }
    $words = @($part -split '[\s"''()=,<>\x60]+' | Where-Object { $_ })
    foreach ($w in $words) {
      if (($w -match '^([a-z]:/|/[^/]{2,}|~(/|$))' -or ($walks -and $w -match '^([/.~]|[a-z]:$)')) -and (Test-Search $w $at)) { Deny "$($hiddenDir)에는 접근할 수 없습니다: $w" }
    }
    if ($writes) { $words = @(($tail -replace '\d*>+\s*\S+', ' ') -split '[\s"''()=,\x60]+' | Where-Object { $_ }); $words = @($words | Where-Object { -not $_.StartsWith('-') }); if ($writes -in 'cp', 'copy-item', 'rsync', 'ln', 'install') { $words = @($words | Select-Object -Last 1) }; foreach ($w in $words) { if (Test-Main $w $at) { Deny-Main $w } } }
    if ($part -match '^[\s(]*(cd|pushd|set-location)\s+(.+)$') { $at = Resolve-Full ($Matches[2] -replace '["'')]', '').Trim() $at }
  }
  $free = '', 'status', 'diff', 'show', 'log', 'grep', 'blame', 'ls-files', 'ls-tree', 'cat-file', 'hash-object', 'rev-parse', 'rev-list', 'merge-base', 'describe', 'shortlog', 'show-ref', 'for-each-ref', 'ls-remote', 'version', 'help', 'check-ignore'
  $reads = '^(branch(\s+(--show-current|--list|--all|-a|-r|-v|-vv))*|worktree\s+list(\s+--porcelain)?|stash\s+(list|show)[^;|&]*|remote(\s+-v)?|config\s+(--get|--list|-l)[^;|&]*|tag(\s+(-l|--list)[^;|&]*)?|reflog(\s+show[^;|&]*)?)\s*($|[;|&)])'
  $rest = $scan; while ($rest -match "(^|[^a-z0-9_./-]|/(bin|cmd)/)git(\.exe)?[""']?(?<opts>(\s+(-c|--git-dir|--work-tree)\s+($quoted|[^\s;|&]+)|\s+-[^\s;|&)]*)*)(\s+(?<sub>[^-\s;|&)""'][^\s;|&)""']*)|(?=[\s;|&)]|$))(?<tail>.*)$") {
    $sub = "$($Matches.sub)"; $tail = $Matches.tail; $opts = $Matches.opts; $before = $scan.Substring(0, $scan.Length - $rest.Length) + $rest.Substring(0, $rest.IndexOf($Matches[0])); $rest = $tail
    if ("$sub$tail" -match $reads -or $sub -in $free) { continue }
    $at = "$($h.cwd)"; if ($before -match ".*(^|[^a-z0-9_./-])(cd|pushd|set-location)\s+(?<to>$quoted|[^\s;|&]+)") { $at = Resolve-Full ($Matches.to -replace '["'']', '') $at }
    foreach ($m in [regex]::Matches($opts, "\s-c\s+($quoted|\S+)")) { $v = $m.Groups[1].Value -replace '["'']', ''; if (-not $v.Contains('=')) { $at = Resolve-Full $v $at } }
    if ($sub -in 'clone', 'init') { # allowed for outside material, in a folder that is not part of this repository
      $m = @((($tail -split '[;|&]')[0] -replace '\d*>+\s*\S*|(--depth|--branch|--filter|--origin|-b|-c|-o|-j)\s+\S+', ' ') -split '[\s"''()]+' | Where-Object { $_ -and -not $_.StartsWith('-') }); $k = if ($sub -eq 'init') { 1 } else { 2 }
      if (-not $at -or (Test-Under (Resolve-Full $(if ($m.Count -ge $k) { $m[$k - 1] } else { '.' }) $at) @($repo))) { Deny "git $sub은 이 저장소 밖의 폴더를 대상으로만 실행할 수 있습니다." }; continue }
    # Outside material may be checked out in a temporary folder.
    if ($sub -in 'checkout', 'switch', 'fetch', 'pull', 'submodule' -and $opts -notmatch '--(git-dir|work-tree)' -and "$(Format-Path $at)/" -match '^([a-z]:)?(/.*)?/(tmp|temp|folders)/[^$]+$' -and -not (Test-Under (Format-Path $at) @($repo))) { continue }
    switch ($sub) {
      { $_ -in 'restore', 'apply' } { }
      checkout { if ($tail -notmatch '^\s+(--|[^-\s]\S*\s+--)\s') { Deny "git checkout은 '-- <파일>' 형식만 쓸 수 있습니다." } }
      'cherry-pick' { if ($tail -notmatch '^\s+(-n|--no-commit)\s') { Deny 'git cherry-pick은 -n과 함께만 쓸 수 있습니다.' } }
      notes { if ($tail -notmatch '\s(show|list)(\s|$)') { Deny 'git notes는 조회만 할 수 있습니다.' } }
      default { Deny "실험 중에는 'git $sub'을 직접 실행할 수 없습니다. commit과 병합은 실행기가 수행합니다." }
    }
    if ($sub -eq 'notes') { continue }
    # restore, apply, checkout --, and cherry-pick -n change files, so they must run inside an experiment worktree.
    if (-not $at) { Deny '명령을 실행하는 폴더를 확인하지 못했습니다.' }; if (-not (Test-Under (Format-Path $at) $trees)) { Deny "git $sub은 실험용 worktree 안에서만 실행할 수 있습니다: $trees" }
  }
  if ($swarm -and $h.agent -and $scan -match 'ar\.(?:sh|ps1)["'']?\s+(?:-c\s+(?:"[^"]*"|''[^'']*''|\S+)\s+)?["'']?(contract|attach|qualify|worker|assign|merge|finish|report|close)([^a-z]|$)') { Deny "조정자만 실행할 수 있는 명령입니다: $($Matches[1]). 작업자는 결과를 보고하고, 이 명령은 메인 에이전트가 실행합니다." }
  if ($low -match 'ar\.(sh|ps1)') { [void][IO.Directory]::CreateDirectory("$state/pulse"); Write-Text "$state/pulse/$([guid]::NewGuid())" "$($h.sid)`n" }
}
exit 0
