# UserPromptSubmit hook for hosts without Git Bash. Same rules as approve.sh.
. "$PSScriptRoot/common.ps1"; $h = Read-Hook; $p = $h.text.Trim(' ')
if ($h.sid -notmatch '^[A-Za-z0-9_-]+$') { exit 0 }
function Say($m) { [Console]::Out.WriteLine('{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"' + $m + '"}}'); exit 0 }
if ($p -ceq 'autoresearch 해제') {
  if (-not (Test-Path "$ArHome/active/$($h.sid)")) { exit 0 }; Remove-Item "$ArHome/active/$($h.sid)"
  Say 'autoresearch: 이 세션의 실험 제한을 해제했습니다. 실험을 재개하려면 ar.sh attach를 실행한 뒤 다시 승인받아야 합니다.'
}
if ($p -cnotmatch '^(승인|approve) ([0-9a-f]{6})$') { exit 0 }
$code = $Matches[2]; $pend = "$ArHome/pending/$code-$($h.sid)"
if (-not (Test-Path $pend)) { Say "autoresearch: 승인 코드 $($code)에 해당하는 계약서가 이 세션에 없습니다. 계약서가 바뀌었다면 새 코드로 승인받아야 합니다." }
$state = @(Read-Rows $pend)[0]; $hash = ''; $phase = 'run'; foreach ($l in Read-Rows "$state/vars") { if ($l.StartsWith('hash=')) { $hash = $l.Substring(5) } elseif ($l -eq 'phase=draft') { $phase = 'draft' } }
if (-not $hash.StartsWith($code)) { Say "autoresearch: 계약서가 바뀌어 승인 코드 $($code)를 쓸 수 없습니다." }
Write-Text "$state/approval" "hash=$hash`nsession=$($h.sid)`ntime=$(Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz')`n"
Write-Text "$ArHome/active/$($h.sid)" ("state=$state`nphase=$phase`n" + (Read-Text "$state/guard.list")); Remove-Item $pend
Say "autoresearch: 사용자가 계약서를 승인했습니다. $(if ($phase -eq 'draft') { 'ar.sh qualify를 실행하십시오.' } else { 'ar.sh status로 진행 상황을 확인하고 이어서 진행하십시오.' })"
