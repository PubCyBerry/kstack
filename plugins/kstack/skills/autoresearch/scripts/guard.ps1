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
$hiddenDir = '실행기의 기록이나 감사용 입력, 봉인 입력이 포함된 폴더'
function Resolve-Full($p, $from) { # an absolute path without . or .., relative to $from and cut at the first glob
  $v = (Format-Path $p) -replace '/\*.*$', ''; if ("$p" -notmatch '^([/\\~]|[A-Za-z]:)') { $v = (Format-Path $from) + '/' + $v }
  $o = New-Object Collections.Generic.List[string]; foreach ($s in $v -split '/') { if ($s -eq '..') { if ($o.Count) { $o.RemoveAt($o.Count - 1) } } elseif ($s -and $s -ne '.') { $o.Add($s) } }; $(if ($v -match '^[a-z]:') { '' } else { '/' }) + ($o -join '/')
}
function Test-Under($p, $dirs) { foreach ($d in $dirs) { if ($p -eq $d -or $p.StartsWith("$d/")) { return $true } }; $false }
function Test-Search($p) { # true if $p is a hidden path, or a folder above or below one
  if (-not $h.cwd -and "$p" -notmatch '^([/\\~]|[A-Za-z]:)') { return $true }; $v = Resolve-Full $p $h.cwd; (Test-Under $v $hide) -or @($hide | Where-Object { $_.StartsWith($v.TrimEnd('/') + '/') }).Count -gt 0
}
function Test-Main($p) { if (-not $repo -or $p -notmatch '^(/|~|[a-z]:)') { return $false }; $v = Resolve-Full $p $h.cwd; (Test-Under $v @($repo)) -and -not (Test-Under $v $trees) }
if ($h.tool -eq 'Grep' -and (Test-Search $(if ($h.path) { $h.path } else { '.' }))) { Deny "$($hiddenDir)는 검색할 수 없습니다. 검색할 폴더를 좁히십시오." }
if ($h.tool -in 'Bash', 'PowerShell') {
  $low = ($h.text -replace '\\', '/').ToLowerInvariant(); $quoted = '("[^"]*"|''[^'']*'')'
  if ($low -match 'approve\.(sh|ps1)') { Deny '승인은 사용자가 직접 입력한 문구로만 기록됩니다.' }
  foreach ($x in $hide) { $alt = if ($x -match '^([a-z]):/(.*)$') { "/$($Matches[1])/$($Matches[2])" } else { $x }; if ($low.Contains($x) -or $low.Contains($alt)) { Deny '실행기의 기록과 감사용 입력, 봉인 입력의 경로가 포함된 명령입니다.' } }
  foreach ($x in '.kstack', 'ar_home', 'core.hookspath', '--no-verify', 'claude_code_session_id') { if ($low.Contains($x)) { Deny '실행기의 설정을 우회하는 명령입니다.' } }
  # Text given to ar.sh options and grep patterns is not a command. A substitution inside double quotes still runs, so it stays.
  $scan = [regex]::Replace($low, "(--(?:approach|title|why|source|reason|hypothesis)[\s=]+|ar\.(?:sh|ps1)[""']?\s+(?:-c\s+\S+\s+)?note\s+|(?:rg|[ef]?grep)(?:\s+-\S+)*\s+)$quoted", { param($m) $q = $m.Groups[2].Value; $m.Groups[1].Value + $(if ($q[0] -eq '"' -and ($q.Contains('$(') -or $q.Contains([string][char]96))) { " $($q.Trim('"')) " } else { ' text ' }) })
  if (($scan -replace '--[a-z-]+[\s=]+["'']?claude', ' ') -match '(^|[^a-z0-9_./-])claude(\.exe|\.cmd)?["'']?\s+\S') { Deny 'claude를 다시 호출할 수 없습니다.' }
  # Paths: a folder that contains a hidden path, and changes to the main checkout.
  foreach ($part in ($low -replace '\$\{home\}|\$home|\$env:userprofile', '~') -split '[;|&]') {
    $walks = $part -match '(^|[^a-z0-9_./-])(rg|[ef]?grep|findstr|select-string|sls|cd|pushd|set-location|find)(\.exe)?\s'
    $writes = if ($part -match '(^|[^a-z0-9_./-])(rm|mv|cp|touch|tee|truncate|sed\s+-i|(set|add|clear)-content|out-file|(remove|move|copy|new)-item)[^a-z]') { $Matches[2] } else { '' }
    foreach ($m in [regex]::Matches($part, '>+\s*["'']?([^>\s"'')]+)')) { if (Test-Main $m.Groups[1].Value) { Deny "기본 작업 폴더의 파일은 수정할 수 없습니다: $($m.Groups[1].Value)" } }
    $words = @($part -split '[\s"''()=,<>\x60]+' | Where-Object { $_ })
    foreach ($w in $words) {
      if (($w -match '^([a-z]:/|/[^/]{2,})' -or ($walks -and $w -match '^([/.~]|[a-z]:$)' -and $w -ne '/')) -and (Test-Search $w)) { Deny "$($hiddenDir)에는 접근할 수 없습니다: $w" }
      if ($writes -and ($writes -notin 'cp', 'copy-item' -or $w -eq $words[-1]) -and (Test-Main $w)) { Deny "기본 작업 폴더의 파일은 수정할 수 없습니다: $w" }
    }
  }
  $free = '', 'status', 'diff', 'show', 'log', 'grep', 'blame', 'ls-files', 'ls-tree', 'cat-file', 'hash-object', 'rev-parse', 'rev-list', 'merge-base', 'describe', 'shortlog', 'show-ref', 'for-each-ref', 'version', 'help', 'check-ignore', '--version'
  $reads = '^(branch(\s+(--show-current|--list|--all|-a|-r|-v|-vv))*|worktree\s+list(\s+--porcelain)?|stash\s+(list|show)[^;|&]*|remote(\s+-v)?|config\s+(--get|--list|-l)[^;|&]*|tag(\s+(-l|--list)[^;|&]*)?|reflog(\s+show[^;|&]*)?)\s*($|[;|&)])'
  $rest = $scan; while ($rest -match "(^|[^a-z0-9_./-])git(\.exe)?[""']?(?<opts>(\s+(-c|--git-dir|--work-tree)\s+($quoted|[^\s;|&]+)|\s+-\S+)*)\s+(?<sub>[^\s;|&)""']*)(?<tail>.*)$") {
    $sub = $Matches.sub; $tail = $Matches.tail; $opts = $Matches.opts; $before = $scan.Substring(0, $scan.Length - $rest.Length) + $rest.Substring(0, $rest.IndexOf($Matches[0])); $rest = $tail
    if ("$sub$tail" -match $reads -or $sub -in $free) { continue }
    switch ($sub) {
      { $_ -in 'restore', 'apply' } { }
      checkout { if ($tail -notmatch '^\s+(--|[^-\s]\S*\s+--)\s') { Deny "git checkout은 '-- <파일>' 형식만 쓸 수 있습니다." } }
      'cherry-pick' { if ($tail -notmatch '^\s+(-n|--no-commit)\s') { Deny 'git cherry-pick은 -n과 함께만 쓸 수 있습니다.' } }
      notes { if ($tail -notmatch '\s(show|list)(\s|$)') { Deny 'git notes는 조회만 할 수 있습니다.' } }
      default { Deny "실험 중에는 'git $sub'을 직접 실행할 수 없습니다. commit과 병합은 실행기가 수행합니다." }
    }
    if ($sub -eq 'notes') { continue }
    # restore, apply, checkout --, and cherry-pick -n change files, so they must run inside an experiment worktree.
    if (-not $h.cwd) { Deny '명령을 실행하는 폴더를 확인하지 못했습니다.' }; $at = Format-Path $h.cwd
    if ($before -match ".*(^|[^a-z0-9_./-])(cd|pushd|set-location)\s+(?<to>$quoted|[^\s;|&]+)") { $at = Resolve-Full ($Matches.to -replace '["'']', '') $at }
    if ($opts -match "\s-c\s+(?<to>$quoted|[^\s=]+)$") { $at = Resolve-Full ($Matches.to -replace '["'']', '') $at }
    if (-not (Test-Under $at $trees)) { Deny "git $sub은 실험용 worktree 안에서만 실행할 수 있습니다: $trees" }
  }
  if ($low -match 'ar\.(sh|ps1)') { [void][IO.Directory]::CreateDirectory("$state/pulse"); Write-Text "$state/pulse/$([guid]::NewGuid())" "$($h.sid)`n" }
}
exit 0
