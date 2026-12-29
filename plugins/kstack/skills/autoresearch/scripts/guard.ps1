# PreToolUse hook for hosts without Git Bash. Same rules as guard.sh.
. "$PSScriptRoot/common.ps1"; $h = Read-Hook
if ($h.sid -notmatch '^[A-Za-z0-9_-]+$') { exit 0 }
$reg = "$ArHome/active/$($h.sid)"; if (-not (Test-Path $reg)) { exit 0 }
function Deny($m) { [Console]::Error.WriteLine("autoresearch: $m"); exit 2 }
if (-not $h.tool) { Deny 'hook 입력을 해석하지 못했습니다.' }
$state = ''; $phase = ''; $repo = ''; $trees = @(); $scope = @(); $hide = @((Format-Path $ArHome))
foreach ($l in Read-Rows $reg) { $k, $v = $l -split '=', 2; switch ($k) { state { $state = $v } phase { $phase = $v } repo { $repo = Format-Path $v } tree { $trees += Format-Path $v } scope { $scope += $v.ToLowerInvariant() } hide { $hide += Format-Path $v } } }
if ($h.tool -in 'Read', 'Edit', 'Write', 'NotebookEdit') {
  $p = Format-Path $h.path; if ($p -match '/\.\.(/|$)') { Deny "경로에 '..'를 쓸 수 없습니다." }
  foreach ($x in $hide) { if ($p -eq $x -or $p.StartsWith("$x/")) { Deny '실행기의 기록과 감사용 입력, 봉인 입력은 열람하거나 수정할 수 없습니다.' } }
  if ($h.tool -eq 'Read') { exit 0 }
  if ($repo -and -not $p.StartsWith("$repo/") -and ($p -match '/temp/claude/' -or $p.StartsWith('/tmp/'))) { exit 0 }
  foreach ($t in $trees) {
    if (-not $p.StartsWith("$t/")) { continue }; $rel = $p.Substring($t.Length + 1); if ($rel.StartsWith('.ar-report/')) { exit 0 }
    if ($phase -eq 'draft') { if ($rel.StartsWith('.autoresearch/')) { exit 0 }; Deny '승인 전에는 .autoresearch/ 안의 계약서와 평가 코드만 작성할 수 있습니다.' }
    if ($rel.StartsWith('.autoresearch/')) { Deny '승인된 계약서와 평가 코드는 수정할 수 없습니다.' }
    foreach ($s in $scope) { if ($rel -like $s) { exit 0 } }; Deny "계약서의 수정 범위를 벗어난 파일입니다: $rel"
  }
  Deny "실험용 worktree 밖의 파일은 수정할 수 없습니다: $trees"
}
function Test-Search($p) { # true if a search of $p (relative to the hook's cwd, cut at the first glob) reaches a hidden path
  $v = (Format-Path $p) -replace '/\*.*$', ''; if ("$p" -notmatch '^([/\\~]|[A-Za-z]:)') { if (-not $h.cwd) { return $true }; $v = (Format-Path $h.cwd) + '/' + $v }
  $o = New-Object Collections.Generic.List[string]; foreach ($s in $v -split '/') { if ($s -eq '..') { if ($o.Count) { $o.RemoveAt($o.Count - 1) } } elseif ($s -and $s -ne '.') { $o.Add($s) } }; $v = $(if ($v -match '^[a-z]:') { '' } else { '/' }) + ($o -join '/')
  foreach ($x in $hide) { if ($v -eq $x -or $v.StartsWith("$x/") -or $x.StartsWith($v.TrimEnd('/') + '/')) { return $true } }; $false
}
if ($h.tool -eq 'Grep' -and (Test-Search $(if ($h.path) { $h.path } else { '.' }))) { Deny '실행기의 기록이나 감사용 입력, 봉인 입력이 포함된 폴더는 검색할 수 없습니다. 검색할 폴더를 좁히십시오.' }
if ($h.tool -in 'Bash', 'PowerShell') {
  $low = ($h.text -replace '\\', '/').ToLowerInvariant()
  if ($low -match '(^|[^a-z0-9_./-])claude(\.exe|\.cmd)?["'']?\s+\S') { Deny 'claude를 다시 호출할 수 없습니다.' }
  foreach ($x in $hide) { $alt = if ($x -match '^([a-z]):/(.*)$') { "/$($Matches[1])/$($Matches[2])" } else { $x }; if ($low.Contains($x) -or $low.Contains($alt)) { Deny '실행기의 기록과 감사용 입력, 봉인 입력의 경로가 포함된 명령입니다.' } }
  foreach ($x in '.kstack', 'ar_home', 'core.hookspath', '--no-verify', 'claude_code_session_id') { if ($low.Contains($x)) { Deny '실행기의 설정을 우회하는 명령입니다.' } }
  if ($low -match '(^|[^a-z0-9_./-])(rg|[ef]?grep|findstr|select-string|sls)(\.exe)?\s') {
    foreach ($w in ($low -replace '\$\{home\}|\$home|\$env:userprofile', '~') -split '[\s"'';|&()=,]+') { if ($w -match '^([/.~]|[a-z]:)' -and $w -ne '/' -and (Test-Search $w)) { Deny "실행기의 기록이나 감사용 입력, 봉인 입력이 포함된 폴더는 검색할 수 없습니다: $w" } }
  }
  $free = '', 'status', 'diff', 'show', 'log', 'grep', 'blame', 'ls-files', 'ls-tree', 'cat-file', 'hash-object', 'rev-parse', 'rev-list', 'merge-base', 'describe', 'shortlog', 'show-ref', 'for-each-ref', 'version', 'help', 'restore', 'apply', 'check-ignore', '--version'
  $rest = $low; while ($rest -match '(^|[^a-z0-9_./-])git(\.exe)?["'']?((\s+(-c|--git-dir|--work-tree)\s+[^\s;|&]+|\s+-\S+)*)\s+([^\s;|&)"'']*)(.*)$') {
    $sub = $Matches[6]; $tail = $Matches[7]; $rest = $tail
    if ($sub -in $free) { continue }
    switch ($sub) {
      checkout { if ($tail -notmatch '^\s+(--|[^-\s]\S*\s+--)\s') { Deny "git checkout은 '-- <파일>' 형식만 쓸 수 있습니다." } }
      'cherry-pick' { if ($tail -notmatch '^\s+(-n|--no-commit)\s') { Deny 'git cherry-pick은 -n과 함께만 쓸 수 있습니다.' } }
      notes { if ($tail -notmatch '\s(show|list)(\s|$)') { Deny 'git notes는 조회만 할 수 있습니다.' } }
      default { Deny "실험 중에는 'git $sub'을 직접 실행할 수 없습니다. commit과 병합은 실행기가 수행합니다." }
    }
  }
  if ($low -match 'ar\.(sh|ps1)') { [void][IO.Directory]::CreateDirectory("$state/pulse"); Write-Text "$state/pulse/$([guid]::NewGuid())" "$($h.sid)`n" }
}
exit 0
