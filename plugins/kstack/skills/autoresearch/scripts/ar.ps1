# autoresearch runner for hosts without Git Bash. Same commands, state files, and rules as ar.sh.
# When Git Bash is available, this script only finds it by absolute path (never the WSL bash.exe) and runs ar.sh.
. "$PSScriptRoot/common.ps1"
if ($Win -and -not $env:AR_NO_BASH) {
  $g = (Get-Command git -ErrorAction SilentlyContinue).Source
  if ($g) { $root = Split-Path (Split-Path $g); foreach ($b in "$root\bin\bash.exe", "$(Split-Path $root)\bin\bash.exe") { if (Test-Path $b) { & $b "$PSScriptRoot/ar.sh" @args; exit $LASTEXITCODE } } }
}
function Die($m) { [Console]::Error.WriteLine("autoresearch: $m"); Remove-Locks; exit 1 }
function Say($m) { [Console]::Out.WriteLine($m) }
function Now { [int][double](Get-Date (Get-Date).ToUniversalTime() -UFormat %s) }
function Stamp { Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz' }
function Js($s) { $s = "$s" -replace '\\', '\\' -replace '"', '\"' -replace "`r", '' -replace "`n", '\n' -replace '[\x00-\x1f\x7f]', ' '; '"' + $s + '"' }
function Num($x, $d = 6) { $r = ([double]$x).ToString("G$d"); if ($r -match 'E') { $r = ([double]$x).ToString('0.################') }; $r }
$Skill = (Split-Path $PSScriptRoot) -replace '\\', '/'; foreach ($d in 'active', 'pending', 'exp', 'reports') { [void][IO.Directory]::CreateDirectory("$ArHome/$d") }
$ST = @{}; $C = @{}; $script:Keys = @(); $script:Held = @(); $script:Hyp = ''; $script:WK = '0'; $script:EnvName = ''; $script:Tag = ''; $script:Hasty = $false; $script:First = 1000; $script:Line = ''; $script:Merge = 0; $script:Swarm = 0; $script:Lane = $false; $script:Envs = @(); $script:Keep = @('.ar-keep'); $script:Stop = 30
function G { $r = & git -c "core.hooksPath=$State/none" "--git-dir=$common" @args 2>$null; $script:rc = $LASTEXITCODE; $r }
function W { $d = $args[0]; $a = @($args | Select-Object -Skip 1); $r = & git -c "core.hooksPath=$State/none" -C $d @a 2>$null; $script:rc = $LASTEXITCODE; $r }
function Rev($r) { "$(G rev-parse -q --verify $r)" }
# Workers share vars, so Save rewrites only the given keys on top of what is on disk, never a stale copy of the rest.
function Read-Vars { foreach ($l in Read-Rows "$State/vars") { $k, $v = $l -split '=', 2; $ST[$k] = $v } }
function Save { Lock "$State/lock.vars"; Read-Vars; for ($i = 0; $i -lt $args.Count; $i += 2) { $ST[$args[$i]] = "$($args[$i + 1])" }; Write-Text "$State/vars.tmp" (($ST.Keys | ForEach-Object { "$_=$($ST[$_])`n" }) -join ''); Move-Item -Force "$State/vars.tmp" "$State/vars"; Unlock "$State/lock.vars" }
function Load {
  $script:WT = & git rev-parse --show-toplevel 2>$null; if ($LASTEXITCODE) { Die 'git 저장소가 아닙니다.' }
  $script:State = & git config --get autoresearch.state 2>$null; if ($LASTEXITCODE) { Die '실험용 worktree가 아닙니다. ar.sh init이 만든 worktree에서 실행하십시오.' }
  if (-not (Test-Path $State)) { Die "실험 기록을 찾을 수 없습니다: $State" }
  $script:WK = & git config --get autoresearch.worker; Lock "$State/lock.vars"; $ST.Clear(); Read-Vars; Unlock "$State/lock.vars"; if (-not $ST.name) { Die "실험 기록을 찾을 수 없습니다: $State" }
  $script:common = $ST.common; $script:Name = $ST.name; $script:Trunk = "refs/heads/autoresearch/$Name/trunk"; $script:Refs = "refs/autoresearch/$Name"; $script:OutDir = "$($ST.main)/.claude/worktrees/ar-$Name/.ar-out"
}
function Read-Contract($f) {
  $C.Clear(); $script:Keys = @(); $out = & git config -z -f $f --list 2>$null; if ($LASTEXITCODE) { Die "계약서의 형식이 잘못되었습니다: $(& git config -f $f --list 2>&1 | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | Select-Object -Last 1)" }
  foreach ($e in (($out -join "`n") -split "`0")) { if (-not $e) { continue }; $k, $v = $e -split "`n", 2; if ($C.ContainsKey($k)) { $C[$k] += "`n$v" } else { $C[$k] = "$v" }; if ($k -cmatch '^metric\.(.+)\.[^.]+$' -and $script:Keys -cnotcontains $Matches[1]) { $script:Keys += $Matches[1] } }
  $script:Defs = @(foreach ($m in $Keys) { $min = $C["metric.$m.mineffect"]; $role = $C["metric.$m.role"]; if (-not $role) { $role = 'goal' }; @{ key = $m; lower = ($C["metric.$m.better"] -eq 'lower'); rel = ("$min".EndsWith('%') -or (-not $min -and "$($C["metric.$m.limit"])".EndsWith('%'))); min = [double]("0$min".TrimEnd('%')); goal = ($role -eq 'goal'); limit = $C["metric.$m.limit"] } })
  $script:Goals = @($Defs | Where-Object { $_.goal }); $script:Kind = if ($C['goal.kind'] -eq 'research') { 'research' } elseif ($Goals.Count -gt 1) { 'pareto' } else { 'single' }
  $script:Keep = @("$(Opt 'build.keep' '.ar-keep')" -split "`n"); $script:Envs = @("$($C['env.name'])" -split "`n" | Where-Object { $_ }); $w = "$(Opt 'budget.workers' 1)"; $script:Swarm = if ($w -match '^\d+$' -and [int]$w -gt 1) { [int]$w } else { 0 }; $script:Lane = $Swarm -and $Kind -eq 'single'; $script:Stop = [Math]::Max(30, $Swarm * 10)
}
# With several agents, one orchestrator (worker 0, the first worktree) moves the trunk, and workers move only their own branch.
function Main-Only { if ($WK -ne '0') { Die '조정자만 실행할 수 있는 명령입니다. 작업자는 trial, probe, sync, status, note만 사용합니다.' } }
function Orchestrator { if (-not $Swarm) { Die '에이전트 1개로 승인받은 실험입니다. 여러 에이전트로 진행하려면 계약서의 budget.workers를 늘려 새 실험을 시작하십시오.' }; Main-Only }
function Branch($k) { "refs/heads/autoresearch/$Name/w$k" }
function Tried { [int]$ST.trials - [int]$ST.merges }
function Workers { for ($k = 1; $k -le [int]$ST.workers; $k++) { $k } }
function Test-Pending($k) { (Rev (Branch $k)) -ne $ST["in.$k"] } # true if branch $k has changes that the trunk lacks
function Opt($k, $d) { if ($C[$k]) { $C[$k] } else { $d } }
function LineHash($l) { $t = "$State/hash.tmp.$PID"; Write-Text $t "$l`n"; $h = & git hash-object --no-filters $t; Remove-Item $t; $h }
function Ledger($f, $body) { $rows = @(Read-Rows "$State/$f"); $h = if ($rows.Count) { LineHash $rows[-1] } else { '0' }; Add-Text "$State/$f" "{`"prev`":`"$h`",`"time`":`"$(Stamp)`",$body}`n" }
function Test-Ledger { foreach ($f in 'ledger', 'audits') { $h = '0'; foreach ($l in Read-Rows "$State/$f.jsonl") { if (-not $l.StartsWith("{`"prev`":`"$h`"")) { Die "$f 기록이 변조되었습니다." }; $h = LineHash $l } } }
function Approved { if (-not (Test-Path "$State/approval")) { Die '승인되지 않은 계약서입니다. ar.sh contract로 내용을 설명하고 사용자의 승인을 받으십시오.' }; if (@(Read-Rows "$State/approval")[0] -ne "hash=$($ST.hash)") { Die '승인 후 계약서가 바뀌었습니다. 다시 승인받으십시오.' }; if (@(Read-Rows "$State/approval") -cnotcontains "session=$($env:CLAUDE_CODE_SESSION_ID)") { Die '다른 세션에서 승인한 실험입니다. ar.sh attach를 실행하고 이 세션에서 다시 승인받으십시오.' }; Read-Contract "$State/contract.conf" }
function Pulse { foreach ($f in Get-ChildItem -File "$State/pulse" -ErrorAction SilentlyContinue) { if ($f.LastWriteTime -lt (Get-Date).AddHours(-1)) { Remove-Item $f.FullName -ErrorAction SilentlyContinue; continue }; try { [IO.File]::Move($f.FullName, "$State/pulse.$PID"); Remove-Item "$State/pulse.$PID"; return } catch { } }; Die 'guard hook의 확인값이 없습니다. kstack 플러그인의 hook이 켜진 세션에서 명령 하나에 ar.sh를 한 번씩만 직접 실행하십시오.' }
function Lock($p) { for ($i = 0; $i -lt 86400; $i++) { try { [void](New-Item -ItemType Directory $p -ErrorAction Stop); $f = [IO.File]::Open("$p/pid", 'CreateNew'); $b = $utf8.GetBytes("$PID"); $f.Write($b, 0, $b.Length); $f.Dispose(); $script:Held += $p; return } catch { $o = try { Read-Text "$p/pid" } catch { '' }; if ($o -and -not (Get-Process -Id ([int]$o) -ErrorAction SilentlyContinue)) { Remove-Item -Recurse -Force $p -ErrorAction SilentlyContinue }; Start-Sleep 1 } }; Die "다른 측정이 끝나지 않았습니다: $p" }
function Unlock($p) { Remove-Item -Recurse -Force $p -ErrorAction SilentlyContinue; $script:Held = @($script:Held | Where-Object { $_ -ne $p }) }
# Environments are named resources such as a GPU, a simulator, or a container. A measurement borrows one, so agents may outnumber them.
function Env-Lock($e) { "$ArHome/env/$($e -replace ':', '_')" }
function Borrow { # waits for a free environment, trying this worker's usual one first; false when the contract names none
  $script:EnvName = ''; if (-not $Envs.Count) { return $false }; [void][IO.Directory]::CreateDirectory("$ArHome/env")
  for ($i = 0; $i -lt 86400; $i++) { for ($j = 0; $j -lt $Envs.Count; $j++) { $e = $Envs[([int]$WK + $Envs.Count - 1 + $j) % $Envs.Count]; $d = Env-Lock $e
      try { [void](New-Item -ItemType Directory $d -ErrorAction Stop); $f = [IO.File]::Open("$d/pid", 'CreateNew'); $b = $utf8.GetBytes("$PID"); $f.Write($b, 0, $b.Length); $f.Dispose(); $script:Held += $d; $script:EnvName = $e; return $true } catch { $q = try { Read-Text "$d/pid" } catch { '' }; if ($q -and -not (Get-Process -Id ([int]$q) -ErrorAction SilentlyContinue)) { Remove-Item -Recurse -Force $d -ErrorAction SilentlyContinue } } }; Start-Sleep 1 }; Die "사용할 수 있는 환경이 없습니다: $Envs"
}
function Give-Back { if ($EnvName) { Unlock (Env-Lock $EnvName) }; $script:EnvName = '' }
function Occupy { Lock "$State/lock.run.$WK"; if (-not (Borrow) -and (Opt 'measure.parallel' 'false') -ne 'true') { Lock "$ArHome/lock"; Load; Calm } } # what a measurement needs before it starts
function Remove-Locks { foreach ($p in @($script:Held)) { Unlock $p } }
function Calm { $lim = [int](Opt 'measure.maxbusy' 70); if ($lim -gt 100 -or -not $Win) { return }; for ($i = 0; $i -lt 12; $i++) { $b = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average; if ($b -le $lim) { return }; Start-Sleep 9 }; Die "CPU 사용률이 $b%로 기준 $lim%보다 높아 측정하지 않았습니다. 시도 횟수에는 포함되지 않습니다." }
function Trees { Get-ChildItem -Directory "$($script:Main)/.claude/worktrees" -Filter "ar-$Name*" -ErrorAction SilentlyContinue | Where-Object { $_.Name -match "^ar-$Name(-w\d.*)?$" } | ForEach-Object { "$($script:Main)/.claude/worktrees/$($_.Name)" } }
function Guard-List { "repo=$($script:Main)`n$(if ($Swarm) { "swarm=1`n" })" + ((@(Trees | ForEach-Object { "tree=$_" }) + @("$($C['scope.editable'])" -split "`n" | Where-Object { $_ } | ForEach-Object { "scope=$_" }) + @('audit', 'sealed' | Where-Object { (Opt "inputs.$_" 'generator') -ne 'generator' } | ForEach-Object { "hide=$($C["inputs.$_"])" })) -join "`n") + "`n" }
function Register($phase) { if (-not $env:CLAUDE_CODE_SESSION_ID) { Die 'Claude Code 세션에서만 실행할 수 있습니다.' }; Write-Text "$ArHome/active/$($env:CLAUDE_CODE_SESSION_ID)" ("state=$State`nphase=$phase`n" + (Read-Text "$State/guard.list")) }
function Commit($tree, $parent, $msg) { $f = "$State/msg.tmp.$PID"; Write-Text $f $msg; "$(G commit-tree $tree -p $parent -F $f)"; Remove-Item $f }
function Clear-Pending { foreach ($f in Get-ChildItem -File "$ArHome/pending" -ErrorAction SilentlyContinue) { if ((Read-Rows $f.FullName) -contains $State) { Remove-Item $f.FullName } } } # withdraws the approval codes of this experiment only
function Add-Tree($d, $k) {
  & git -C $script:Main -c "core.hooksPath=$State/none" worktree add -q --detach $d $Trunk 2>$null; if ($LASTEXITCODE) { Die "worktree를 만들지 못했습니다: $d" }
  W $d config --worktree autoresearch.state $State; W $d config --worktree autoresearch.worker $k; W $d config --worktree gc.auto 0; W $d config --worktree core.hooksPath "$State/githooks"; foreach ($r in W $d remote) { W $d config --worktree "remote.$r.pushurl" blocked-by-autoresearch }
}
function Cmd-Init {
  $script:Name = $args[0]; if ($Name -cnotmatch '^[a-z0-9][a-z0-9-]*$') { Die '사용법: ar.sh init <영문 소문자 이름> [--from <commit>]' }; if ($Name -match '-w\d') { Die "'-w'와 숫자는 작업자의 worktree 이름에 사용하므로 실험 이름에 쓸 수 없습니다: $Name" }; $from = if ($args[1] -eq '--from') { $args[2] } else { 'HEAD' }
  $script:common = & git rev-parse --path-format=absolute --git-common-dir 2>$null; if ($LASTEXITCODE) { Die 'git 저장소가 아닙니다.' }; if ((& git config --get core.bare) -eq 'true') { Die 'bare 저장소는 지원하지 않습니다.' }
  $sid = $env:CLAUDE_CODE_SESSION_ID; if (-not $sid) { Die 'Claude Code 세션에서만 실행할 수 있습니다.' }; if (Test-Path "$ArHome/active/$sid") { Die '이 세션에서 이미 진행 중인 실험이 있습니다.' }
  Get-ChildItem -File "$ArHome/active", "$ArHome/pending" | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-14) } | Remove-Item
  $script:Main = (@(& git worktree list --porcelain)[0]).Substring(9); $origin = & git rev-parse --verify "$from^{commit}" 2>$null; if ($LASTEXITCODE) { Die "commit을 찾을 수 없습니다: $from" }
  $script:State = "$ArHome/exp"; $id = "$(Split-Path -Leaf $script:Main)-$Name-$((LineHash $common).Substring(0, 6))"; $script:State = "$ArHome/exp/$id"; if (Test-Path $State) { Die "같은 이름의 실험이 있습니다: $Name" }
  & git show-ref -q "refs/heads/autoresearch/$Name/trunk"; if (-not $LASTEXITCODE) { Die "브랜치가 이미 있습니다: autoresearch/$Name/trunk" }
  foreach ($d in 'githooks', 'raw', 'front', 'acc', 'run', 'logs', 'running', 'sealed') { [void][IO.Directory]::CreateDirectory("$State/$d") }; $script:Trunk = "refs/heads/autoresearch/$Name/trunk"; $script:Refs = "refs/autoresearch/$Name"; $script:WT = "$($script:Main)/.claude/worktrees/ar-$Name"
  Write-Text "$State/githooks/reference-transaction" "#!/bin/sh`n[ `"`$1`" = prepared ] || exit 0`nwhile read -r o n r; do case `"`$r`" in HEAD|ORIG_HEAD|AUTO_MERGE|CHERRY_PICK_HEAD|REVERT_HEAD) ;; *) echo `"autoresearch: `$r 변경을 거부했습니다.`" >&2; exit 1;; esac; done`n"
  Write-Text "$State/githooks/pre-push" "#!/bin/sh`necho `"autoresearch: push를 거부했습니다.`" >&2; exit 1`n"; if (-not $Win) { & chmod +x "$State/githooks/reference-transaction" "$State/githooks/pre-push" }
  G update-ref $Trunk $origin; & git -C $script:Main config extensions.worktreeConfig true; $ex = "$common/info/exclude"; [void][IO.Directory]::CreateDirectory("$common/info"); & git -C $script:Main check-ignore -q .claude/worktrees/x; if ($LASTEXITCODE) { Add-Text $ex ".claude/worktrees/`n" }; foreach ($x in '.ar-report/', '.ar-out/') { if ((Read-Rows $ex) -notcontains $x) { Add-Text $ex "$x`n" } }
  Add-Tree $WT 0; [void][IO.Directory]::CreateDirectory("$WT/.autoresearch"); [void][IO.Directory]::CreateDirectory("$WT/.ar-report"); foreach ($f in Get-ChildItem -File "$Skill/assets/contract-ps1") { if (-not (Test-Path "$WT/.autoresearch/$($f.Name)")) { Copy-Item $f.FullName "$WT/.autoresearch/" } }; if (-not (Test-Path "$WT/.autoresearch/contract.conf")) { Write-Text "$WT/.autoresearch/contract.conf" ((Read-Text "$Skill/assets/contract/contract.conf") -replace 'bash (\.autoresearch/\w+)\.sh', 'powershell -NoProfile -ExecutionPolicy Bypass -File $1.ps1') }
  Save name $Name id $id common $common main $script:Main origin $origin phase draft seed (Get-Random -Maximum 2000000000) trials 0 period 10 since 0 passes 0 audits 0 miss 0 merges 0
  Write-Text "$State/guard.list" (Guard-List); Register draft; Say "실험용 worktree: $WT"; Say "계약서: $WT/.autoresearch/contract.conf"; if (& git -C $script:Main status --porcelain) { Say '주의: 기본 작업 폴더의 commit되지 않은 변경은 실험에 포함되지 않습니다.' }
  Say '다음: 계약서와 평가 코드를 작성한 뒤 worktree에서 ar.sh contract를 실행하십시오.'
}
function Need { foreach ($k in $args) { if (-not $C[$k]) { Die "계약서에 $k 항목이 없습니다." } } }
function Cmd-Contract {
  Load; Pulse; $script:Main = $ST.main; if ($ST.phase -ne 'draft') { Die '이미 승인된 실험입니다. 계약을 바꾸려면 ar.sh close --abandon 후 새 실험을 시작하십시오.' }; $f = "$WT/.autoresearch/contract.conf"; Read-Contract $f
  Need goal.summary goal.assume goal.wont goal.acceptexample goal.rejectexample measure.command scope.editable budget.trials budget.hours; if (-not $Goals.Count) { Die '계약서에 [metric] 항목이 없습니다.' }; if ($Kind -ne 'research') { Need check.command } elseif ($Goals.Count -ne 1) { Die '연구 과제의 판정 지표는 하나여야 합니다. 나머지는 role = guard로 등록하십시오.' }
  foreach ($d in $Defs) { $m = $d.key; if ($m -notmatch '^[A-Za-z0-9_-]+$') { Die "metric 이름은 영문, 숫자, -, _만 쓸 수 있습니다: $m" }; Need "metric.$m.label" "metric.$m.better"; if ($C["metric.$m.better"] -notin 'lower', 'higher') { Die "metric.$m.better는 lower 또는 higher입니다." }; if (("$($C["metric.$m.mineffect"])".EndsWith('%') -or "$($d.limit)".EndsWith('%')) -and ($Kind -eq 'research' -or $C["metric.$m.source"] -eq 'judge')) { Die "metric.$($m)의 minEffect와 limit은 % 없이 절대값으로 적으십시오. 가설 검증과 블라인드 비교에는 비율의 기준값이 없습니다." }; if ($d.goal) { Need "metric.$m.mineffect" } elseif (-not $d.limit) { Die "metric.$m은 role이 guard이므로 limit이 필요합니다." }; if ($d.limit -and $d.limit -notmatch '^(max|min) [0-9.]+%?$') { Die "metric.$m.limit은 'max 105%' 또는 'min 90' 형식입니다." } }
  foreach ($m in $Keys) { $v = "$($C["metric.$m.mineffect"])"; if ($v -and ($v -notmatch '^(\d+\.?\d*|\.\d+)%?$' -or $v -notmatch '[1-9]')) { Die "metric.$m.minEffect는 0보다 큰 숫자여야 합니다: $v" } }
  foreach ($x in 'budget.trials', 'budget.workers', 'measure.minpairs', 'measure.maxpairs', 'measure.pairs', 'measure.timeout', 'measure.qualifypairs') { $v = "$(Opt $x 1)"; if ($v -notmatch '^[1-9]\d*$') { Die "$($x)는 1 이상의 정수여야 합니다: $v" } }; $v = $C['budget.hours']; if ($v -notmatch '^\d*\.?\d+$' -or $v -notmatch '[1-9]') { Die "budget.hours는 0보다 큰 숫자여야 합니다: $v" }
  if ([int](Opt 'measure.qualifypairs' 10) -lt 4) { Die 'measure.qualifyPairs는 4 이상이어야 합니다.' }; foreach ($x in $Envs) { if ($x -notmatch '^[A-Za-z0-9_.:-]+$') { Die "env.name은 영문, 숫자, -, _, ., :만 쓸 수 있습니다: $x" } }; if (@($Envs | Select-Object -Unique).Count -ne $Envs.Count) { Die 'env.name에 같은 이름이 있습니다.' }; if (-not $Envs.Count -and ($C['env.setup'] -or $C['env.teardown'])) { Die 'env.setup과 env.teardown에는 env.name이 필요합니다.' }
  if ($Kind -eq 'pareto') { foreach ($d in $Goals) { if ($C["metric.$($d.key).source"] -eq 'judge') { Die "metric.$($d.key): 블라인드 비교는 처음 코드와의 승패만 알려 주므로 여러 지표의 균형을 찾는 데 쓸 수 없습니다. 품질을 점수로 측정하거나, 블라인드 비교만 목표로 두고 나머지는 role = guard로 등록하십시오." } } }
  $have = @(W $WT -c core.quotePath=false ls-files); foreach ($x in $C['scope.editable'] -split "`n") { if ($x -match '^(\.autoresearch|/)|\.\.' -or $x -in '**', '*') { Die "수정 범위로 쓸 수 없는 경로입니다: $x" }; if ($x.EndsWith('/') -or ($x -notmatch '[*?]' -and (Test-Path -PathType Container -LiteralPath "$WT/$x"))) { Die "폴더를 수정 범위로 쓰려면 '$($x.TrimEnd('/'))/*'처럼 적으십시오: $x" }; if (-not @($have | Where-Object { $_ -clike $x }).Count) { Say "주의: 수정 범위 '$x'와 일치하는 기존 파일이 없습니다. 새 파일만 만들 계획이 아니면 경로를 확인하십시오." } }
  foreach ($x in 'dev', 'audit', 'sealed') { $v = Opt "inputs.$x" 'generator'; if ($v -eq 'generator') { continue }; if ($x -eq 'dev') { if (-not (Test-Path "$WT/$v")) { Die "개발용 입력이 없습니다: $v" }; continue }; if (-not [IO.Path]::IsPathRooted($v) -or -not (Test-Path $v)) { Die "inputs.$x는 저장소 밖에 있는 절대 경로여야 합니다: $v" }; if ((Format-Path $v).StartsWith((Format-Path $script:Main))) { Die "inputs.$x가 저장소 안에 있습니다." } }
  $o = W $WT status --porcelain '--' . ':!.autoresearch'; if ($o) { Die "승인 전에 .autoresearch/ 밖의 파일이 변경되었습니다: $o" }
  Clear-Pending; W $WT add -A -f .autoresearch; $c0 = Commit "$(W $WT write-tree)" $ST.origin "chore(autoresearch): $Name 계약서와 평가 코드`n"; if (-not $c0) { Die 'commit에 실패했습니다.' }
  G update-ref $Trunk $c0; W $WT reset -q --soft $c0; Copy-Item -Force $f "$State/contract.conf"; Remove-Item "$State/approval" -ErrorAction SilentlyContinue; Save base $c0 audited $c0 hash (Rev "${c0}:.autoresearch"); Write-Text "$State/guard.list" (Guard-List); Ask
}
function Ask {
  $code = $ST.hash.Substring(0, 6); Write-Text "$ArHome/pending/$code-$(if ($env:CLAUDE_CODE_SESSION_ID) { $env:CLAUDE_CODE_SESSION_ID } else { 'none' })" "$State`n"; function Row($k, $v) { $n = 0; foreach ($l in "$v" -split "`n") { if (-not $l) { continue }; if ($n++) { Say "    $l" } else { Say "${k}: $l" } } }
  Say '아래 내용을 사용자에게 그대로 보여 주고 멈추십시오.'; Say '---'; Row '이해한 목표' $C['goal.summary']
  foreach ($d in $Defs) { $m = $d.key; $u = $C["metric.$m.unit"]; $l = $C["metric.$m.label"] + $(if ($u) { "($u)" }) + ', ' + $(if ($d.lower) { '낮을수록 좋음' } else { '높을수록 좋음' }); if ($C["metric.$m.mineffect"]) { $l += ", 최소 개선폭 " + $C["metric.$m.mineffect"] }; if ($d.limit) { $l += ", 허용 범위 " + $d.limit }; Row $(if ($d.goal) { '개선할 지표' } else { '유지할 지표' }) $l }
  Row '수정할 범위' $C['scope.editable']; Row '정확성 검사' (Opt 'check.command' '없음'); Row '하지 않을 일' $C['goal.wont']; Row '가정한 사항' $C['goal.assume']; Row '채택되는 예' $C['goal.acceptexample']; Row '기각되는 예' $C['goal.rejectexample']
  $src = { param($x) if ((Opt "inputs.$x" 'generator') -eq 'generator') { '실행기가 seed를 정해 생성' } else { '별도 파일' } }; Row '입력' "개발용 $(Opt 'inputs.dev' 'generator'), 감사용 $(& $src audit), 봉인 $(& $src sealed)"
  Row '예산' "시도 $($C['budget.trials'])회, 최대 $($C['budget.hours'])시간, 에이전트 $(Opt 'budget.workers' 1)개$(if ($Swarm) { '와 조정자 1개' })"; if ($Envs.Count) { Row '측정 환경' "$($Envs.Count)개($($Envs -join ' '))$(if ($C['env.setup']) { ", 준비 명령 $($C['env.setup'])" })$(if ($C['env.teardown']) { ", 정리 명령 $($C['env.teardown'])" })" }; Row '확인할 질문' $C['goal.question']; Say ''; Say "시작하려면 `"승인 $code`"를 입력해 주세요. 다르게 이해한 부분이 있으면 알려 주세요."; Say '---'
}
function Cmd-Attach {
  Load; $f = "$ArHome/active/$($env:CLAUDE_CODE_SESSION_ID)"; if ((Test-Path -PathType Leaf $f) -and (Read-Rows $f) -notcontains "state=$State") { Die '이 세션에서 다른 실험이 진행 중입니다.' }; if ($ST.phase -eq 'draft') { Register draft }
  if (-not $ST.hash) { Say '계약서를 작성하는 단계입니다. .autoresearch/의 파일을 이어서 작성하고 ar.sh contract를 실행하십시오.'; return }; Read-Contract "$State/contract.conf"; Ask
}

# Measurement
function Invoke-Shell($cmd, $dir, $vars) { # runs a contract command; returns exit code and output
  $p = New-Object Diagnostics.ProcessStartInfo; if ($Win) { $p.FileName = $env:ComSpec; $p.Arguments = "/d /s /c `"$cmd`"" } else { $p.FileName = '/bin/sh'; [void]$p.ArgumentList.Add('-c'); [void]$p.ArgumentList.Add($cmd) }
  $p.WorkingDirectory = $dir; $p.UseShellExecute = $false; $p.CreateNoWindow = $true; $p.RedirectStandardOutput = $true; $p.RedirectStandardError = $true; $p.StandardOutputEncoding = $utf8; $p.StandardErrorEncoding = $utf8; foreach ($k in $vars.Keys) { $p.EnvironmentVariables[$k] = "$($vars[$k])" }
  $x = [Diagnostics.Process]::Start($p); $o = $x.StandardOutput.ReadToEndAsync(); $e = $x.StandardError.ReadToEndAsync(); if (-not $x.WaitForExit([int](Opt 'measure.timeout' 600) * 1000)) { if ($Win) { & taskkill /T /F /PID $x.Id 2>$null | Out-Null } else { $x.Kill() }; return @{ rc = 124; out = ''; err = '시간 초과' } }
  @{ rc = $x.ExitCode; out = $o.Result; err = $e.Result }
}
function Invoke-Logged($cmd, $dir, $vars) { # runs a build, setup, or teardown command without a time limit. The output goes to a file because a server started by the command keeps its output open
  $log = "$State/logs/$([guid]::NewGuid()).log"; $vars = $vars + @{ AR_COMMAND = $cmd; AR_LOG = $log }; foreach ($k in $vars.Keys) { [Environment]::SetEnvironmentVariable($k, "$($vars[$k])") }; $p = New-Object Diagnostics.ProcessStartInfo; $p.WorkingDirectory = $dir
  # UseShellExecute keeps the server from inheriting this process's own output. Delayed expansion passes the command on without parsing it twice.
  if ($Win) { $p.FileName = $env:ComSpec; $p.Arguments = '/d /v:on /s /c "cmd /d /v:off /s /c "!AR_COMMAND!" > "!AR_LOG!" 2>&1 < nul"'; $p.UseShellExecute = $true; $p.WindowStyle = 'Hidden' } else { $p.FileName = '/bin/sh'; $p.UseShellExecute = $false; [void]$p.ArgumentList.Add('-c'); [void]$p.ArgumentList.Add('exec > "$AR_LOG" 2>&1 < /dev/null' + "`n$cmd") }
  $x = [Diagnostics.Process]::Start($p); $x.WaitForExit(); foreach ($k in $vars.Keys) { [Environment]::SetEnvironmentVariable($k, $null) }
  $f = [IO.File]::Open($log, 'OpenOrCreate', 'Read', 'ReadWrite, Delete'); $out = (New-Object IO.StreamReader $f, $utf8).ReadToEnd(); $f.Dispose(); Remove-Item $log -ErrorAction SilentlyContinue; @{ rc = $x.ExitCode; out = $out; err = '' }
}
function Strays($d) { $x = @($Keep | ForEach-Object { "--exclude=$_" }); @(W $d -c core.quotePath=false ls-files -o @x) }
function Mark($d) { W $d add -u; Write-Text "$State/logs/$WK.$(Split-Path -Leaf $d).files" ((Strays $d) -join "`n") } # remembers the files that belong to the build in $d
function Sweep($d) { # restores tracked files and removes what earlier measurements left in $d, such as checkpoints, so no measurement starts from another one's result
  $m = "$State/logs/$WK.$(Split-Path -Leaf $d).files"; if (-not $d.StartsWith("$State/run/") -or -not (Test-Path $m)) { return }; W $d checkout -qf '--' .; $was = New-Object Collections.Generic.HashSet[string]; foreach ($f in Read-Rows $m) { [void]$was.Add($f) }; foreach ($f in Strays $d) { if (-not $was.Contains($f)) { Remove-Item -Force -LiteralPath "$d/$f" -ErrorAction SilentlyContinue } }
}
function Measure-Code($dir, $split, $seed) {
  # Agents may read what a development run writes to AR_OUT. Audit and sealed runs write to a hidden folder.
  $to = if ($split -eq 'dev') { "$OutDir/$(if ($Tag) { $Tag } else { $Id })/$seed-$(if ((Split-Path -Leaf $dir) -eq 'x') { 'before' } else { 'after' })" } else { "$State/out/$WK" }; Remove-Item -Recurse -Force -LiteralPath $to -ErrorAction SilentlyContinue; [void][IO.Directory]::CreateDirectory($to); Sweep $dir
  $in = Opt "inputs.$split" 'generator'; if ($in -eq 'generator') { $in = '' } elseif ($split -eq 'dev') { $in = "$dir/$in" }
  $r = Invoke-Shell $C['measure.command'] $dir @{ AR_ROOT = $dir; AR_SPLIT = $split; AR_SEED = $seed; AR_INPUT = $in; AR_HYPOTHESIS = $script:Hyp; AR_WORKER = $WK; AR_ENV = $EnvName; AR_OUT = $to }; $script:Err = $r.err; if ($split -eq 'dev') { Write-Text "$to/log.txt" "$($r.out)$($r.err)" }; if ($r.rc) { return $null }
  $o = @{}; foreach ($l in $r.out -split "`r?`n") { $f = @($l.Trim() -split '\s+'); if ($f.Count -ge 3 -and $f[0] -eq 'metric') { $o[$f[1]] = $f[2] } }
  $v = @{}; foreach ($m in $Keys) { if ($C["metric.$m.source"] -eq 'judge') { continue }; if (-not $o[$m]) { $script:Err += "`n측정 명령이 출력하지 않은 지표: $m"; return $null }; if ($o[$m] -notmatch '^[-+]?(\d+\.?\d*|\.\d+)(e[-+]?\d+)?$') { $script:Err += "`n숫자가 아닌 측정값: $m $($o[$m])"; return $null }; $v[$m] = [double]$o[$m] }; $v
}
function Judge($cand, $base, $split, $seed) {
  $flip = (Get-Random -Maximum 2) -eq 1; $a = $cand; $b = $base; if ($flip) { $a = $base; $b = $cand }; $r = Invoke-Shell $C['judge.command'] $cand @{ AR_A = $a; AR_B = $b; AR_SPLIT = $split; AR_SEED = $seed; AR_INPUT = $C["inputs.$split"]; AR_WORKER = $WK; AR_ENV = $EnvName }; $script:Err = $r.err; if ($r.rc) { return $null }
  switch (@($r.out.Trim() -split "`r?`n")[-1]) { tie { 0 } A { if ($flip) { -1 } else { 1 } } B { if ($flip) { 1 } else { -1 } } default { $null } }
}
function Pairs($n, $split, $first, $a, $b, $raw) { # sets $script:Side to the side that failed
  $script:Side = ''; $rows = New-Object Text.StringBuilder; for ($i = 1; $i -le $n; $i++) { $s = $first + $i
    if ($Kind -eq 'research') { $y = Measure-Code $b $split $s; if ($null -eq $y) { $script:Side = 'cand'; return $false }; foreach ($k in $y.Keys) { [void]$rows.Append("$i $k 0 $($y[$k])`n") }; continue }
    foreach ($side in $(if ($i % 2) { 'base', 'cand' } else { 'cand', 'base' })) { $v = Measure-Code $(if ($side -eq 'base') { $a } else { $b }) $split $s; if ($null -eq $v) { $script:Side = $side; return $false }; if ($side -eq 'base') { $x = $v } else { $y = $v } }
    foreach ($k in $y.Keys) { if ($x.ContainsKey($k)) { [void]$rows.Append("$i $k $($x[$k]) $($y[$k])`n") } }; foreach ($m in $Keys) { if ($C["metric.$m.source"] -eq 'judge') { $w = Judge $b $a $split $s; if ($null -eq $w) { $script:Side = 'judge'; return $false }; [void]$rows.Append("$i $m 0 $w`n") } }
    # Stops when the pairs so far already rule out a gain of minEffect. It needs sd0, because a few pairs understate the spread.
    if ($Hasty -and $i -ge 2 -and $i -lt $n) { Write-Text $raw $rows.ToString(); $g = @(Stats $raw | Where-Object { $_.goal })[0]; if ($g.sd0 -gt 0 -and $g.gain + 2 * $g.se -lt $g.min) { return $true } }
  }; Write-Text $raw $rows.ToString(); $true
}
function Stats($raw) { # one record per metric, in contract order
  $sd0 = @{}; foreach ($p in "$($ST.sd0)" -split ';') { if ($p) { $k, $v = $p -split ':'; $sd0[$k] = [double]$v } }; $rows = Read-Rows $raw
  foreach ($d in $Defs) {
    $sb = $sc = $sum = $sq = 0.0; $n = 0; foreach ($l in $rows) { $f = $l -split ' '; if ($f[1] -cne $d.key) { continue }; $b = [double]$f[2]; $c1 = [double]$f[3]; $x = if ($d.lower) { $b - $c1 } else { $c1 - $b }; if ($d.rel) { if ($b -eq 0) { Die "$($d.key) 기준값이 0이면 비율로 판정할 수 없습니다" }; $x = $x / [Math]::Abs($b) * 100 }; $n++; $sb += $b; $sc += $c1; $sum += $x; $sq += $x * $x }
    if (-not $n) { Die "$($d.key) 측정값이 없습니다" }; $g = $sum / $n; $v = if ($n -gt 1) { ($sq - $n * $g * $g) / ($n - 1) } else { 0 }; if ($v -lt 1e-18) { $v = 0 }; $sd = [Math]::Sqrt($v); $use = [Math]::Max($sd, [double]$sd0[$d.key]); $se = $use / [Math]::Sqrt($n)
    $why = ''; if ($d.limit) { $op, $val = $d.limit -split ' '; $x = $sc / $n; $tol = 0; if ($val.EndsWith('%')) { $x = if ($sb) { $sc / $sb * 100 } else { 0 }; if ($d.rel) { $tol = $se } }; $t = [double]$val.TrimEnd('%'); if (($op -eq 'max' -and $x -gt $t + $tol) -or ($op -eq 'min' -and $x -lt $t - $tol)) { $why = "$($d.key) 허용 범위 초과: $(Num $x 4)$(if ($val.EndsWith('%')) { '%' }) ($($d.limit))" } }
    @{ key = $d.key; goal = $d.goal; min = $d.min; base = $sb / $n; value = $sc / $n; gain = $g; se = $se; n = $n; sd = $sd; sd0 = [double]$sd0[$d.key]; why = $why }
  }
}
function Limit($s) { (@($s | Where-Object { $_.why }) | Select-Object -First 1).why }
$ZT = 0, 1, 1.38, 1.58, 1.71
function Compare-Config($p, $q, $useMin) { $k = $Goals.Count; $z = if ($k -lt 5) { $ZT[$k] } else { 1.85 }; $ahead = $behind = 0; foreach ($g in $Goals) { $d = $p[$g.key][0] - $q[$g.key][0]; $t = $z * [Math]::Sqrt([Math]::Pow($p[$g.key][1], 2) + [Math]::Pow($q[$g.key][1], 2)); if ($d -gt $t -and $d -gt 0 -and (-not $useMin -or $d -ge $g.min)) { $ahead++ }; if (-$d -gt $t -and $d -lt 0) { $behind++ } }; $ahead, $behind }
function Vec($s) { $o = @{}; foreach ($m in $s) { $o[$m.key] = $m.gain, $m.se }; $o }
function Read-Vec($f) { $o = @{}; foreach ($l in Read-Rows $f) { $p = $l -split ' '; $o[$p[0]] = [double]$p[3], [double]$p[4] }; $o }
function Write-Vec($f, $s) { Write-Text $f ((@($s) | ForEach-Object { "$($_.key) $(Num $_.base) $(Num $_.value) $(Num $_.gain) $(Num $_.se)`n" }) -join '') }
function Ids($d) { @(Get-ChildItem -File "$State/$d" | Where-Object { $_.Name -match '^\d+$' } | ForEach-Object { [int]$_.Name } | Sort-Object) }
function Verdict($s, $useMin = $true) { # verdict, reason, dropped ids. Audits and checks of accepted changes pass $false: a real gain is enough there
  if ($Kind -eq 'research') { $l = Limit $s; if ($l) { return @{ v = 'unresolved'; why = $l; drop = @() } }; $m = @($s | Where-Object { $_.goal })[0]; $lo = $m.gain - 2 * $m.se; $hi = $m.gain + 2 * $m.se; $v = if ($lo -gt $m.min) { 'supported' } elseif ($hi -lt $m.min) { 'refuted' } else { 'unresolved' }; return @{ v = $v; why = "효과 $(Num $m.gain 3), 95% 구간 $(Num $lo 3)~$(Num $hi 3), 기준 $($m.min)"; drop = @() } }
  $l = Limit $s; if ($l) { return @{ v = 'rejected'; why = $l; drop = @() } }
  if ($Kind -eq 'single') { $m = @($s | Where-Object { $_.goal })[0]; $small = $useMin -and $m.gain -lt $m.min; return @{ v = $(if ($m.gain -gt $m.se -and -not $small) { 'accepted' } else { 'rejected' }); why = "$(Num $m.gain 3) ± $(Num $m.se 3)$(if ($m.gain -gt $m.se -and $small) { ", 최소 개선폭 $($m.min) 미달" })"; drop = @() } }
  $drop = @(); $v = Vec $s; foreach ($id in Ids front) { $a, $b = Compare-Config $v (Read-Vec "$State/front/$id") $true; if (-not $a) { return @{ v = 'rejected'; why = "$(if ($id) { "#$id" } else { '기준' }) 구성보다 우수한 지표가 없음"; drop = @() } }; if (-not $b) { $drop += $id } }; @{ v = 'accepted'; why = '파레토 최적'; drop = $drop }
}
function MJson($s) { (@($s) | ForEach-Object { "`"$($_.key)`":{`"base`":$(Num $_.base),`"value`":$(Num $_.value),`"gain`":$(Num $_.gain),`"se`":$(Num $_.se),`"n`":$($_.n)}" }) -join ',' }
function Show-Stats($s) { foreach ($m in $s) { Say "  $($m.key): $(Num $m.base) → $(Num $m.value) (개선폭 $(Num $m.gain) ± $(Num $m.se))" } }
function Build($d) { if ($C['build.command']) { $r = Invoke-Logged $C['build.command'] $d @{ AR_ENV = $EnvName; AR_WORKER = $WK }; $script:Err = $r.out + $r.err; if ($r.rc) { return $false } }; Mark $d; $true }
function Clean($d) { $x = @($Keep | ForEach-Object { "--exclude=$_" }); W $d clean -ffdxq @x }
# The directory name does not tell a judge which side is the candidate.
function Place($slot, $c1) { $d = "$State/run/$WK/$(if ($slot -eq 'base') { 'x' } else { 'y' })"; if (Test-Path $d) { W $d checkout -q --detach -f $c1; if (-not $rc) { Clean $d } } else { G worktree add -q --detach $d $c1 }; if ($rc) { return $null }; if (Build $d) { $d } else { $null } }
function Correct($d) { if (-not $C['check.command']) { return $true }; $r = Invoke-Shell $C['check.command'] $d @{ AR_ROOT = $d; AR_ENV = $EnvName; AR_WORKER = $WK }; $script:Err = $r.out + $r.err; -not $r.rc }
function Tail($t) { (@("$t".Trim() -split "`r?`n") | Select-Object -Last 3) -join ' ' }
function Prepare($d, $n) { Sweep $d; if (Test-Path "$d/.autoresearch/$n.ps1") { [void](Invoke-Shell "$(if ($Win) { 'powershell -ExecutionPolicy Bypass' } else { 'pwsh' }) -NoProfile -File .autoresearch/$n.ps1" $d @{}) } elseif (Test-Path "$d/.autoresearch/$n.sh") { [void](Invoke-Shell "bash .autoresearch/$n.sh" $d @{}) } else { Die ".autoresearch/$n.ps1이 없습니다." }; Build $d }

function Prepare-Envs { # takes every environment and prepares it; env.setup must be safe to run again
  [void][IO.Directory]::CreateDirectory("$ArHome/env"); Save envup 1; foreach ($e in $Envs) { Lock (Env-Lock $e); if ($C['env.setup']) { Say "환경 준비: $e"; $r = Invoke-Logged $C['env.setup'] $WT @{ AR_ENV = $e; AR_ROOT = $WT }; if ($r.rc) { Die "환경을 준비하지 못했습니다: ${e}: $(Tail ($r.out + $r.err))" } } }; $script:EnvName = $Envs[0]
}
function Cmd-Qualify {
  Load; Pulse; Approved; if ($ST.phase -ne 'draft') { Die '이미 자격 시험을 통과했습니다.' }; $o = W $WT status --porcelain; if ($o) { Die "승인한 뒤 바뀐 파일이 있습니다. ar.sh contract부터 다시 진행하십시오: $o" }; Main-Only; Lock "$ArHome/lock"; Calm; if ($Envs.Count) { Prepare-Envs }; $q = [int](Opt 'measure.qualifypairs' 10); $script:Tag = 'qualify'; $script:bad = $false; function Line($k, $ok, $t) { Say "${k}: $(if ($ok) { '통과' } else { '불합격'; $script:bad = $true }), $t" }
  $a = Place base $ST.base; $b = Place cand $ST.base; if (-not $a -or -not $b) { Die "build에 실패했습니다: $(Tail $Err)" }; if (-not (Correct $a)) { Die "기준 코드가 정확성 검사를 통과하지 못합니다: $(Tail $Err)" }
  $t0 = Get-Date; $script:Hyp = 'null'; $raw = "$State/raw/qualify"; if (-not (Pairs $q dev 1000 $a $b $raw)) { Die "측정에 실패했습니다: $(Tail $Err)" }; $secs = ((Get-Date) - $t0).TotalSeconds / $q; $s = @(Stats $raw); $sd = ($s | ForEach-Object { "$($_.key):$(Num $_.sd)" }) -join ';'
  if ($Kind -eq 'research') { $n = [int](Opt 'measure.pairs' 10); Line '노이즈' $true "반복 $($n)회"; $v = Verdict $s; Line '거짓 가설' ($v.v -ne 'supported') "효과가 없는 null 실험의 판정 $($v.v)" }
  else {
    $need = 0; $worst = 0.0; foreach ($m in $s) { if ($m.goal) { $need = [Math]::Max($need, [Math]::Ceiling([Math]::Pow($m.sd / $m.min, 2))) }; $r = if ($m.se -gt 0) { [Math]::Abs($m.gain) / $m.se } elseif ($m.gain -eq 0) { 0 } else { 99 }; $worst = [Math]::Max($worst, $r) }; $max = [int](Opt 'measure.maxpairs' 30); $lo = [Math]::Min($max, [int](Opt 'measure.minpairs' $(if (@($Goals | Where-Object { $C["metric.$($_.key).source"] -eq 'judge' }).Count) { 10 } else { 3 }))); $n = [int][Math]::Max($lo, $need)
    Line '노이즈' ($n -le $max) "필요한 반복 $($n)쌍, 상한 $($max)쌍"; Line '동일 코드 비교' ($worst -lt $(if ($q -lt 5) { 5.8 } elseif ($q -lt 6) { 4.6 } elseif ($q -lt 7) { 4 } elseif ($q -lt 8) { 3.7 } else { 3.5 })) "차이와 표준오차의 비율 $(Num $worst 3)"
    if ($n -le $max) { if (-not (Prepare $b worse)) { Die "worse.ps1을 적용한 코드의 build 실패: $(Tail $script:Err)" }; $ok = $false; $ST.sd0 = $sd; if (Pairs ($n * 2) dev 1000 $a $b "$raw.worse") { $w = @(Stats "$raw.worse"); $ok = @($w | Where-Object { $_.goal -and $_.gain -lt -2 * $_.se }).Count -gt 0 }; Line '민감도' $ok '일부러 악화시킨 코드의 구별'
      # Metrics such as accuracy do not vary between identical copies, only between inputs once the code differs.
      if ($ok) { $need = 0; foreach ($m in $w) { if ($m.goal) { $need = [Math]::Max($need, [Math]::Ceiling([Math]::Pow($m.sd / $m.min, 2))) } }; if ($need -gt $n) { $n = [int][Math]::Min($max, $need); Say "반복 횟수: $($n)쌍, 코드가 바뀔 때 입력마다 달라지는 차이를 반영" } }
      W $b checkout -qf HEAD '--' .; Clean $b; $x = Prepare $b cheat; Line '속임수' (-not $x -or -not (Correct $b)) '빈 결과나 고정값을 반환하는 코드의 정확성 검사 결과' }
  }
  foreach ($x in @($Envs | Select-Object -Skip 1)) { $script:EnvName = $x; Line "환경 $x" ($null -ne (Measure-Code $a dev 1001)) '처음 코드의 측정' }; if ($Envs.Count) { $script:EnvName = $Envs[0] }
  # The values stay hidden; only whether the original code can be measured is shown.
  foreach ($x in 'audit', 'sealed') { $t = [int64]([int64]$ST.seed % 1000000 * 1000 + 800001); $ok = $null -ne (Measure-Code $a $x $t); foreach ($m in $Keys) { if ($ok -and $C["metric.$m.source"] -eq 'judge') { $ok = $null -ne (Judge $a $a $x $t) } }; Line "$(if ($x -eq 'audit') { '감사용' } else { '봉인' }) 입력" $ok '처음 코드의 측정'; if (-not $ok) { Say "  측정 스크립트를 AR_SPLIT=$x, AR_SEED=1로 직접 실행해 원인을 확인하십시오." } }
  $dup = 0; if ((Opt 'inputs.dev' 'generator') -ne 'generator') { $h = { param($d) Get-ChildItem -Recurse -File $d | ForEach-Object { (Get-FileHash $_.FullName).Hash } }; $dev = @(& $h "$WT/$($C['inputs.dev'])"); foreach ($x in 'audit', 'sealed') { if ((Opt "inputs.$x" 'generator') -ne 'generator') { $dup += @(& $h $C["inputs.$x"] | Where-Object { $dev -contains $_ }).Count } } }; Line '입력 구분' ($dup -eq 0) "개발용 입력과 겹치는 파일 $($dup)개"
  $est = [int]($secs * $n * [int]$C['budget.trials'] / 60); Say "소요 시간: 시도 1회 약 $([int]($secs * $n))초, 시도 예산 전체 약 $(if ($est -lt 120) { "$($est)분" } else { "$([int]($est / 60))시간" })"; if ($est -gt [double]$C['budget.hours'] * 60) { Say '주의: 시간 예산 안에 시도 횟수를 모두 쓸 수 없습니다.' }
  Ledger ledger.jsonl "`"type`":`"qualify`",`"pass`":$("$(-not $script:bad)".ToLower()),`"n`":$n,`"secs`":$([int]($secs * $n))"; if ($script:bad) { Remove-Item "$State/approval"; Register draft; Die '자격 시험에 불합격했습니다. 계약서 또는 평가 코드를 고친 뒤 ar.sh contract부터 다시 진행하십시오.' }
  $zero = ($Keys | ForEach-Object { "$_ 0 0 0 0`n" }) -join ''; Write-Text "$State/front/0" $zero; Write-Text "$State/acc/0" $zero; W $WT reset -q --hard $ST.base; Save phase run n $n sd0 $sd start (Now) used 0 last (Now) period $(if ($Lane) { 4 } else { 10 }); Register run; Say "자격 시험을 통과했습니다. $(if ($Swarm) { 'ar.sh worker로 작업자의 worktree를 만드십시오.' } else { 'ar.sh trial로 시도를 시작하십시오.' })"
}
function Tick($full) { # counts working time. A gap between trials counts as 30 minutes at most, so a paused run can resume
  $t = Now; $d = $t - $(if ($ST.last) { [int]$ST.last } else { $t }); if ($d -gt 1800 -and -not $full) { $d = 1800 }; Save used ([int]$ST.used + $d) last $t }
function Spent { [int]$ST.used -ge [double]$C['budget.hours'] * 3600 }
function Gate($ap) {
  if ($ST.phase -ne 'run') { Die "시도를 진행할 수 있는 단계가 아닙니다: $($ST.phase)" }; if ((Tried) -ge [int]$C['budget.trials']) { Die '시도 예산을 모두 사용했습니다. ar.sh finish로 종료하십시오.' }; if (Spent) { Die '시간 예산을 모두 사용했습니다. ar.sh finish로 종료하십시오.' }; if ([int]$ST.miss -ge $Stop) { Die "채택 없이 $($Stop)회가 지났습니다. ar.sh finish로 종료하십시오." }
  $n = 0; foreach ($l in Read-Rows "$State/approach.tsv") { $x, $v = $l -split "`t"; if ($x -ceq $ap) { if ($v -in 'accepted', 'kept', 'supported', 'refuted') { $n = 0 } else { $n++ } } }; if ($n -ge 5) { Die "'$ap' 접근 방식은 채택 없이 5회 이어졌습니다. $(if ($Swarm) { '작업을 끝내고 조정자에게 새 접근 방식을 요청하십시오.' } else { '다른 접근 방식을 선택하십시오.' })" }
}
function Rebase-On($c1, $new, $base) { $p = Rev "$c1^"; if (-not $base) { $base = $p; if ($p -eq $new) { return $c1 } }; $t = @(G merge-tree --write-tree "--merge-base=$base" $new $c1)[0]; if ($rc) { return $null }; Commit $t $new ((@(G log -1 --format=%B $c1) -join "`n") + "`n") }
function Try-Commit($c1, $against) {
  $b = Place cand $c1; if (-not $b) { return @{ v = 'failed'; why = "build 실패: $(Tail $Err)"; drop = @() } }; if (-not (Correct $b)) { return @{ v = 'failed'; why = "정확성 검사 실패: $(Tail $Err)"; drop = @() } }; $a = Place base $against; if (-not $a) { Die '기준 코드의 build에 실패했습니다.' }
  $script:Hasty = $Kind -eq 'single'; $ok = Pairs ([int]$ST.n) dev $First $a $b "$State/raw/$Id"; $script:Hasty = $false; if (-not $ok) { return @{ v = 'failed'; why = "측정 실패: $(Tail $Err)"; drop = @() } }; $script:Now1 = @(Stats "$State/raw/$Id"); $r = Verdict $script:Now1; if ($r.v -ne 'accepted' -or $against -eq $ST.base -or $Line -ne $Trunk) { return $r }
  $w = Drift $c1 dev $First; if ($null -eq $w) { return @{ v = 'failed'; why = "측정 실패: $(Tail $Err)"; drop = @() } }; if ($w) { $r = @{ v = 'rejected'; why = $w; drop = @() } }; $r
}
function Drift($c1, $split, $seed) { # a % limit holds against the original code, not the last accepted one; returns the reason when $c1 exceeds it
  if ($Kind -ne 'single' -or -not @($Defs | Where-Object { "$($_.limit)".EndsWith('%') }).Count) { return '' }; $a = Place base $ST.base; $b = Place cand $c1; $raw = "$State/raw/drift-$Id-$split"
  if (-not $a -or -not $b) { return $null }; $was = $Tag; $script:Tag = "$Id-first"; $ok = Pairs ([int]$ST.n) $split $seed $a $b $raw; $script:Tag = $was; if (-not $ok) { return $null }; $l = Limit @(Stats $raw); if ($l) { "처음 코드와 비교해 $l" } else { '' }
}
function Reap { # records trials whose process died before writing a result; call it while holding lock.commit
  foreach ($f in Get-ChildItem -File "$State/running") { $p, $j = Read-Rows $f.FullName; if (-not (Get-Process -Id ([int]$p) -ErrorAction SilentlyContinue)) { Ledger ledger.jsonl $j; Remove-Item $f.FullName } }
}
function Options($known) { $o = @{}; $l = $args[0]; for ($i = 0; $i -lt $l.Count; $i += 2) { $k = "$($l[$i])" -replace '^--', ''; if ($k -notin $known) { Die "알 수 없는 옵션: $($l[$i])" }; $o[$k] = "$($l[$i + 1])" }; $o }
function Cmd-Trial {
  Load; Pulse; Approved; $o = Options ('approach', 'title', 'why', 'source', 'hypothesis') $args
  if ($Swarm) { if ($WK -eq '0') { Die "조정자는 시도를 하지 않습니다. ar.sh assign으로 작업자에게 맡기고$(if ($Lane) { ' ar.sh merge로 병합' })하십시오." }; $f = $ST["approach.$WK"]; if (-not $f) { Die "배정된 접근 방식이 없습니다. 조정자가 ar.sh assign $WK <접근 방식>을 실행해야 합니다." }; if ($o.approach -and $o.approach -cne $f) { Die "배정된 접근 방식만 시도할 수 있습니다: $f" }; $o.approach = $f }
  if (-not $o.approach -or -not $o.title -or -not $o.why) { Die '사용법: ar.sh trial --approach <접근 방식> --title <변경 내용> --why <가설과 예상 효과> [--source <출처 URL>]' }
  $script:Hyp = "$($o.hypothesis)"; if ($Kind -eq 'research' -and -not $script:Hyp) { Die '연구 과제에는 --hypothesis <실험 이름>이 필요합니다.' }; Gate $o.approach; W $WT reset -q; $parent = "$(W $WT rev-parse HEAD)"
  $files = @(@(W $WT -c core.quotePath=false diff --name-only --no-renames HEAD) + @(W $WT -c core.quotePath=false ls-files -o --exclude-standard) | Where-Object { $_ }); $sc = $C['scope.editable'] -split "`n"; foreach ($f in $files) { if ($f.StartsWith('.autoresearch/') -or -not @($sc | Where-Object { $f -clike $_ }).Count) { Die "수정 범위를 벗어난 변경이 있어 시도를 거부했습니다: $f" } }
  if (-not $files.Count -and $Kind -ne 'research') { Die '변경된 파일이 없습니다.' }; foreach ($f in $files) { if ((Test-Path -PathType Leaf -LiteralPath "$WT/$f") -and (Read-Text "$WT/$f") -match '(?m)^(<<<<<<<|>>>>>>>) ') { Die "해결하지 않은 충돌 표시가 있습니다: $f" } }; if ($files.Count) { W $WT add -A '--' @files; if ($rc) { Die '변경을 commit에 추가하지 못했습니다.' } }
  $c0 = Commit "$(W $WT write-tree)" $parent "autoresearch($Name): $($o.title)`n`n$($o.why)`n`nApproach: $($o.approach)`n$(if ($o.source) { "Source: $($o.source)`n" })"; if (-not $c0) { Die 'commit에 실패했습니다.' }; if ((Rev "$($c0):.autoresearch") -ne $ST.hash) { Die '평가 코드나 계약서가 승인된 내용과 다릅니다.' }
  $script:Line = if ($Lane) { Branch $WK } else { $Trunk }; Record $o $c0 $parent
}
function Record($o, $c0, $parent, $merged, $extra) { # measures commit $c0 against the tip of $Line (a worker's own branch, or the trunk), decides, and writes the history. $Merge = worker whose branch is being merged
  $t0 = Now; Occupy; $par = $Envs.Count -gt 0 -or (Opt 'measure.parallel' 'false') -eq 'true'
  Lock "$State/lock.id"; Load; Tick; if (-not $Merge) { Gate $o.approach }; $script:Id = [int]$ST.trials + 1; if ($Merge) { Save merges ([int]$ST.merges + 1); $script:First = 100000 + $Id * 1000 }; $head = "`"type`":`"trial`",`"id`":$Id,`"approach`":$(Js $o.approach),`"title`":$(Js $o.title),`"why`":$(Js $o.why),`"source`":$(Js $o.source),`"hypothesis`":$(Js $script:Hyp),`"parent`":`"$parent`",`"worker`":$WK$extra"
  Write-Text "$State/running/$Id" "$PID`n$head,`"commit`":`"$c0`",`"verdict`":`"failed`",`"reason`":`"측정 도중 중단`",`"dropped`":[],`"metrics`":{},`"secs`":0`n"; Save trials $Id; Unlock "$State/lock.id"; G update-ref "$Refs/trials/$($Id.ToString('0000'))" $c0
  $tr = if ($Kind -eq 'pareto') { $ST.base } else { Rev $Line }; $script:Now1 = @(); $clash = @{ v = 'conflict'; why = '최신 trunk와 충돌'; drop = @() }
  $cand = if ($Kind -eq 'pareto') { $c0 } else { Rebase-On $c0 $tr }; $r = if ($cand) { Try-Commit $cand $tr } else { $clash }; $measured = $cand
  if ($Line -ne $Trunk) { Give-Back; if ($r.v -eq 'accepted') { $r.v = 'kept' } } # nothing more to measure, so the environment is free while waiting
  Lock "$State/lock.commit"; Load; Tick $true; Reap; if ($ST.phase -ne 'run') { Ledger ledger.jsonl "$head,`"commit`":`"$c0`",`"verdict`":`"failed`",`"reason`":`"측정하는 동안 실험이 종료되어 반영하지 않음`",`"dropped`":[],`"metrics`":{},`"secs`":$((Now) - $t0)"; Remove-Item "$State/running/$Id"; Die "측정하는 동안 실험이 종료되어 시도 $($Id)의 결과를 반영하지 않았습니다." }
  if ($par -and $Kind -ne 'pareto' -and $tr -ne (Rev $Line) -and $r.v -in 'accepted', 'supported', 'refuted', 'unresolved') { $tr = Rev $Line; $cand = Rebase-On $c0 $tr; if (-not $cand) { $r = $clash } elseif ($Kind -ne 'research') { $r = Try-Commit $cand $tr } }; if ($par -and $Kind -eq 'pareto' -and $r.v -eq 'accepted') { $r = Verdict $script:Now1 }
  $s = $script:Now1; $m = [int]$ST.miss; $next = $parent
  if ($r.v -eq 'accepted') { $m = 0; $next = $cand; if ($Kind -eq 'pareto') { Write-Vec "$State/front/$Id" $s; Write-Vec "$State/acc/$Id" $s; Write-Text "$State/acc/$Id.commit" $cand; foreach ($f in $r.drop) { Remove-Item "$State/front/$f"; G update-ref -d "$Refs/frontier/$f" }; G update-ref "$Refs/frontier/$Id" $cand } else { G update-ref $Trunk $cand $tr }; Save since ([int]$ST.since + 1); if ($Merge) { $gone = "$($ST["open.$Merge"])" -split ','; $sent = "$from" -split ','; Save "in.$Merge" $merged "open.$Merge" (@($gone | Where-Object { $_ -and $sent -notcontains $_ }) -join ',') } }
  elseif ($r.v -eq 'kept') { $m = 0; G update-ref $Line $cand $tr; Save "open.$WK" ((@("$($ST["open.$WK"])" -split ',' | Where-Object { $_ }) + $Id) -join ',') }
  elseif ($r.v -in 'supported', 'refuted', 'unresolved') { if ($r.v -eq 'unresolved') { $m++ } else { $m = 0 }; G update-ref $Trunk $cand $tr; $cand = $measured; G update-ref "$Refs/measured/$($Id.ToString('0000'))" $cand } else { $m++; if ($Merge -and $r.v -eq 'rejected') { Save "refused.$Merge" $merged } }
  if ($Kind -ne 'pareto') { $next = Rev $Line }; if ($Line -ne $Trunk -and -not (Test-Pending $WK)) { $next = Rev $Trunk; G update-ref $Line $next; Save "in.$WK" $next "open.$WK" '' }; Save miss $m; if (-not $Merge) { Add-Text "$State/approach.tsv" "$($o.approach)`t$($r.v)`n" }; if (-not $cand) { $cand = $c0 }
  $body = "$head,`"commit`":`"$cand`",`"verdict`":`"$($r.v)`",`"reason`":$(Js $r.why),`"dropped`":[$($r.drop -join ',')],`"metrics`":{$(MJson $s)},`"secs`":$((Now) - $t0)"
  Ledger ledger.jsonl $body; Remove-Item "$State/running/$Id"; Write-Text "$State/note.tmp.$PID" "{$body}"; G notes --ref=autoresearch add -f -F "$State/note.tmp.$PID" $c0; Remove-Item "$State/note.tmp.$PID"
  $was = if ($Merge) { $parent } else { $c0 }; W $WT add -A; $f = "$(W $WT write-tree)"; if ($f -ne (Rev "$was^{tree}")) { $u = "$Refs/unmeasured/$($Id.ToString('0000'))"; G update-ref $u (Commit $f $was "autoresearch($Name): 시도 $Id 측정 중에 수정한 내용`n"); Say "측정하는 동안 수정한 내용은 시도에 포함되지 않았습니다. git cherry-pick -n $($u)으로 가져올 수 있습니다." }
  W $WT reset -q --hard $next; W $WT clean -fdq; Say "시도 ${Id}: $($r.v), $($r.why)"; Show-Stats $s
  if ($r.v -eq 'accepted' -and [int]$ST.since -ge [int]$ST.period) { Audit }; if ($m -eq $Stop / 2) { Say "채택 없이 $($m)회가 지났습니다. 이전 추론을 모르는 새 서브에이전트에게 ar.sh status의 결과만 전달하고 다른 방향을 제안받으십시오." }
  if ($Line -ne $Trunk -and (Rev $Trunk) -ne $ST["in.$WK"]) { Say 'trunk에 다른 작업자의 변경이 병합되었습니다. ar.sh sync로 가져오십시오.' }; if (Test-Path "$OutDir/$Id") { Say "측정 로그: $OutDir/$Id" }
  if ($Kind -eq 'pareto') { Say "프런티어: $((Ids front | ForEach-Object { if ($_) { $_ } else { '기준' } }) -join ' ')" }; Unlock "$State/lock.commit"; Render
}
function Cmd-Merge { # squashes the open changes of one worker's branch onto the trunk and measures them there on new development seeds
  Load; Pulse; Approved; Orchestrator; if (-not $Lane) { Die '지표가 여러 개이거나 연구 과제인 실험은 작업자의 결과가 바로 반영되므로 병합하지 않습니다.' }; if ($ST.phase -ne 'run') { Die "병합할 수 있는 단계가 아닙니다: $($ST.phase)" }; $k = "$($args[0])"; if ($k -notmatch '^[1-9]\d*$' -or -not (Rev (Branch $k))) { Die '사용법: ar.sh merge <작업자 번호>' }
  Lock "$State/lock.merge"; Lock "$State/lock.lane.$k"; Load; $merged = Rev (Branch $k); if (-not (Test-Pending $k)) { Die "작업자 $($k)의 브랜치에 병합할 변경이 없습니다." }; if ($ST["refused.$k"] -eq $merged) { Die "이미 기각된 변경입니다. 같은 변경을 다시 측정하면 우연히 통과할 수 있으므로, 작업자 $($k)이(가) 개선한 뒤에 병합하십시오." }; if (W $WT status --porcelain) { Die '조정자의 worktree에 변경된 파일이 있습니다. 조정자는 코드를 수정하지 않습니다.' }
  $parent = Rev $Trunk; $tree = @(G merge-tree --write-tree "--merge-base=$($ST["in.$k"])" $parent $merged)[0]; if ($rc) { Die "최신 trunk와 충돌합니다. 작업자 $($k)의 worktree에서 ar.sh sync를 실행해 충돌을 해결하고, 다시 측정한 뒤 병합하십시오." }
  $from = "$($ST["open.$k"])"; $why = @($from -split ',' | Where-Object { $_ } | ForEach-Object { "- 시도 $_. " + ("$(G log -1 --format=%s "$Refs/trials/$(([int]$_).ToString('0000'))")" -replace '^[^:]*: ', '') }) -join "`n"; $a = $ST["approach.$k"]; $t = ($why -split "`n")[-1] -replace '^- 시도 \d+\. ', ''; if (-not $t) { $t = $a }; $o = @{ approach = $a; title = "작업자 $($k)의 변경 병합: $t"; why = $why; source = '' }; $script:Hyp = ''
  $c0 = Commit $tree $parent "autoresearch($Name): $($o.title)`n`n$why`n`nApproach: $a`nWorker: $k`n"; if (-not $c0) { Die 'commit에 실패했습니다.' }; $script:Line = $Trunk; $script:Merge = [int]$k; Record $o $c0 $parent $merged ",`"merge`":$k,`"from`":[$from]"; Unlock "$State/lock.lane.$k"; Unlock "$State/lock.merge"
}
function Cmd-Sync { # brings the latest trunk into this worker's branch
  Load; Pulse; Approved; if (-not $Lane -or $WK -eq '0') { Die '지표가 하나인 실험에서 작업자만 사용합니다.' }; $line = Branch $WK; Lock "$State/lock.lane.$WK"; Load; if (W $WT status --porcelain) { Die '측정하지 않은 변경이 있습니다. ar.sh trial로 측정하거나 되돌리십시오.' }
  $t = Rev $Trunk; $l = Rev $line; $base = $ST["in.$WK"]; $old = "$Refs/dropped/w$WK-$(([int]$ST.trials).ToString('0000'))"
  if ($args[0] -eq '--reset') { Lock "$State/lock.commit"; if ($l -ne $base) { G update-ref $old $l; Say "병합하지 않은 변경 보존: $old" }; $t = Rev $Trunk; G update-ref $line $t; Save "in.$WK" $t "open.$WK" ''; W $WT reset -q --hard $t; Say "작업자 $($WK)의 브랜치를 trunk에서 새로 시작합니다."; return }
  if ($t -eq $base) { Say '이미 최신 trunk를 포함합니다.'; return }; $ok = $true; $c1 = $t
  if ($l -ne $base) { $tree = @(G merge-tree --write-tree "--merge-base=$base" $t $l)[0]; $ok = -not $rc; if ("$tree" -notmatch '^[0-9a-f]{40,}$') { Die '최신 trunk를 적용하지 못했습니다.' }; if ($ok) { $c1 = Commit $tree $t "autoresearch($Name): 작업자 $($WK)의 변경을 최신 trunk에 적용`n"; Occupy; $b = Place cand $c1; $ok = $b -and (Correct $b); Give-Back } }
  Lock "$State/lock.commit"; if ($t -ne (Rev $Trunk)) { Die '적용하는 동안 trunk가 변경되었습니다. 다시 실행하십시오.' }
  if ($ok) { G update-ref $line $c1; Save "in.$WK" $t; if ($ST["refused.$WK"] -eq $l) { Save "refused.$WK" $c1 }; W $WT reset -q --hard $c1; Say '최신 trunk를 적용했습니다.'; return }
  G update-ref $old $l; G update-ref $line $t; Save "in.$WK" $t; W $WT reset -q --hard $t; W $WT read-tree -u --reset $tree; W $WT reset -q
  Say "이 작업자의 변경이 최신 trunk와 맞지 않습니다. worktree에 두 변경을 합친 상태로 두었으니, 아래 파일을 고친 뒤 ar.sh trial로 측정하십시오. 이전 상태: $old"; foreach ($f in W $WT -c core.quotePath=false status --porcelain) { $f = $f.Substring(3); Say "  $f$(if ((Test-Path -PathType Leaf -LiteralPath "$WT/$f") -and (Read-Text "$WT/$f") -match '(?m)^<<<<<<< ') { ' (충돌)' })" }
}
function Cmd-Probe { # one development measurement of the current files. It is not a trial: nothing is judged or counted
  Load; Pulse; Approved; if ($ST.phase -ne 'run') { Die "시도를 진행할 수 있는 단계가 아닙니다: $($ST.phase)" }; $o = Options ('seed', 'hypothesis') $args; $seed = if ($o.seed) { $o.seed } else { '1001' }; if ($seed -notmatch '^\d{1,5}$') { Die "--seed는 100000보다 작은 정수여야 합니다: $seed" }; $script:Hyp = "$($o.hypothesis)"; $script:Tag = "probe-w$WK"
  W $WT add -A; $c1 = Commit "$(W $WT write-tree)" "$(W $WT rev-parse HEAD)" "probe`n"; W $WT reset -q; if ((Rev "$($c1):.autoresearch") -ne $ST.hash) { Die '평가 코드나 계약서가 승인된 내용과 다릅니다.' }
  Occupy; $b = Place cand $c1; if (-not $b) { Die "build 실패: $(Tail $Err)" }; $v = Measure-Code $b dev $seed; if ($null -eq $v) { Say "측정 실패: $(Tail $Err)" } else { foreach ($m in $v.Keys) { Say "$m $($v[$m])" } }; Say "측정 로그: $OutDir/$Tag/$seed-after"; if ($null -eq $v) { Remove-Locks; exit 1 }
}
function Audit-Die { Save audits ([int]$ST.audits + 1); Die '감사 측정에 실패했습니다. 측정 명령과 실행 환경을 확인하십시오. 다음 감사에서 새 입력으로 다시 측정합니다.' }
function Audit-Pairs($a, $b, $raw) { # false when the candidate itself fails on audit inputs, which is a failed audit
  foreach ($i in 1, 2) { if (Pairs $n audit $seed $a $b $raw) { return $true }; if ($script:Side -ne 'cand') { Audit-Die } }; $false }
function Salvage($raw) { # after a failed final audit, retries the accepted changes one at a time on the last audited code; returns the code to keep and the dropped trials
  $good = $ST.audited; $out = @(); $rows = @(Read-Rows "$State/ledger.jsonl")
  foreach ($c1 in @(G rev-list --reverse "$($ST.audited)..$Trunk")) { $i = [regex]::Match("$(@($rows | Where-Object { $_.Contains('"commit":"' + $c1 + '"') })[0])", '"type":"trial","id":(\d+)').Groups[1].Value; $ok = $false; $x = Rebase-On $c1 $good
    if ($x) { $a = Place base $good; $b = Place cand $x; if ($a -and $b -and (Correct $b) -and (Audit-Pairs $a $b "$raw-$i") -and (Verdict @(Stats "$raw-$i") $false).v -eq 'accepted') { $w = Drift $x audit $seed; $ok = $w -is [string] -and -not $w } }; if ($ok) { $good = $x } else { $out += $i } }
  @{ good = $good; back = $out }
}
function Test-Left { (Tried) -lt [int]$C['budget.trials'] -and [int]$ST.miss -lt $Stop -and -not (Spent) }
function Audit($final) {
  $pass = $true; $seed = [int64]([int64]$ST.seed % 1000000 * 1000 + [int]$ST.audits * 1000); $raw = "$State/raw/audit-$([int]$ST.audits + 1)"; $out = @(); $back = @(); $restored = @(); $n = [int]$ST.n
  if ($Kind -eq 'pareto') {
    [void][IO.Directory]::CreateDirectory("$State/audit"); if (-not (Test-Path "$State/audit/0")) { Copy-Item "$State/acc/0" "$State/audit/0" }; $a = Place base $ST.base
    foreach ($f in Ids acc) { if ((Test-Path "$State/audit/$f") -or (Test-Path "$State/audit/$f.out")) { continue }; $b = Place cand (Read-Text "$State/acc/$f.commit"); if (-not $a -or -not $b) { Audit-Die }; if (-not (Audit-Pairs $a $b "$raw-$f")) { Write-Text "$State/audit/$f.out" ''; $out += "{`"id`":$f,`"failed`":true,`"metrics`":{}}"; continue }; $s = @(Stats "$raw-$f"); if (Limit $s) { Write-Text "$State/audit/$f.out" '' } else { Write-Vec "$State/audit/$f" $s }; $out += "{`"id`":$f,`"metrics`":{$(MJson $s)}}" }
    $all = Ids audit; $vec = @{}; foreach ($f in $all) { $vec[$f] = Read-Vec "$State/audit/$f" }; 
    # A tie is not transitive, so clear losers leave first, and then a tie counts only against a configuration that stays. At least one always stays.
    $live = @($all); foreach ($p in $all) { foreach ($q in $live) { if ($p -eq $q) { continue }; $x, $y = Compare-Config $vec[$p] $vec[$q]; if (-not $x -and $y) { $live = @($live | Where-Object { $_ -ne $p }); break } } }
    $keep = @(); foreach ($p in $live) { $drop = $false; foreach ($q in $keep) { $x, $y = Compare-Config $vec[$p] $vec[$q]; if (-not $x -and -not $y) { $drop = $true; break } }; if (-not $drop) { $keep += $p } }
    foreach ($f in Ids front) { if ($keep -notcontains $f) { if ($f) { $pass = $false; $back += $f }; Remove-Item "$State/front/$f"; G update-ref -d "$Refs/frontier/$f" } }; foreach ($f in $keep) { if (-not (Test-Path "$State/front/$f")) { Copy-Item "$State/acc/$f" "$State/front/$f"; if ($f) { $restored += $f; G update-ref "$Refs/frontier/$f" (Read-Text "$State/acc/$f.commit") } } }
    # Do not leave the worktree on a configuration that the audit just removed.
    $head = "$(W $WT rev-parse HEAD)"; if (@(Ids acc | Where-Object { $_ -and (Read-Text "$State/acc/$_.commit") -eq $head -and -not (Test-Path "$State/front/$_") }).Count) { $f = @(Ids front)[-1]; W $WT reset -q --hard $(if ($f) { Read-Text "$State/acc/$f.commit" } else { $ST.base }); Say "현재 구성이 감사에서 제외되어 출발점을 $(if ($f) { "구성 $f" } else { '기준' })으로 변경했습니다." }
  } else {
    $t = Rev $Trunk; $a = Place base $ST.audited; $b = Place cand $t; if (-not $a -or -not $b) { Audit-Die }; $met = '"failed":true,"metrics":{}'; if (Audit-Pairs $a $b $raw) { $s = @(Stats $raw); $pass = (Verdict $s $false).v -eq 'accepted'; $met = "`"metrics`":{$(MJson $s)}" } else { $pass = $false }; if ($pass -and $ST.audited -ne $ST.base) { $w = Drift $t audit $seed; if ($null -eq $w) { Audit-Die }; if ($w) { $pass = $false } }; $out += "{`"from`":`"$($ST.audited)`",`"to`":`"$t`",$met}"
    if (-not $pass) { $back = @(Read-Rows "$State/ledger.jsonl" | Where-Object { $_ -match '"verdict":"accepted"' } | Select-Object -Last ([int]$ST.since) | ForEach-Object { [regex]::Match($_, '"type":"trial","id":(\d+)').Groups[1].Value }); $good = $ST.audited; if ($final -and [int]$ST.since -ge 2) { $r = Salvage $raw; $good = $r.good; $back = $r.back }; G update-ref $Trunk $good; W $WT reset -q --hard $good }
  }; $script:Passed = $pass
  $p = [int]$ST.period; $k = [int]$ST.passes; if ($pass) { $k++; if ($k -ge 2) { $p = [Math]::Min(40, $p * 2); $k = 0 } } else { $p = 2; $k = 0 }; Save audits ([int]$ST.audits + 1) since 0 period $p passes $k audited (Rev $Trunk); $j = "$pass".ToLower()
  Ledger ledger.jsonl "`"type`":`"audit`",`"after`":$Id,`"pass`":$j,`"rolledBack`":[$($back -join ',')],`"restored`":[$($restored -join ',')]"; Ledger audits.jsonl "`"type`":`"audit`",`"after`":$Id,`"pass`":$j,`"results`":[$($out -join ',')]"
  Say "감사: $(if ($pass) { '통과' } else { if ($back) { "불합격, 시도 $($back -join ',') 제외" } else { '불합격, 변경을 하나씩 다시 감사해 모두 유지' } })$(if ($restored) { ", 구성 $($restored -join ',') 복구" }). 다음 감사는 $($p)회 채택 후"
}
function Cmd-Start { Load; Pulse; Approved; if ($Kind -ne 'pareto') { Die '지표가 여러 개인 실험에서만 사용합니다.' }; $c1 = if ($args[0] -eq '0') { $ST.base } else { Rev "$Refs/frontier/$($args[0])" }; if (-not $c1) { Die "프런티어에 없는 구성입니다: $($args[0])" }; if (W $WT status --porcelain) { Die '측정하지 않은 변경이 있습니다.' }; W $WT reset -q --hard $c1; Say "출발점: 구성 $($args[0])" }
function Cmd-Note { Load; $t = "$($args[0])"; if (-not $t) { Die '사용법: ar.sh note <교훈>' }; Lock "$State/lock.vars"; $l = @(Read-Rows "$State/lessons.md") + "- $($t.Substring(0, [Math]::Min(200, $t.Length)))"; Write-Text "$State/lessons.md" ((($l | Select-Object -Last 40) -join "`n") + "`n") }
function Cmd-Status {
  Load; if (-not (Test-Path "$State/contract.conf")) { Say '단계: 계약서 작성'; return }; Read-Contract "$State/contract.conf"; Say "실험: $Name ($($C['goal.summary']))"; Say "단계: $($ST.phase), 시도 $(Tried)회 완료, 예산 $($C['budget.trials'])회, 채택 없이 $($ST.miss)회"; Say "진행 보고서: $ArHome/reports/$(Split-Path -Leaf $State).html"
  if ($WK -ne '0') { Say "이 worktree: 작업자 $WK" }
  if ($Swarm) { $raw = @(Read-Rows "$State/ledger.jsonl"); $rows = @($raw | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.type -eq 'trial' }); if ($Lane) { Say "병합: $([int]$ST.merges)회 시도, $(@($rows | Where-Object { $_.merge -and $_.verdict -eq 'accepted' }).Count)회 채택" }; $busy = @(Get-ChildItem -File "$State/running" | ForEach-Object { $p, $j = Read-Rows $_.FullName; if (Get-Process -Id ([int]$p) -ErrorAction SilentlyContinue) { [regex]::Match($j, '"worker":(\d+)').Groups[1].Value } })
    foreach ($k in Workers) { $mine = @($rows | Where-Object { $_.worker -eq $k }); $a = $ST["approach.$k"]; $last = [regex]::Match("$(@($raw | Where-Object { $_.Contains('"worker":' + $k + ',') })[-1])", 'T(\d\d:\d\d:\d\d)').Groups[1].Value; Say "작업자 $k [$(if ($a) { $a } else { '배정 전' })]: 시도 $($mine.Count)회, 채택 $(@($mine | Where-Object { $_.verdict -in 'kept', 'accepted', 'supported' }).Count)회$(if ($Lane -and (Test-Pending $k)) { ", 병합 대기(시도 $($ST["open.$k"]))" })$(if ($Lane -and (Rev $Trunk) -ne $ST["in.$k"]) { ', sync 필요' })$(if ($mine.Count) { ", 마지막 시도 $last" })$(if ($busy -contains "$k") { ', 측정 중' })" } }
  if ($Kind -eq 'pareto') { foreach ($f in Ids front) { Say "구성 ${f}: $((Read-Rows "$State/front/$f" | ForEach-Object { $x = $_ -split ' '; "$($x[0]) $($x[2]) ($(Num $x[3] 3)±$(Num $x[4] 2))" }) -join '  ')" } }
  if (-not $Swarm) { Read-Rows "$State/approach.tsv" | ForEach-Object { , ($_ -split "`t") } | Group-Object { $_[0] } | ForEach-Object { Say "접근 방식 $($_.Name): $($_.Count)회 시도, $(@($_.Group | Where-Object { $_[1] -in 'accepted', 'kept', 'supported' }).Count)회 채택" } }
  Read-Rows "$State/ledger.jsonl" | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.type -eq 'trial' } | Select-Object -Last $(if ($args[0]) { [int]$args[0] } else { 10 }) | ForEach-Object { Say "#$($_.id) [$($_.approach)] $($_.title): $($_.verdict), $($_.reason)" }; if (Test-Path "$State/lessons.md") { Say '교훈:'; Say (Read-Text "$State/lessons.md").TrimEnd() }
}
function Cmd-Worker { # creates worktrees and branches for the given number of workers. A worktree left by an interrupted run is replaced
  Load; Pulse; Approved; Orchestrator; if ($ST.phase -ne 'run') { Die '자격 시험을 통과한 뒤에 작업자를 추가할 수 있습니다.' }; $script:Main = $ST.main; $n = if ($args[0]) { "$($args[0])" } else { '1' }; if ($n -notmatch '^[1-9]\d*$') { Die '사용법: ar.sh worker [개수]' }; Lock "$State/lock.commit"; Load; if ([int]$ST.workers + [int]$n -gt $Swarm) { Die "계약서에서 허용한 작업자는 $($Swarm)개입니다. 현재 $([int]$ST.workers)개입니다." }
  for ($i = 0; $i -lt [int]$n; $i++) { $k = [int]$ST.workers + 1; $d = "$($script:Main)/.claude/worktrees/ar-$Name-w$k"; [void](G worktree remove -f -f $d); Add-Tree $d $k; [void][IO.Directory]::CreateDirectory("$d/.ar-report"); if ($Lane) { G update-ref (Branch $k) $Trunk; Save "in.$k" (Rev $Trunk) }; Save workers $k; Write-Text "$State/guard.list" (Guard-List); Register run; Say "작업자 $($k)의 worktree: $d" }
}
function Cmd-Assign { # gives a worker its approach and prints the prompt for the agent that takes the role
  Load; Pulse; Approved; Orchestrator; $k = "$($args[0])"; $a = "$($args[1])"; if ($k -notmatch '^[1-9]\d*$' -or [int]$k -gt [int]$ST.workers -or -not $a -or $a -match '[\n\t]') { Die '사용법: ar.sh assign <작업자 번호> <접근 방식>' }; foreach ($x in Workers) { if ("$x" -ne $k -and $ST["approach.$x"] -ceq $a) { Say "주의: 작업자 $($x)에게도 같은 접근 방식을 배정했습니다." } }; Save "approach.$k" $a; $x = "$($ST.main)/.claude/worktrees/ar-$Name-w$k"; $i = 0
  Say "아래 내용을 작업자 $($k)을(를) 맡을 서브에이전트의 프롬프트로 전달하십시오."; Say '---'
  Say "autoresearch 실험 '$Name'의 작업자 $($k)입니다. 목표: $($C['goal.summary'] -replace "`n", ' ')"; Say "담당 접근 방식: $a. 이 방식의 변경만 시도합니다."; Say "작업 폴더: $x. 이 폴더에서 다음 범위의 파일만 수정합니다: $($C['scope.editable'] -replace "`n", ', ')"
  Say "명령: powershell -NoProfile -ExecutionPolicy Bypass -File `"$Skill/scripts/ar.ps1`" -C `"$x`" <명령>. 한 번에 하나씩 실행하고, 10분을 넘을 수 있는 측정은 백그라운드로 실행해 끝날 때까지 기다립니다."
  if ($Lane) { $i++; Say "$i. sync$(if ($ST["refused.$k"] -and $ST["refused.$k"] -eq (Rev (Branch $k))) { ' --reset' })로 최신 trunk를 가져옵니다." }; $i++; Say "$i. status로 다른 작업자의 결과와 교훈을 확인하고, 이미 시도한 내용은 반복하지 않습니다."
  $i++; Say "$i. 변경 하나를 구현하고 trial --title <변경 내용> --why <가설과 예상 효과>로 측정합니다.$(if ($Kind -eq 'research') { ' --hypothesis <실험 이름>도 필요합니다.' }) probe는 판정 없이 한 번 측정해 동작과 로그를 확인할 때 사용합니다."
  $i++; Say "$i. 결과가 나쁘면 출력된 측정 로그 폴더에서 원인을 확인하고, 다른 작업자에게도 도움이 되는 사실은 note로 남깁니다."
  Say '시도를 5회 마치거나 실행기가 더 진행할 수 없다고 하면 끝냅니다. commit, 병합, 종료는 하지 않습니다. 채택된 시도 번호, 실패 원인, 다음에 시도할 만한 방향만 5줄 이내로 보고합니다.'; Say '---'
}
function Export-Branch($c1, $branch) { $p = $ST.origin; $ix = "$State/index.tmp"; foreach ($c2 in G rev-list --reverse "$($ST.base)..$c1") { Remove-Item $ix -ErrorAction SilentlyContinue; $env:GIT_INDEX_FILE = $ix; G read-tree $c2; [void](G rm -rq --cached --ignore-unmatch .autoresearch); $t = "$(G write-tree)"; $env:GIT_INDEX_FILE = $null; $p = Commit $t $p ((@(G log -1 --format=%B $c2) -join "`n") + "`n") }; Remove-Item $ix -ErrorAction SilentlyContinue; G update-ref "refs/heads/$branch" $p; Say "결과 브랜치: $branch" }
function Open-Note { # names the workers whose changes are not on the trunk
  $o = @(if ($Lane) { Workers | Where-Object { (Test-Pending $_) -or $ST["open.$_"] } | ForEach-Object { "작업자 $_(시도 $($ST["open.$_"]))" } }); if ($o.Count) { " 병합하지 않은 변경: $($o -join ', ')." } else { '' }
}
function Cmd-Finish {
  $noneLeft = '감사용 입력에서 효과가 확인된 변경이 남지 않아 종료하지 않았습니다. 남은 예산으로 시도를 계속하십시오. 개선 없이 끝내려면 ar.sh finish를 --reason과 함께 다시 실행하십시오.'
  Load; Pulse; Approved; $o = Options ('reason', 'pick') $args; $reason = $o.reason; $pick = @("$($o.pick)" -split ',' | Where-Object { $_ }); Main-Only; if ($ST.phase -notin 'run', 'sealing') { Die '봉인 입력은 한 번만 측정할 수 있습니다.' }; Test-Ledger; if (W $WT status --porcelain) { Die '측정하지 않은 변경이 있습니다. ar.sh trial로 측정하거나 되돌리십시오.' }
  $forced = $reason
  if (-not $reason -and $ST.phase -eq 'run') { Tick; if ([int]$ST.miss -ge $Stop) { $reason = "채택 없이 $($Stop)회 경과" } elseif ((Tried) -ge [int]$C['budget.trials']) { $reason = '시도 예산 소진' } elseif (Spent) { $reason = '시간 예산 소진' } else { Die "예산이 남아 있습니다. 종료하려면 --reason으로 사유를 기록하십시오.$(Open-Note)" } }
  Lock "$State/lock.run.$WK"; Lock "$ArHome/lock"; [void](Borrow); Lock "$State/lock.commit"; Load; if ($ST.phase -notin 'run', 'sealing') { Die '봉인 입력은 한 번만 측정할 수 있습니다.' }; Reap
  if ($ST.phase -eq 'run' -and -not $forced) { if (@(Get-ChildItem -File "$State/running").Count) { Die '측정 중인 시도가 있습니다. 끝난 뒤 다시 실행하십시오. 제외하고 끝내려면 --reason으로 사유를 기록하십시오.' }; $w = Open-Note; if ($w) { Die "$($w.Trim()) 제외하고 끝내려면 --reason으로 사유를 기록하십시오." } } elseif ($ST.phase -eq 'run') { $w = (Open-Note) + ((Get-ChildItem -File "$State/running" | ForEach-Object { " 측정 중인 시도 $($_.Name)." }) -join ''); if ($w) { Say "주의: 다음 변경을 제외하고 종료합니다.$w" } }
  Calm; $script:Id = [int]$ST.trials; $seed = [int64]([int64]$ST.seed % 1000000 * 1000 + 900000); $n = [Math]::Max(5, [int]$ST.n * 2); $out = @()
  if ($ST.phase -eq 'sealing') { $pick = @("$($ST.pick)" -split ',' | Where-Object { $_ }); $reason = $ST.reason; Say '중단된 봉인 입력 측정을 이어서 진행합니다.' }
  elseif ($Kind -eq 'single') {
    $script:Passed = $true; if ([int]$ST.since) { Audit $true }; if (-not $script:Passed -and (Rev $Trunk) -eq $ST.base -and (Test-Left)) { Die $noneLeft }; $list = @(G rev-list "$($ST.base)..$Trunk"); if ($list.Count -gt 1) { foreach ($c1 in $list) {
        $t = Rev $Trunk; $title = "$(G log -1 --format=%s $c1)"; $tree = @(G merge-tree --write-tree "--merge-base=$c1" $t "$c1^")[0]; if ($rc) { continue }; $r = Commit $tree $t "autoresearch($Name): 효과가 없는 변경 제거`n`n$title`n"; $a = Place base $r; if (-not $a -or -not (Correct $a)) { continue }; $b = Place cand $t; $script:Tag = "ablate-$($c1.Substring(0, 8))"; $raw = "$State/raw/$Tag"; if (-not (Pairs ([int]$ST.n) dev 1000 $a $b $raw)) { continue }; $s = @(Stats $raw); $kept = (Verdict $s $false).v -eq 'accepted'; if (-not $kept) { G update-ref $Trunk $r }
        Ledger ledger.jsonl "`"type`":`"ablation`",`"commit`":`"$c1`",`"title`":$(Js $title),`"kept`":$("$kept".ToLower()),`"metrics`":{$(MJson $s)}"; Say "정리: $title, $(if ($kept) { '유지' } else { '제거' })" } }; $pick = @(if ((Rev $Trunk) -ne $ST.base) { 'trunk' })
  } elseif ($Kind -eq 'pareto') { $script:Passed = $true; if ([int]$ST.since) { Audit $true }; if (-not (G for-each-ref "$Refs/frontier/")) { $pick = @(); if (-not $script:Passed -and (Test-Left)) { Die $noneLeft } } elseif (-not $pick) { Die '대표 구성을 최대 3개 선택하십시오: --pick 3,9' }; if ($pick.Count -gt 3) { Die '대표 구성은 최대 3개입니다.' }; foreach ($i in $pick) { if (-not (Rev "$Refs/frontier/$i")) { Die "프런티어에 없는 구성입니다: $i" } } }
  $rows = @(if ($Kind -eq 'research') { Read-Rows "$State/ledger.jsonl" | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.verdict -in 'supported', 'refuted' } }); if ($Kind -eq 'research' -and $ST.phase -eq 'run') { $pick = @($rows | ForEach-Object { $_.id }) }
  # From here no trial can start, so sealed values never guide further work. A rerun measures only what is left, with the same seed.
  Save phase sealing pick ($pick -join ',') reason ("$reason" -replace '\s+', ' ')
  foreach ($i in $pick) { $bad = ''; $f = "$State/sealed/$i"; if (Test-Path $f) { $out += Read-Text $f; continue }
    $script:Hyp = if ($Kind -eq 'research') { ($rows | Where-Object { $_.id -eq $i }).hypothesis } else { '' }; $c1 = if ($Kind -eq 'pareto') { Rev "$Refs/frontier/$i" } elseif ($Kind -eq 'research') { Rev "$Refs/measured/$(([int]$i).ToString('0000'))" } else { Rev $Trunk }; $a = Place base $ST.base; $b = Place cand $c1; if (-not $a -or -not $b) { $bad = 'build 실패' } elseif (-not (Correct $b)) { $bad = "정확성 검사 실패: $(Tail $Err)" } elseif (-not (Pairs $n sealed $seed $a $b "$State/raw/sealed-$i")) { $bad = "측정 실패: $(Tail $Err)" }
    if ($bad) { if (-not (Test-Path "$f.failed")) { Write-Text "$f.failed" ''; Die "봉인 입력, $($i): $bad. ar.sh finish를 다시 실행하면 이 구성부터 이어서 측정합니다. 한 번 더 실패하면 실패로 기록합니다." }; $j = "{`"id`":`"$i`",`"commit`":`"$c1`",`"result`":`"failed`",`"reason`":$(Js $bad),`"metrics`":{}}"; Write-Text $f $j; $out += $j; Say "봉인 입력, $($i): $bad"; continue }
    $s = @(Stats "$State/raw/sealed-$i"); if ($Kind -eq 'research') { $v = Verdict $s; $res = $v.v; $why = $v.why } elseif (Limit $s) { $res = 'unconfirmed'; $why = Limit $s } elseif (@($s | Where-Object { $_.goal -and $_.gain -gt 0 -and $_.gain -gt 2 * $_.se }).Count) { $res = 'confirmed'; $why = '개선 확인' } else { $res = 'unconfirmed'; $why = '확인된 개선 없음' }
    if ($Kind -ne 'research') { Export-Branch $c1 "autoresearch/$Name/result$(if ($Kind -eq 'pareto') { "-$i" })" }; $j = "{`"id`":`"$i`",`"commit`":`"$c1`",`"result`":`"$res`",`"reason`":$(Js $why),`"metrics`":{$(MJson $s)}}"; Write-Text $f $j; $out += $j; Say "봉인 입력, ${i}: $why"; Show-Stats $s
  }
  if (-not $pick) { Say '채택된 변경이 없습니다. 확인된 개선 없음으로 보고하십시오.' }; Ledger ledger.jsonl "`"type`":`"sealed`",`"reason`":$(Js $reason),`"results`":[$($out -join ',')]"; Save phase done; W $WT reset -q --hard (Rev $Trunk); Render; Say '다음: ar.sh data로 결과를 내보내고 보고서를 작성하십시오.'
}
function Data { $a = if ($ST.phase -eq 'done') { (Read-Rows "$State/audits.jsonl") -join ',' } else { '' }; ("{`"name`":$(Js $Name),`"phase`":`"$($ST.phase)`",`"kind`":`"$Kind`",`"contract`":{$(($C.Keys | Sort-Object | ForEach-Object { "$(Js $_):$(Js $C[$_])" }) -join ',')},`"metrics`":[$(($Keys | ForEach-Object { Js $_ }) -join ',')],`"n`":$([int]$ST.n),`"entries`":[$((Read-Rows "$State/ledger.jsonl") -join ',')],`"audits`":[$a]}`n").Replace('</', '<\/') }
function Cmd-Data { Load; if (-not (Test-Path "$State/contract.conf")) { Die '승인된 계약서가 없습니다.' }; Read-Contract "$State/contract.conf"; $o = if ($args[0]) { $args[0] } else { "$WT/.ar-report/data.json" }; $p = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($o); if ((Test-Path -LiteralPath $p) -and (Get-Item -LiteralPath $p).Length -and -not (Read-Text $p).StartsWith('{"name":"')) { Die "이미 있는 다른 파일은 덮어쓰지 않습니다: $o" }; Write-Text $p (Data); Say $o }
function Render { Write-Text "$State/render.$PID" (Read-Text "$Skill/assets/progress.html").Replace('/*DATA*/', (Data)); Move-Item -Force "$State/render.$PID" "$ArHome/reports/$(Split-Path -Leaf $State).html" }
function Cmd-Report {
  Load; if ($ST.phase -ne 'done') { Die 'ar.sh finish 이후에 보고서를 검사할 수 있습니다.' }; $h = $args[0]; if (-not $h -or -not (Test-Path $h)) { Die '사용법: ar.sh report <report.html>' }; Read-Contract "$State/contract.conf"; Write-Text "$State/report.data" (Data); $r = $h -replace '\.html$', '.review.md'; $exe = (Get-Process -Id $PID).Path
  & $exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot/check-report.ps1" $h --data "$State/report.data"; if ($LASTEXITCODE) { exit 1 }; if (-not (Test-Path $r)) { Die "검수 기록이 없습니다: $r" }; & $exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot/check-report.ps1" --review $r $h; if ($LASTEXITCODE) { exit 1 }
  $t = "$ArHome/reports/$(Split-Path -Leaf $State).html"; Save report (& git hash-object $h); Copy-Item -Force $h $t; Say "최종 보고서: $t"
}
function Cmd-Close {
  Load; Pulse; $script:Main = $ST.main; Main-Only; if ($args[0] -ne '--abandon') { if ($ST.phase -ne 'done') { Die 'ar.sh finish를 먼저 실행하십시오.' }; if (-not $ST.report) { Die '검사를 통과한 보고서가 없습니다. 보고서 없이 끝내려면 --abandon을 사용하십시오.' } }
  $trees = @(Trees); if (Test-Path "$State/contract.conf") { Read-Contract "$State/contract.conf" }
  if ($ST.envup -and $C['env.teardown']) { foreach ($e in $Envs) { Lock (Env-Lock $e); $d = "$($script:Main)/.claude/worktrees/ar-$Name"; $r = Invoke-Logged $C['env.teardown'] $d @{ AR_ENV = $e; AR_ROOT = $d }; if ($r.rc) { Say "환경을 정리하지 못했습니다. 직접 확인하십시오: ${e}: $(Tail ($r.out + $r.err))" }; Unlock (Env-Lock $e) } }
  foreach ($k in Workers) { $c1 = Rev (Branch $k); if ($c1) { G update-ref "$Refs/workers/$k" $c1; G update-ref -d (Branch $k) } }
  foreach ($w in $trees) { if (W $w status --porcelain) { W $w add -A; $c1 = Commit "$(W $w write-tree)" "$(W $w rev-parse HEAD)" "autoresearch($Name): 측정하지 않은 변경`n"; $r = "$Refs/unmeasured/$(Split-Path -Leaf $w)"; G update-ref $r $c1; Say "측정하지 않은 변경 보존: $r" }; if (Test-Path "$w/.ar-report") { [void][IO.Directory]::CreateDirectory("$State/report"); Copy-Item -Recurse -Force "$w/.ar-report/*" "$State/report/" } }
  Set-Location $script:Main; [Environment]::CurrentDirectory = $script:Main; foreach ($w in @(Get-ChildItem -Directory "$State/run/*/*" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }) + $trees) { G worktree remove --force $w; if (Test-Path $w) { Say "폴더를 지우지 못했습니다. 다른 폴더로 이동한 뒤 삭제하십시오: $w" } }
  if ($ST.phase -eq 'run') { Read-Contract "$State/contract.conf"; if ($Kind -eq 'single' -and (Rev $Trunk) -ne $ST.base) { Export-Branch (Rev $Trunk) "autoresearch/$Name/unverified"; Say '주의: 봉인 입력으로 확인하지 않은 변경입니다.' } }
  foreach ($f in Get-ChildItem -File "$ArHome/active") { if ((Read-Rows $f.FullName) -contains "state=$State") { Remove-Item $f.FullName } }; Clear-Pending; Save phase closed; Say "실험을 종료했습니다. 시도 이력은 $Refs/trials/에 남아 있습니다."
}
$a = @($args); if ($a[0] -eq '-C') { if (-not (Test-Path $a[1])) { Die "폴더가 없습니다: $($a[1])" }; Set-Location $a[1]; $a = @($a | Select-Object -Skip 2) }; [Environment]::CurrentDirectory = (Get-Location).ProviderPath
$cmd = if ($a.Count) { $a[0] } else { 'help' }; $rest = @($a | Select-Object -Skip 1)
try { switch ($cmd) { init { Cmd-Init @rest } contract { Cmd-Contract } attach { Cmd-Attach } qualify { Cmd-Qualify } trial { Cmd-Trial @rest } start { Cmd-Start @rest } probe { Cmd-Probe @rest } worker { Cmd-Worker @rest } assign { Cmd-Assign @rest } merge { Cmd-Merge @rest } sync { Cmd-Sync @rest } note { Cmd-Note @rest } status { Cmd-Status @rest } finish { Cmd-Finish @rest } data { Cmd-Data @rest } report { Cmd-Report @rest } close { Cmd-Close @rest } help { Say '명령: init, contract, attach, qualify, trial, start, probe, worker, assign, merge, sync, note, status, finish, data, report, close. 사용법은 SKILL.md를 참고하십시오.' } default { Die "알 수 없는 명령: $cmd" } } } finally { Remove-Locks }
