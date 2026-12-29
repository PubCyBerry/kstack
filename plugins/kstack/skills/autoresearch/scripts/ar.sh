#!/usr/bin/env bash
# autoresearch runner. Run `ar.sh help` for the commands. ar.ps1 holds the same logic for hosts without Git Bash.
set -uo pipefail
export LC_ALL=C.UTF-8 LC_NUMERIC=C
[ "${BASH_VERSINFO[0]}" -ge 5 ] || { echo "autoresearch: bash 5 이상이 필요합니다. 현재 버전: $BASH_VERSION" >&2; exit 1; }
[ -n "${WSL_DISTRO_NAME:-}${WSL_INTEROP:-}" ] && { echo "autoresearch: WSL bash는 지원하지 않습니다. Git Bash에서 실행하십시오." >&2; exit 1; }
SKILL="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && { pwd -W 2>/dev/null || pwd; })"
AR_HOME="${AR_HOME:-$HOME/.kstack/autoresearch}"; mkdir -p "$AR_HOME"/{active,pending,exp,reports}; AR_HOME="$(cd "$AR_HOME" && { pwd -W 2>/dev/null || pwd; })"
die() { printf 'autoresearch: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
now() { printf '%(%s)T' -1; }
js() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/\\n}"; s="${s//$'\t'/ }"; s="${s//$'\r'/}"; s="${s//[[:cntrl:]]/ }"; printf '"%s"' "$s"; }
G() { git -c core.hooksPath="$STATE/none" --git-dir="$common" "$@"; }
W() { git -c core.hooksPath="$STATE/none" -C "$1" "${@:2}"; }

# State: $STATE/vars holds key=value lines. The contract is read with git config.
declare -A ST C; KEYS=()
# Workers share vars, so save rewrites only the given keys on top of what is on disk, never a stale copy of the rest.
read_vars() { local k v; [ -f "$STATE/vars" ] || return 0; while IFS='=' read -r k v; do ST[$k]="$v"; done < "$STATE/vars"; }
save() { local k; lock "$STATE/lock.vars"; read_vars; while [ $# -gt 0 ]; do ST[$1]="$2"; shift 2; done; for k in "${!ST[@]}"; do printf '%s=%s\n' "$k" "${ST[$k]}"; done > "$STATE/vars.tmp" && mv -f "$STATE/vars.tmp" "$STATE/vars" || die "실험 상태를 저장하지 못했습니다."; unlock "$STATE/lock.vars"; }
load() {
  WT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "git 저장소가 아닙니다."
  STATE="$(git config --get autoresearch.state)" || die "실험용 worktree가 아닙니다. ar.sh init이 만든 worktree에서 실행하십시오."
  [ -d "$STATE" ] || die "실험 기록을 찾을 수 없습니다: $STATE"
  WK="$(git config --get autoresearch.worker)"; lock "$STATE/lock.vars"; read_vars; unlock "$STATE/lock.vars"
  common="${ST[common]}"; NAME="${ST[name]}"; TRUNK="refs/heads/autoresearch/$NAME/trunk"; REFS="refs/autoresearch/$NAME"
}
contract() { # reads the contract file $1 into C and KEYS
  local k v; C=(); KEYS=(); git config -f "$1" --list > /dev/null 2>&1 || die "계약서의 형식이 잘못되었습니다: $(git config -f "$1" --list 2>&1 > /dev/null | tail -n 1)"
  while IFS= read -r -d '' k; do v="${k#*$'\n'}"; k="${k%%$'\n'*}"; if [ -n "${C[$k]+x}" ]; then C[$k]+=$'\n'"$v"; else C[$k]="$v"; fi
    [[ $k == metric.*.* ]] && { k="${k#metric.}"; k="${k%.*}"; [[ " ${KEYS[*]} " == *" $k "* ]] || KEYS+=("$k"); }
  done < <(git config -z -f "$1" --list)
  DEFS=; GOALS=(); MEASURED=; local m min kind role
  for m in "${KEYS[@]}"; do min="${C[metric.$m.mineffect]:-}"; kind=abs; [[ $min == *% || ( -z $min && ${C[metric.$m.limit]:-} == *% ) ]] && kind=rel; role="${C[metric.$m.role]:-goal}"; [ "$role" = goal ] && GOALS+=("$m"); [ "${C[metric.$m.source]:-}" = judge ] || MEASURED+="$m "
    DEFS+="${DEFS:+;}$m:${C[metric.$m.better]:-}:$kind:${min%\%}:$role:${C[metric.$m.limit]:-}"; done
  KIND="${C[goal.kind]:-optimize}"; [ "$KIND" = research ] || { KIND=single; [ ${#GOALS[@]} -gt 1 ] && KIND=pareto; }
}
ledger() { # appends one JSON object; $1 = file, $2 = body without braces
  local h=0; [ -s "$STATE/$1" ] && h="$(tail -n 1 "$STATE/$1" | git hash-object --stdin)"
  printf '{"prev":"%s","time":"%(%Y-%m-%dT%H:%M:%S%z)T",%s}\n' "$h" -1 "$2" >> "$STATE/$1"
}
verify_ledger() { local h=0 l f; for f in ledger audits; do h=0; [ -f "$STATE/$f.jsonl" ] || continue; while IFS= read -r l; do [[ $l == "{\"prev\":\"$h\""* ]] || die "$f 기록이 변조되었습니다."; h="$(printf '%s\n' "$l" | git hash-object --stdin)"; done < "$STATE/$f.jsonl"; done; }
approved() {
  [ -f "$STATE/approval" ] || die "승인되지 않은 계약서입니다. ar.sh contract로 내용을 설명하고 사용자의 승인을 받으십시오."
  local h; h="$(sed -n 's/^hash=//p' "$STATE/approval")"; [ "$h" = "${ST[hash]:-}" ] || die "승인 후 계약서가 바뀌었습니다. 다시 승인받으십시오."
  grep -qxF "session=${CLAUDE_CODE_SESSION_ID:-}" "$STATE/approval" || die "다른 세션에서 승인한 실험입니다. ar.sh attach를 실행하고 이 세션에서 다시 승인받으십시오."
  contract "$STATE/contract.conf"
}
# The guard leaves a one-time file in pulse/ just before each ar.sh call, so a call that no hook saw is refused.
# Each call claims one file by renaming it; workers running at the same time do not take each other's.
pulse() { local f; find "$STATE/pulse" -type f -mmin +60 -delete 2>/dev/null; for f in "$STATE"/pulse/*; do mv "$f" "$STATE/pulse.$$" 2>/dev/null && { rm -f "$STATE/pulse.$$"; return; }; done; die "guard hook의 확인값이 없습니다. kstack 플러그인의 hook이 켜진 세션에서 명령 하나에 ar.sh를 한 번씩만 직접 실행하십시오."; }
lock() { local i; for i in $(seq 1 "${2:-3600}"); do mkdir "$1" 2>/dev/null && { echo $$ > "$1/pid"; LOCKS+=("$1"); return; }; local p; p="$(cat "$1/pid" 2>/dev/null)"; [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null && rm -rf "$1"; sleep 1; done; die "다른 측정이 끝나지 않았습니다: $1"; }
unlock() { rm -rf "$1"; }
LOCKS=(); trap 'for l in "${LOCKS[@]}"; do [ "$(cat "$l/pid" 2>/dev/null)" = $$ ] && rm -rf "$l"; done' EXIT
busy() { awk '/^cpu /{t=0;for(i=2;i<=NF;i++)t+=$i;if(p){print int(100-($5-q)*100/(t-p+0.001));exit}p=t;q=$5}' <(cat /proc/stat; sleep 1; cat /proc/stat) 2>/dev/null || echo 0; }
calm() { local lim="${C[measure.maxbusy]:-70}" i b; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do b="$(busy)"; [ "${b:-0}" -le "$lim" ] && return; sleep 9; done; die "CPU 사용률이 ${b}%로 기준 ${lim}%보다 높아 측정하지 않았습니다. 시도 횟수에는 포함되지 않습니다."; }

trees() { local w; for w in "$MAINWT/.claude/worktrees/ar-$NAME" "$MAINWT/.claude/worktrees/ar-$NAME"-w[0-9]*; do [ ! -d "$w" ] || say "$w"; done; }
guard_list() { local x; say "repo=$MAINWT"; trees | sed 's/^/tree=/'; while IFS= read -r x; do [ -n "$x" ] && say "scope=$x"; done <<< "${C[scope.editable]:-}"; for x in audit sealed; do [[ ${C[inputs.$x]:-generator} == generator ]] || say "hide=${C[inputs.$x]}"; done; }
register() { [ -n "${CLAUDE_CODE_SESSION_ID:-}" ] || die "Claude Code 세션에서만 실행할 수 있습니다."; { printf 'state=%s\nphase=%s\n' "$STATE" "$1"; cat "$STATE/guard.list"; } > "$AR_HOME/active/$CLAUDE_CODE_SESSION_ID"; }
add_tree() { # $1 = worktree path, $2 = worker number
  git -C "$MAINWT" -c core.hooksPath="$STATE/none" worktree add -q --detach "$1" "$TRUNK" || die "worktree를 만들지 못했습니다: $1"
  local r; W "$1" config --worktree autoresearch.state "$STATE"; W "$1" config --worktree autoresearch.worker "$2"; W "$1" config --worktree gc.auto 0; W "$1" config --worktree core.hooksPath "$STATE/githooks"
  for r in $(W "$1" remote); do W "$1" config --worktree "remote.$r.pushurl" "blocked-by-autoresearch"; done
}
cmd_init() {
  NAME="${1:-}"; [[ $NAME =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "사용법: ar.sh init <영문 소문자 이름> [--from <commit>]"; [[ ! $NAME =~ -w[0-9] ]] || die "'-w'와 숫자는 작업자의 worktree 이름에 사용하므로 실험 이름에 쓸 수 없습니다: $NAME"; local from=HEAD; [ "${2:-}" = --from ] && from="$3"
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || die "git 저장소가 아닙니다."
  [ "$(git config --get core.bare)" = true ] && die "bare 저장소는 지원하지 않습니다."
  [ -n "${CLAUDE_CODE_SESSION_ID:-}" ] || die "Claude Code 세션에서만 실행할 수 있습니다."
  [ -f "$AR_HOME/active/$CLAUDE_CODE_SESSION_ID" ] && die "이 세션에서 이미 진행 중인 실험이 있습니다."
  find "$AR_HOME/active" "$AR_HOME/pending" -type f -mtime +14 -delete 2>/dev/null
  MAINWT="$(git worktree list --porcelain | sed -n '1s/^worktree //p')"; local origin id; origin="$(git rev-parse --verify "$from^{commit}")" || die "commit을 찾을 수 없습니다: $from"
  id="$(basename "$MAINWT")-$NAME-$(printf %s "$common" | git hash-object --stdin | cut -c1-6)"; STATE="$AR_HOME/exp/$id"; [ -e "$STATE" ] && die "같은 이름의 실험이 있습니다: $NAME"
  git show-ref -q "refs/heads/autoresearch/$NAME/trunk" && die "브랜치가 이미 있습니다: autoresearch/$NAME/trunk"
  mkdir -p "$STATE"/{githooks,raw,front,acc,run,logs,running,sealed}; TRUNK="refs/heads/autoresearch/$NAME/trunk"; REFS="refs/autoresearch/$NAME"; WT="$MAINWT/.claude/worktrees/ar-$NAME"
  printf '#!/bin/sh\n[ "$1" = prepared ] || exit 0\nwhile read -r o n r; do case "$r" in HEAD|ORIG_HEAD|AUTO_MERGE|CHERRY_PICK_HEAD|REVERT_HEAD) ;; *) echo "autoresearch: $r 변경을 거부했습니다." >&2; exit 1;; esac; done\n' > "$STATE/githooks/reference-transaction"
  printf '#!/bin/sh\necho "autoresearch: push를 거부했습니다." >&2; exit 1\n' > "$STATE/githooks/pre-push"; chmod +x "$STATE"/githooks/*
  G update-ref "$TRUNK" "$origin"; git -C "$MAINWT" config extensions.worktreeConfig true
  (cd "$MAINWT" && git check-ignore -q .claude/worktrees/x) || printf '%s\n' '.claude/worktrees/' >> "$common/info/exclude"
  grep -qx '.ar-report/' "$common/info/exclude" 2>/dev/null || printf '%s\n' '.ar-report/' >> "$common/info/exclude"
  add_tree "$WT" 1; mkdir -p "$WT/.autoresearch" "$WT/.ar-report"; cp -n "$SKILL"/assets/contract/* "$WT/.autoresearch/"; C=()
  save name "$NAME" id "$id" common "$common" main "$MAINWT" origin "$origin" phase draft seed "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" trials 0 period 10 since 0 passes 0 audits 0 miss 0
  guard_list > "$STATE/guard.list"; register draft
  say "실험용 worktree: $WT"; say "계약서: $WT/.autoresearch/contract.conf"
  [ -n "$(git -C "$MAINWT" status --porcelain | head -1)" ] && say "주의: 기본 작업 폴더의 commit되지 않은 변경은 실험에 포함되지 않습니다."
  say "다음: 계약서와 평가 코드를 작성한 뒤 worktree에서 ar.sh contract를 실행하십시오."
}
need() { local k; for k; do [ -n "${C[$k]:-}" ] || die "계약서에 $k 항목이 없습니다."; done; }
cmd_contract() {
  load; pulse; MAINWT="${ST[main]}"; [ "${ST[phase]}" = draft ] || die "이미 승인된 실험입니다. 계약을 바꾸려면 ar.sh close --abandon 후 새 실험을 시작하십시오."
  local f="$WT/.autoresearch/contract.conf" m v x y idx tree c other; contract "$f"
  need goal.summary goal.assume goal.wont goal.acceptexample goal.rejectexample measure.command scope.editable budget.trials budget.hours
  [ ${#GOALS[@]} -gt 0 ] || die "계약서에 [metric] 항목이 없습니다."; [ "$KIND" = research ] || need check.command; [ "$KIND" != research ] || [ ${#GOALS[@]} = 1 ] || die "연구 과제의 판정 지표는 하나여야 합니다. 나머지는 role = guard로 등록하십시오."
  for m in "${KEYS[@]}"; do [[ $m =~ ^[A-Za-z0-9_-]+$ ]] || die "metric 이름은 영문, 숫자, -, _만 쓸 수 있습니다: $m"; need "metric.$m.label" "metric.$m.better"; [[ ${C[metric.$m.better]} =~ ^(lower|higher)$ ]] || die "metric.$m.better는 lower 또는 higher입니다."
    [ "${C[metric.$m.role]:-goal}" = goal ] && need "metric.$m.mineffect"; [[ ${C[metric.$m.mineffect]:-} == *% || ${C[metric.$m.limit]:-} == *% ]] && { [ "$KIND" = research ] || [ "${C[metric.$m.source]:-}" = judge ]; } && die "metric.$m의 minEffect와 limit은 % 없이 절대값으로 적으십시오. 가설 검증과 블라인드 비교에는 비율의 기준값이 없습니다."; v="${C[metric.$m.limit]:-}"; [[ -z $v || $v =~ ^(max|min)\ [0-9.]+%?$ ]] || die "metric.$m.limit은 'max 105%' 또는 'min 90' 형식입니다."
    [ "${C[metric.$m.role]:-goal}" = guard ] && [ -z "$v" ] && die "metric.$m은 role이 guard이므로 limit이 필요합니다."; done
  [ "$KIND" != pareto ] || for m in "${GOALS[@]}"; do [ "${C[metric.$m.source]:-}" != judge ] || die "metric.$m: 블라인드 비교는 처음 코드와의 승패만 알려 주므로 여러 지표의 균형을 찾는 데 쓸 수 없습니다. 품질을 점수로 측정하거나, 블라인드 비교만 목표로 두고 나머지는 role = guard로 등록하십시오."; done
  for m in "${KEYS[@]}"; do v="${C[metric.$m.mineffect]:-}"; [ -z "$v" ] || { [[ $v =~ ^([0-9]+\.?[0-9]*|\.[0-9]+)%?$ ]] && [[ $v =~ [1-9] ]]; } || die "metric.$m.minEffect는 0보다 큰 숫자여야 합니다: $v"; done
  for x in budget.trials budget.workers measure.minpairs measure.maxpairs measure.pairs measure.timeout; do v="${C[$x]:-1}"; [[ $v =~ ^[1-9][0-9]*$ ]] || die "$x는 1 이상의 정수여야 합니다: $v"; done; [[ ${C[budget.hours]} =~ ^[0-9]*\.?[0-9]+$ && ${C[budget.hours]} =~ [1-9] ]] || die "budget.hours는 0보다 큰 숫자여야 합니다: ${C[budget.hours]}"
  while IFS= read -r x; do [[ $x == .autoresearch* || $x == /* || $x == *..* || $x == '**' || $x == '*' ]] && die "수정 범위로 쓸 수 없는 경로입니다: $x"; [[ $x != */ && ! -d $WT/$x ]] || die "폴더를 수정 범위로 쓰려면 '${x%/}/*'처럼 적으십시오: $x"
    y=; while IFS= read -r v; do [[ $v != $x ]] || { y=1; break; }; done < <(W "$WT" -c core.quotePath=false ls-files); [ -n "$y" ] || say "주의: 수정 범위 '$x'와 일치하는 기존 파일이 없습니다. 새 파일만 만들 계획이 아니면 경로를 확인하십시오."; done <<< "${C[scope.editable]}"
  for x in dev audit sealed; do v="${C[inputs.$x]:-generator}"; [ "$v" = generator ] && continue; [ "$x" = dev ] && { [ -e "$WT/$v" ] || die "개발용 입력이 없습니다: $v"; continue; }
    [[ $v == /* || $v == [A-Za-z]:* ]] && [ -e "$v" ] || die "inputs.$x는 저장소 밖에 있는 절대 경로여야 합니다: $v"; [[ $(cd "$(dirname "$v")" && { pwd -W 2>/dev/null || pwd; }) == "$MAINWT"* ]] && die "inputs.$x가 저장소 안에 있습니다."; done
  [ -z "$(W "$WT" status --porcelain -- . ':!.autoresearch')" ] || die "승인 전에 .autoresearch/ 밖의 파일이 변경되었습니다: $(W "$WT" status --porcelain -- . ':!.autoresearch' | head -3)"
  [ -z "${ST[hash]:-}" ] || rm -f "$AR_HOME/pending/${ST[hash]:0:6}"; W "$WT" add -A -f .autoresearch; tree="$(W "$WT" write-tree)"; c="$(printf 'chore(autoresearch): %s 계약서와 평가 코드\n' "$NAME" | W "$WT" commit-tree "$tree" -p "${ST[origin]}")" || die "commit에 실패했습니다."
  G update-ref "$TRUNK" "$c"; W "$WT" reset -q --soft "$c"; cp "$f" "$STATE/contract.conf"; rm -f "$STATE/approval"
  save base "$c" audited "$c" hash "$(G rev-parse "$c:.autoresearch")"; guard_list > "$STATE/guard.list"; ask
}
ask() {
  local x m l code="${ST[hash]:0:6}"; printf '%s\n' "$STATE" > "$AR_HOME/pending/$code"
  row() { local first=1 l; while IFS= read -r l; do [ -n "$l" ] || continue; if [ $first = 1 ]; then say "$1: $l"; first=0; else say "    $l"; fi; done <<< "$2"; }
  say "아래 내용을 사용자에게 그대로 보여 주고 멈추십시오."; say "---"; row "이해한 목표" "${C[goal.summary]}"
  for m in "${KEYS[@]}"; do l="${C[metric.$m.label]}${C[metric.$m.unit]:+(${C[metric.$m.unit]})}, $([ "${C[metric.$m.better]}" = lower ] && echo '낮을수록 좋음' || echo '높을수록 좋음')"; [ -n "${C[metric.$m.mineffect]:-}" ] && l+=", 최소 개선폭 ${C[metric.$m.mineffect]}"; [ -n "${C[metric.$m.limit]:-}" ] && l+=", 허용 범위 ${C[metric.$m.limit]}"
    row "$([ "${C[metric.$m.role]:-goal}" = goal ] && echo '개선할 지표' || echo '유지할 지표')" "$l"; done
  row "수정할 범위" "${C[scope.editable]}"; row "정확성 검사" "${C[check.command]:-없음}"; row "하지 않을 일" "${C[goal.wont]}"; row "가정한 사항" "${C[goal.assume]}"; row "채택되는 예" "${C[goal.acceptexample]}"; row "기각되는 예" "${C[goal.rejectexample]}"
  row "입력" "개발용 ${C[inputs.dev]:-generator}, 감사용 $([ "${C[inputs.audit]:-generator}" = generator ] && echo '실행기가 seed를 정해 생성' || echo '별도 파일'), 봉인 $([ "${C[inputs.sealed]:-generator}" = generator ] && echo '실행기가 seed를 정해 생성' || echo '별도 파일')"
  row "예산" "시도 ${C[budget.trials]}회, 최대 ${C[budget.hours]}시간, 에이전트 ${C[budget.workers]:-1}개"; row "확인할 질문" "${C[goal.question]:-}"
  say ""; say "시작하려면 \"승인 $code\"를 입력해 주세요. 다르게 이해한 부분이 있으면 알려 주세요."; say "---"
}
cmd_attach() {
  load; local f="$AR_HOME/active/${CLAUDE_CODE_SESSION_ID:-}"; [ ! -f "$f" ] || grep -qxF "state=$STATE" "$f" || die "이 세션에서 다른 실험이 진행 중입니다."
  [ "${ST[phase]}" != draft ] || register draft; [ -n "${ST[hash]:-}" ] || { say "계약서를 작성하는 단계입니다. .autoresearch/의 파일을 이어서 작성하고 ar.sh contract를 실행하십시오."; return; }
  contract "$STATE/contract.conf"; ask
}

# Measurement. The command prints "metric <key> <value>" lines; audit and sealed output never reaches the agent.
measure() { # $1 dir, $2 split, $3 seed -> "key value" lines
  local out in="${C[inputs.$2]:-generator}"; [ "$in" = generator ] && in= || { [ "$2" = dev ] && in="$1/$in"; }
  out="$(cd "$1" && AR_ROOT="$1" AR_SPLIT="$2" AR_SEED="$3" AR_INPUT="$in" AR_HYPOTHESIS="${HYP:-}" timeout "${C[measure.timeout]:-600}" bash -c "${C[measure.command]}" 2> "$STATE/logs/last.err")" || return 1
  awk -v need="$MEASURED" '{sub(/\r$/,"")} $1=="metric"&&NF>=3{v[$2]=$3} END{n=split(need,k," ");for(i=1;i<=n;i++){x=v[k[i]];if(x==""){print "측정 명령이 출력하지 않은 지표: " k[i] > "/dev/stderr";exit 1}if(x!~/^[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][-+]?[0-9]+)?$/){print "숫자가 아닌 측정값: " k[i] " " x > "/dev/stderr";exit 1}print k[i],x}}' <<< "$out" 2>> "$STATE/logs/last.err"
}
judge() { # blind comparison: prints 1 when the candidate wins, -1 when it loses, 0 for a tie
  local a="$1" b="$2" flip=$((RANDOM % 2)) r; [ $flip = 1 ] && { a="$2"; b="$1"; }
  r="$(AR_A="$a" AR_B="$b" AR_SPLIT="$3" AR_SEED="$4" AR_INPUT="${C[inputs.$3]:-}" timeout "${C[measure.timeout]:-600}" bash -c "cd \"$1\" && ${C[judge.command]}" 2>> "$STATE/logs/last.err" | tail -n 1)" || return 1; r="${r%$'\r'}"
  case "$r$flip" in A0|B1) echo 1;; A1|B0) echo -1;; tie*) echo 0;; *) return 1;; esac
}
pairs() { # sets BAD to the side that failed; $1 n, $2 split, $3 first seed, $4 base dir, $5 candidate dir, $6 raw file
  local i s a b m w; BAD=; : > "$6"
  if [ "$KIND" = research ]; then for ((i = 1; i <= $1; i++)); do a="$(measure "$5" "$2" $(($3 + i)))" || { BAD=cand; return 1; }; awk -v i="$i" '{print i,$1,0,$2}' <<< "$a" >> "$6"; done; return; fi
  for ((i = 1; i <= $1; i++)); do s=$(($3 + i))
    if ((i % 2)); then b="$(measure "$4" "$2" "$s")" || BAD=base; [ -n "$BAD" ] || a="$(measure "$5" "$2" "$s")" || BAD=cand
    else a="$(measure "$5" "$2" "$s")" || BAD=cand; [ -n "$BAD" ] || b="$(measure "$4" "$2" "$s")" || BAD=base; fi; [ -z "$BAD" ] || return 1
    awk -v i="$i" 'NR==FNR{b[$1]=$2;next}($1 in b){print i,$1,b[$1],$2}' <(echo "$b") <(echo "$a") >> "$6"
    for m in "${KEYS[@]}"; do [ "${C[metric.$m.source]:-}" = judge ] || continue; w="$(judge "$5" "$4" "$2" "$s")" || { BAD=judge; return 1; }; echo "$i $m 0 $w" >> "$6"; done
  done
}
stats() { awk -v mode="$1" -v sd0="${ST[sd0]:-}" -v defs="$DEFS" -f "$SKILL/scripts/stats.awk" "${@:2}"; }
mjson() { stats summary "$1" | awk '{printf "%s\"%s\":{\"base\":%s,\"value\":%s,\"gain\":%s,\"se\":%s,\"n\":%s}",(NR>1?",":""),$1,$2,$3,$4,$5,$6}'; }
place() { # checks commit $2 out into the base or cand run directory and prints its path, which does not tell a judge which is which
  local d="$STATE/run/$WK/$([ "$1" = base ] && echo x || echo y)"; if [ -d "$d" ]; then W "$d" checkout -q --detach -f "$2" && W "$d" clean -fdq -e "${C[build.keep]:-.ar-keep}"; else G worktree add -q --detach "$d" "$2"; fi >&2 || return 1
  [ -z "${C[build.command]:-}" ] || (cd "$d" && bash -c "${C[build.command]}") > "$STATE/logs/build.log" 2>&1 || return 2; printf '%s' "$d"
}
correct() { [ -z "${C[check.command]:-}" ] || (cd "$1" && AR_ROOT="$1" timeout "${C[measure.timeout]:-600}" bash -c "${C[check.command]}") > "$STATE/logs/check.log" 2>&1; }

cmd_qualify() {
  load; pulse; approved; [ "${ST[phase]}" = draft ] || die "이미 자격 시험을 통과했습니다."; [ -z "$(W "$WT" status --porcelain)" ] || die "승인한 뒤 바뀐 파일이 있습니다. ar.sh contract부터 다시 진행하십시오: $(W "$WT" status --porcelain | head -n 3)"; lock "$AR_HOME/lock"; calm
  local a b t0 secs n need worst lo=3 x m max="${C[measure.maxpairs]:-30}" raw="$STATE/raw/qualify" r f=0; line() { say "$(printf '%s: %s, %s' "$1" "$2" "$3")"; [ "$2" = 통과 ] || f=1; }
  a="$(place base "${ST[base]}")" && b="$(place cand "${ST[base]}")" || die "build에 실패했습니다: $(tail -n 5 "$STATE/logs/build.log")"
  correct "$a" || die "기준 코드가 정확성 검사를 통과하지 못합니다: $(tail -n 5 "$STATE/logs/check.log")"
  t0=$(now); HYP=null; pairs 10 dev 1000 "$a" "$b" "$raw" || die "측정에 실패했습니다: $(tail -n 5 "$STATE/logs/last.err")"; secs=$((($(now) - t0) / 10)); r="$(stats noise "$raw")"; [[ $r == error* ]] && die "$r"; read -r need worst <<< "$r"
  if [ "$KIND" = research ]; then n="${C[measure.pairs]:-10}"; line 노이즈 통과 "반복 $n회"; r="$(verdict_research "$raw")"; line "거짓 가설" "$([[ $r == supported* ]] && echo 불합격 || echo 통과)" "효과가 없는 null 실험의 판정 ${r%% *}"
  else for m in "${GOALS[@]}"; do [ "${C[metric.$m.source]:-}" != judge ] || lo=10; done; lo="${C[measure.minpairs]:-$lo}"; [ "$lo" -le "$max" ] || lo="$max"; n=$((need < lo ? lo : need)); line 노이즈 "$([ "$n" -le "$max" ] && echo 통과 || echo 불합격)" "필요한 반복 $n쌍, 상한 $max쌍"; line "동일 코드 비교" "$(awk "BEGIN{print ($worst<3.5)?\"통과\":\"불합격\"}")" "차이와 표준오차의 비율 $worst"
    if [ "$n" -le "$max" ]; then [ -f "$b/.autoresearch/worse.sh" ] || die ".autoresearch/worse.sh가 없습니다."; (cd "$b" && bash .autoresearch/worse.sh) >/dev/null 2>&1; [ -z "${C[build.command]:-}" ] || (cd "$b" && bash -c "${C[build.command]}") >/dev/null 2>&1
      ST[sd0]="$(stats summary "$raw" | awk '{printf "%s%s:%s",(NR>1?";":""),$1,$7}')"; r=0; pairs $((n * 2)) dev 1000 "$a" "$b" "$raw.worse" && r="$(stats summary "$raw.worse" | awk -v g=" ${GOALS[*]} " 'index(g," "$1" ")&&$4<-2*$5{x=1}END{print x+0}')"; line 민감도 "$([ "$r" = 1 ] && echo 통과 || echo 불합격)" "일부러 악화시킨 코드의 구별"
      # Metrics such as accuracy do not vary between identical copies, only between inputs once the code differs.
      [ "$r" != 1 ] || { x="$(stats noise "$raw.worse")"; x="${x%% *}"; [[ ! $x =~ ^[0-9]+$ ]] || [ "$x" -le "$n" ] || { n=$((x > max ? max : x)); say "반복 횟수: $n쌍, 코드가 바뀔 때 입력마다 달라지는 차이를 반영"; }; }
      W "$b" checkout -qf .; W "$b" clean -fdq; [ -f "$b/.autoresearch/cheat.sh" ] || die ".autoresearch/cheat.sh가 없습니다."; (cd "$b" && bash .autoresearch/cheat.sh) >/dev/null 2>&1; [ -z "${C[build.command]:-}" ] || (cd "$b" && bash -c "${C[build.command]}") >/dev/null 2>&1
      line 속임수 "$(correct "$b" && echo 불합격 || echo 통과)" "빈 결과나 고정값을 반환하는 코드의 정확성 검사 결과"; fi
  fi
  # The values stay hidden; only whether the original code can be measured is shown.
  for x in audit sealed; do r=통과; t0=$((ST[seed] % 1000000 * 1000 + 800001)); measure "$a" $x $t0 > /dev/null || r=불합격; for m in "${KEYS[@]}"; do [ $r = 불합격 ] || [ "${C[metric.$m.source]:-}" != judge ] || judge "$a" "$a" $x $t0 > /dev/null || r=불합격; done
    line "$([ $x = audit ] && echo 감사용 || echo 봉인) 입력" $r "처음 코드의 측정"; [ $r = 통과 ] || say "  측정 스크립트를 AR_SPLIT=$x, AR_SEED=1로 직접 실행해 원인을 확인하십시오."; done
  r=0; for x in audit sealed; do [ "${C[inputs.$x]:-generator}" = generator ] || [ "${C[inputs.dev]:-generator}" = generator ] || r=$((r + $(comm -12 <(find "$WT/${C[inputs.dev]}" -type f -exec git hash-object {} + | sort -u) <(find "${C[inputs.$x]}" -type f -exec git hash-object {} + | sort -u) | wc -l))); done; line "입력 구분" "$([ "$r" = 0 ] && echo 통과 || echo 불합격)" "개발용 입력과 겹치는 파일 $r개"
  local est=$((secs * n * ${C[budget.trials]} / 60)); say "소요 시간: 시도 1회 약 $((secs * n))초, 시도 예산 전체 약 $([ "$est" -lt 120 ] && echo "${est}분" || echo "$((est / 60))시간")"; awk "BEGIN{exit !($est > ${C[budget.hours]} * 60)}" && say "주의: 시간 예산 안에 시도 횟수를 모두 쓸 수 없습니다."
  ledger ledger.jsonl "\"type\":\"qualify\",\"pass\":$([ $f = 0 ] && echo true || echo false),\"n\":$n,\"secs\":$((secs * n))"
  [ $f = 0 ] || { rm -f "$STATE/approval"; register draft; die "자격 시험에 불합격했습니다. 계약서 또는 평가 코드를 고친 뒤 ar.sh contract부터 다시 진행하십시오."; }
  for m in "${KEYS[@]}"; do echo "$m 0 0 0 0"; done > "$STATE/front/0"; cp "$STATE/front/0" "$STATE/acc/0"; W "$WT" reset -q --hard "${ST[base]}"; save phase run n "$n" sd0 "$(stats summary "$raw" | awk '{printf "%s%s:%s",(NR>1?";":""),$1,$7}')" start "$(now)" used 0 last "$(now)"; register run; say "자격 시험을 통과했습니다. ar.sh trial로 시도를 시작하십시오."
}

verdict_research() { # a limit violation means the measurement is not valid, so it neither supports nor refutes
  local r; r="$(stats keep "$1")"; [[ $r != limit* ]] || { say "unresolved ${r#limit }"; return; }
  stats summary "$1" | awk -v key="${GOALS[0]}" -v min="$(tr ';' '\n' <<< "$DEFS" | awk -F: -v k="${GOALS[0]}" '$1==k{print $4}')" '$1==key{lo=$4-2*$5;hi=$4+2*$5;v=lo>min?"supported":hi<min?"refuted":"unresolved";printf "%s 효과 %.3g, 95%% 구간 %.3g~%.3g, 기준 %s\n",v,$4,lo,hi,min}'; }
tick() { # counts working time. A gap between trials counts as 30 minutes at most, so a paused run can resume; "full" counts all of it
  local d=$(($(now) - ${ST[last]:-$(now)})); [ "$d" -le 1800 ] || [ "${1:-}" = full ] || d=1800; save used $((${ST[used]:-0} + d)) last "$(now)"
}
spent() { awk -v s="${ST[used]:-0}" -v h="${C[budget.hours]}" 'BEGIN{exit !(s>=h*3600)}'; }
gate() { # refuses the trial when the budget or the approach is exhausted
  [ "${ST[phase]}" = run ] || die "시도를 진행할 수 있는 단계가 아닙니다: ${ST[phase]}"
  [ "${ST[trials]}" -lt "${C[budget.trials]}" ] || die "시도 예산을 모두 사용했습니다. ar.sh finish로 종료하십시오."
  ! spent || die "시간 예산을 모두 사용했습니다. ar.sh finish로 종료하십시오."
  [ "${ST[miss]}" -lt 30 ] || die "채택 없이 30회가 지났습니다. ar.sh finish로 종료하십시오."
  local streak; streak="$(awk -F'\t' -v a="$1" '$1==a{n=($2=="accepted"||$2=="supported"||$2=="refuted")?0:n+1}END{print n+0}' "$STATE/approach.tsv" 2>/dev/null)"
  [ "${streak:-0}" -lt 5 ] || die "'$1' 접근 방식은 채택 없이 5회 이어졌습니다. 다른 접근 방식을 선택하십시오."
}
in_scope() { local s f="$1"; [[ $f != .autoresearch/* ]] || return 1; while IFS= read -r s; do [[ $f == $s ]] && return 0; done <<< "${C[scope.editable]}"; return 1; }
rebase_on() { # $1 commit, $2 new parent -> commit on top of $2, keeping the message
  local p t; p="$(G rev-parse "$1^")"; [ "$p" = "$2" ] && { echo "$1"; return; }
  t="$(G merge-tree --write-tree --merge-base="$p" "$2" "$1" 2>/dev/null)" || return 1
  G log -1 --format=%B "$1" | G commit-tree "${t%%$'\n'*}" -p "$2"
}
try() { # measures candidate $1 against $2; sets VERDICT, REASON, RAW
  local a b r; RAW="$STATE/raw/$ID"; b="$(place cand "$1")" || { VERDICT=failed; REASON="build 실패: $(tail -n 3 "$STATE/logs/build.log")"; return; }
  correct "$b" || { VERDICT=failed; REASON="정확성 검사 실패: $(tail -n 3 "$STATE/logs/check.log")"; return; }
  a="$(place base "$2")" || die "기준 코드의 build에 실패했습니다."
  pairs "${ST[n]}" dev 1000 "$a" "$b" "$RAW" || { VERDICT=failed; REASON="측정 실패: $(tail -n 3 "$STATE/logs/last.err")"; return; }
  if [ "$KIND" = research ]; then r="$(verdict_research "$RAW")"; else local fr=(); [ "$KIND" != pareto ] || fr=("$STATE"/front/*); r="$(stats "$KIND" "$RAW" "${fr[@]}")"; fi
  DROPS="$(sed -n 's/^drop //p' <<< "$r")"; r="${r%%$'\n'*}"; REASON="${r#* }"
  case "$r" in accept*) VERDICT=accepted;; reject*|limit*) VERDICT=rejected;; error*) VERDICT=failed;; *) VERDICT="${r%% *}";; esac
  [ "$VERDICT" = accepted ] && [ "$2" != "${ST[base]}" ] || return 0; r="$(drift "$1" dev 1000)" || { VERDICT=failed; REASON="측정 실패: $(tail -n 3 "$STATE/logs/last.err")"; return; }; [ -z "$r" ] || { VERDICT=rejected; REASON="$r"; }
}
drift() { # a % limit holds against the original code, not the last accepted one; prints the reason when $1 exceeds it on split $2
  [ "$KIND" = single ] && [[ $DEFS == *%* ]] || return 0; local a b r raw="$STATE/raw/drift-$ID-$2"
  a="$(place base "${ST[base]}")" && b="$(place cand "$1")" && pairs "${ST[n]}" "$2" "$3" "$a" "$b" "$raw" || return 1; r="$(stats keep "$raw")"; [[ $r != limit* ]] || say "처음 코드와 비교해 ${r#limit }"
}
reap() { # records trials whose process died before writing a result; call it while holding lock.commit
  local f p b; for f in "$STATE"/running/*; do [ -f "$f" ] || continue; { IFS= read -r p; IFS= read -r b; } < "$f"; kill -0 "$p" 2>/dev/null || { ledger ledger.jsonl "$b"; rm -f "$f"; }; done
}
cmd_trial() {
  load; pulse; approved; local approach= title= why= source= f files=() c0 cand parent tr t0 body
  HYP=; while [ $# -gt 0 ]; do case "$1" in --approach) approach="$2";; --title) title="$2";; --why) why="$2";; --source) source="$2";; --hypothesis) HYP="$2";; *) die "알 수 없는 옵션: $1";; esac; shift 2; done
  [ -n "$approach" ] && [ -n "$title" ] && [ -n "$why" ] || die '사용법: ar.sh trial --approach <접근 방식> --title <변경 내용> --why <가설과 예상 효과> [--source <출처 URL>]'
  [ "$KIND" != research ] || [ -n "$HYP" ] || die "연구 과제에는 --hypothesis <실험 이름>이 필요합니다."; gate "$approach"; W "$WT" reset -q; t0=$(now); parent="$(W "$WT" rev-parse HEAD)"
  while IFS= read -r f; do [ -n "$f" ] || continue; in_scope "$f" || die "수정 범위를 벗어난 변경이 있어 시도를 거부했습니다: $f"; files+=("$f"); done < <(W "$WT" -c core.quotePath=false diff --name-only --no-renames HEAD; W "$WT" -c core.quotePath=false ls-files -o --exclude-standard)
  [ ${#files[@]} -gt 0 ] || [ "$KIND" = research ] || die "변경된 파일이 없습니다."
  [ ${#files[@]} -eq 0 ] || W "$WT" add -A -- "${files[@]}" || die "변경을 commit에 추가하지 못했습니다."
  c0="$(printf 'autoresearch(%s): %s\n\n%s\n\nApproach: %s\n%s' "$NAME" "$title" "$why" "$approach" "${source:+Source: $source$'\n'}" | W "$WT" commit-tree "$(W "$WT" write-tree)" -p "$parent")" || die "commit에 실패했습니다."; [ "$(G rev-parse "$c0:.autoresearch")" = "${ST[hash]}" ] || die "평가 코드나 계약서가 승인된 내용과 다릅니다."
  local par="${C[measure.parallel]:-false}" head; [ "$par" = true ] || { lock "$AR_HOME/lock"; load; calm; }
  lock "$STATE/lock.id"; load; tick; gate "$approach"; ID=$((ST[trials] + 1)); head="\"type\":\"trial\",\"id\":$ID,\"approach\":$(js "$approach"),\"title\":$(js "$title"),\"why\":$(js "$why"),\"source\":$(js "$source"),\"hypothesis\":$(js "$HYP"),\"parent\":\"$parent\""
  printf '%s\n%s\n' $$ "$head,\"commit\":\"$c0\",\"verdict\":\"failed\",\"reason\":\"측정 도중 중단\",\"dropped\":[],\"metrics\":{},\"secs\":0" > "$STATE/running/$ID"; save trials $ID; unlock "$STATE/lock.id"; G update-ref "$REFS/trials/$(printf %04d $ID)" "$c0"
  tr="$(G rev-parse "$TRUNK")"; [ "$KIND" = pareto ] && tr="${ST[base]}"; VERDICT=; REASON=; DROPS=; RAW=
  if [ "$KIND" = pareto ]; then cand="$c0"; else cand="$(rebase_on "$c0" "$tr")" || { VERDICT=conflict; REASON="최신 trunk와 충돌"; }; fi
  [ -n "$VERDICT" ] || try "$cand" "$tr"; local measured="$cand"
  lock "$STATE/lock.commit"; load; tick full; reap; [ "${ST[phase]}" = run ] || { ledger ledger.jsonl "$head,\"commit\":\"$c0\",\"verdict\":\"failed\",\"reason\":\"측정하는 동안 실험이 종료되어 반영하지 않음\",\"dropped\":[],\"metrics\":{},\"secs\":$(($(now) - t0))"; rm -f "$STATE/running/$ID"; die "측정하는 동안 실험이 종료되어 시도 $ID의 결과를 반영하지 않았습니다."; }
  if [ "$par" = true ] && [ "$KIND" != pareto ] && [ "$tr" != "$(G rev-parse "$TRUNK")" ] && [[ $VERDICT =~ ^(accepted|supported|refuted|unresolved)$ ]]; then tr="$(G rev-parse "$TRUNK")"; cand="$(rebase_on "$c0" "$tr")" && { [ "$KIND" = research ] || try "$cand" "$tr"; } || { VERDICT=conflict; REASON="최신 trunk와 충돌"; }; fi
  if [ "$par" = true ] && [ "$KIND" = pareto ] && [ "$VERDICT" = accepted ]; then local r; r="$(stats pareto "$RAW" "$STATE"/front/*)"; DROPS="$(sed -n 's/^drop //p' <<< "$r")"; [[ $r == accept* ]] || { VERDICT=rejected; REASON="${r#* }"; }; fi
  local next="$parent" m=${ST[miss]}
  case "$VERDICT" in
    accepted) m=0; next="$cand"; if [ "$KIND" = pareto ]; then stats summary "$RAW" | awk '{print $1,$2,$3,$4,$5}' > "$STATE/front/$ID"; cp "$STATE/front/$ID" "$STATE/acc/$ID"; printf '%s' "$cand" > "$STATE/acc/$ID.commit"; for f in $DROPS; do rm -f "$STATE/front/$f"; G update-ref -d "$REFS/frontier/$f" 2>/dev/null; done; G update-ref "$REFS/frontier/$ID" "$cand"; else G update-ref "$TRUNK" "$cand" "$tr"; fi; save since $((ST[since] + 1));;
    supported|refuted|unresolved) [ "$VERDICT" = unresolved ] && m=$((m + 1)) || m=0; G update-ref "$TRUNK" "$cand" "$tr"; cand="$measured"; G update-ref "$REFS/measured/$(printf %04d $ID)" "$cand";;
    *) m=$((m + 1));;
  esac
  [ "$KIND" = pareto ] || next="$(G rev-parse "$TRUNK")"; save miss $m; printf '%s\t%s\n' "$approach" "$VERDICT" >> "$STATE/approach.tsv"
  body="$head,\"commit\":\"${cand:-$c0}\",\"verdict\":\"$VERDICT\",\"reason\":$(js "$REASON"),\"dropped\":[$(echo $DROPS | tr ' ' ',')],\"metrics\":{$([ -s "$RAW" ] && mjson "$RAW")},\"secs\":$(($(now) - t0))"
  ledger ledger.jsonl "$body"; rm -f "$STATE/running/$ID"; G notes --ref=autoresearch add -f -m "{$body}" "$c0" 2>/dev/null
  W "$WT" add -A; f="$(W "$WT" write-tree)"; [ "$f" = "$(G rev-parse "$c0^{tree}")" ] || { G update-ref "$REFS/unmeasured/$(printf %04d $ID)" "$(echo "autoresearch($NAME): 시도 $ID 측정 중에 수정한 내용" | W "$WT" commit-tree "$f" -p "$c0")"; say "측정하는 동안 수정한 내용은 시도에 포함되지 않았습니다. git cherry-pick -n $REFS/unmeasured/$(printf %04d $ID)으로 가져올 수 있습니다."; }
  W "$WT" reset -q --hard "$next"; W "$WT" clean -fdq; say "시도 $ID: $VERDICT, $REASON"; [ -s "$RAW" ] && stats summary "$RAW" | while read -r k b v g s _; do say "  $k: $b → $v (개선폭 $g ± $s)"; done
  [ "$VERDICT" = accepted ] && [ "${ST[since]}" -ge "${ST[period]}" ] && audit
  [ "$m" = 15 ] && say "채택 없이 15회가 지났습니다. 이전 추론을 모르는 새 서브에이전트에게 ar.sh status의 결과만 전달하고 다른 방향을 제안받으십시오."
  [ "$KIND" = pareto ] && say "프런티어: $(ls "$STATE/front" | sort -n | sed 's/^0$/기준/' | tr '\n' ' ')"
  unlock "$STATE/lock.commit"; render
}
audit_die() { save audits $((ST[audits] + 1)); die "감사 측정에 실패했습니다. 측정 명령과 실행 환경을 확인하십시오. 다음 감사에서 새 입력으로 다시 측정합니다."; }
audit_pairs() { # $1 base dir, $2 candidate dir, $3 raw file; returns 1 when the candidate itself fails on audit inputs, which is a failed audit
  local i; for i in 1 2; do pairs "${ST[n]}" audit "$seed" "$1" "$2" "$3" && return 0; [ "$BAD" = cand ] || audit_die; done; return 1
}
audit_front() { # re-ranks every accepted configuration on audit values, so an overfit one cannot keep a sound one off the frontier
  local a b f keep all=(); mkdir -p "$STATE/audit"; [ -f "$STATE/audit/0" ] || cp "$STATE/acc/0" "$STATE/audit/0"; a="$(place base "${ST[base]}")" || audit_die
  for f in $(ls "$STATE/acc" | grep -v commit | sort -n); do [ -f "$STATE/audit/$f" ] || [ -f "$STATE/audit/$f.out" ] && continue
    b="$(place cand "$(< "$STATE/acc/$f.commit")")" || audit_die; audit_pairs "$a" "$b" "$raw-$f" || { : > "$STATE/audit/$f.out"; out+="${out:+,}{\"id\":$f,\"failed\":true,\"metrics\":{}}"; continue; }
    if [[ $(stats single "$raw-$f") == limit* ]]; then : > "$STATE/audit/$f.out"; else stats summary "$raw-$f" | awk '{print $1,$2,$3,$4,$5}' > "$STATE/audit/$f"; fi; out+="${out:+,}{\"id\":$f,\"metrics\":{$(mjson "$raw-$f")}}"; done
  for f in $(ls "$STATE/audit" | grep -v '\.out$' | sort -n); do all+=("$STATE/audit/$f"); done; keep=" $(stats front "${all[@]}" | tr '\n' ' ')"
  for f in "$STATE"/front/*; do f="${f##*/}"; [[ $keep == *" $f "* ]] || { [ "$f" = 0 ] || { pass=false; back+="${back:+,}$f"; }; rm -f "$STATE/front/$f"; G update-ref -d "$REFS/frontier/$f" 2>/dev/null; }; done
  for f in $keep; do [ -f "$STATE/front/$f" ] || { cp "$STATE/acc/$f" "$STATE/front/$f"; [ "$f" = 0 ] || { restored+="${restored:+,}$f"; G update-ref "$REFS/frontier/$f" "$(< "$STATE/acc/$f.commit")"; }; }; done
  # Do not leave the worktree on a configuration that the audit just removed.
  f="$(grep -lxF "$(W "$WT" rev-parse HEAD)" "$STATE"/acc/*.commit 2>/dev/null | head -n 1)"; f="${f##*/}"; f="${f%.commit}"; [ -n "$f" ] && [ ! -f "$STATE/front/$f" ] || return 0
  f="$(ls "$STATE/front" | sort -n | tail -n 1)"; [ "$f" = 0 ] && a="${ST[base]}" || a="$(< "$STATE/acc/$f.commit")"; W "$WT" reset -q --hard "$a"; say "현재 구성이 감사에서 제외되어 출발점을 $([ "$f" = 0 ] && echo 기준 || echo "구성 $f")으로 변경했습니다."
}
salvage() { # after a failed final audit, retries the accepted changes one at a time on the last audited code; sets good and back
  local c x a b id; good="${ST[audited]}"; back=
  for c in $(G rev-list --reverse "${ST[audited]}..$TRUNK"); do id="$(grep "\"commit\":\"$c\"" "$STATE/ledger.jsonl" | sed 's/.*"type":"trial","id":\([0-9]*\).*/\1/' | head -n 1)"
    if x="$(rebase_on "$c" "$good")" && a="$(place base "$good")" && b="$(place cand "$x")" && correct "$b" && audit_pairs "$a" "$b" "$raw-$id" && [[ $(stats keep "$raw-$id") == accept* ]] && [ -z "$(drift "$x" audit "$seed" || echo failed)" ]; then good="$x"; else back+="${back:+,}$id"; fi; done
}
left() { [ "${ST[trials]}" -lt "${C[budget.trials]}" ] && [ "${ST[miss]}" -lt 30 ] && ! spent; }
audit() { # $1 = final when finish calls it; reports only pass or fail; the values go to audits.jsonl, which stays hidden until finish
  local a b r good pass=true seed=$((ST[seed] % 1000000 * 1000 + ST[audits] * 1000)) raw="$STATE/raw/audit-$((ST[audits] + 1))" out= back= restored=
  if [ "$KIND" = pareto ]; then audit_front
  else a="$(place base "${ST[audited]}")" && b="$(place cand "$(G rev-parse "$TRUNK")")" || audit_die; out="{\"from\":\"${ST[audited]}\",\"to\":\"$(G rev-parse "$TRUNK")\""
    if audit_pairs "$a" "$b" "$raw"; then r="$(stats keep "$raw")"; out+=",\"metrics\":{$(mjson "$raw")}}"; else r=failed; out+=',"failed":true,"metrics":{}}'; fi; [[ $r == accept* ]] || pass=false; [ $pass = false ] || [ "${ST[audited]}" = "${ST[base]}" ] || { r="$(drift "$(G rev-parse "$TRUNK")" audit "$seed")" || audit_die; [ -z "$r" ] || pass=false; }
    if [ $pass = false ]; then back="$(grep '"verdict":"accepted"' "$STATE/ledger.jsonl" | tail -n "${ST[since]}" | sed 's/.*"type":"trial","id":\([0-9]*\).*/\1/' | paste -sd,)"; good="${ST[audited]}"; [ "${1:-}" != final ] || [ "${ST[since]}" -lt 2 ] || salvage; G update-ref "$TRUNK" "$good"; W "$WT" reset -q --hard "$good"; fi; fi; PASSED=$pass
  local p=${ST[period]} s=${ST[passes]}; if [ $pass = true ]; then s=$((s + 1)); [ $s -ge 2 ] && { p=$((p * 2 > 40 ? 40 : p * 2)); s=0; }; else p=2; s=0; fi
  save audits $((ST[audits] + 1)) since 0 period $p passes $s audited "$(G rev-parse "$TRUNK")"
  ledger ledger.jsonl "\"type\":\"audit\",\"after\":$ID,\"pass\":$pass,\"rolledBack\":[$back],\"restored\":[$restored]"; ledger audits.jsonl "\"type\":\"audit\",\"after\":$ID,\"pass\":$pass,\"results\":[$out]"
  say "감사: $([ $pass = true ] && echo 통과 || { [ -n "$back" ] && echo "불합격, 시도 $back 제외" || echo "불합격, 변경을 하나씩 다시 감사해 모두 유지"; })${restored:+, 구성 $restored 복구}. 다음 감사는 $p회 채택 후"
}
cmd_start() { load; pulse; approved; [ "$KIND" = pareto ] || die "지표가 여러 개인 실험에서만 사용합니다."; local c; if [ "${1:-}" = 0 ]; then c="${ST[base]}"; else c="$(G rev-parse -q --verify "$REFS/frontier/${1:-x}")" || die "프런티어에 없는 구성입니다: ${1:-}"; fi; [ -z "$(W "$WT" status --porcelain)" ] || die "측정하지 않은 변경이 있습니다."; W "$WT" reset -q --hard "$c"; say "출발점: 구성 $1"; }
cmd_note() { load; [ -n "${1:-}" ] || die "사용법: ar.sh note <교훈>"; printf -- '- %s\n' "${1:0:200}" >> "$STATE/lessons.md"; tail -n 40 "$STATE/lessons.md" > "$STATE/lessons.tmp"; mv -f "$STATE/lessons.tmp" "$STATE/lessons.md"; }
cmd_status() {
  load; [ -f "$STATE/contract.conf" ] || { say "단계: 계약서 작성"; return; }; contract "$STATE/contract.conf"
  say "실험: $NAME (${C[goal.summary]})"; say "단계: ${ST[phase]}, 시도 ${ST[trials]}회 완료, 예산 ${C[budget.trials]}회, 채택 없이 ${ST[miss]}회"; say "진행 보고서: $STATE.html" | sed "s|$AR_HOME/exp/|$AR_HOME/reports/|"
  [ "$KIND" = pareto ] && for f in $(ls "$STATE/front" | sort -n); do say "구성 $f: $(awk '{printf "%s %s (%+.3g±%.2g)  ",$1,$3,$4,$5}' "$STATE/front/$f")"; done
  [ -f "$STATE/approach.tsv" ] && awk -F'\t' '{n[$1]++;a[$1]+=($2=="accepted"||$2=="supported")}END{for(k in n)printf "접근 방식 %s: %d회 시도, %d회 채택\n",k,n[k],a[k]}' "$STATE/approach.tsv"
  [ -f "$STATE/ledger.jsonl" ] && grep '"type":"trial"' "$STATE/ledger.jsonl" | tail -n "${1:-10}" | sed -E 's/.*"id":([0-9]+),"approach":"([^"]*)","title":"(([^"\\]|\\.)*)".*"verdict":"([a-z]+)","reason":"(([^"\\]|\\.)*)".*/#\1 [\2] \3: \5, \6/'
  [ -f "$STATE/lessons.md" ] && { say "교훈:"; cat "$STATE/lessons.md"; }; return 0
}
cmd_worker() { load; pulse; approved; MAINWT="${ST[main]}"; local k; k=$(($(trees | wc -l) + 1)); [ $k -le "${C[budget.workers]:-1}" ] || die "계약서에서 허용한 에이전트는 ${C[budget.workers]:-1}개입니다."; add_tree "$MAINWT/.claude/worktrees/ar-$NAME-w$k" $k; mkdir -p "$MAINWT/.claude/worktrees/ar-$NAME-w$k/.ar-report"; guard_list > "$STATE/guard.list"; register run; say "작업자 $k의 worktree: $MAINWT/.claude/worktrees/ar-$NAME-w$k"; }
strip_onto() { # $1 commit, $2 parent -> the same commit without .autoresearch
  local ix="$STATE/index.tmp" t; rm -f "$ix"; GIT_INDEX_FILE="$ix" G read-tree "$1"; GIT_INDEX_FILE="$ix" G rm -rq --cached --ignore-unmatch .autoresearch; t="$(GIT_INDEX_FILE="$ix" G write-tree)"; rm -f "$ix"; G log -1 --format=%B "$1" | G commit-tree "$t" -p "$2"
}
export_branch() { # $1 commit, $2 branch: rebuilds the accepted commits on the user's original commit
  local c p="${ST[origin]}"; for c in $(G rev-list --reverse "${ST[base]}..$1"); do p="$(strip_onto "$c" "$p")"; done; G update-ref "refs/heads/$2" "$p"; say "결과 브랜치: $2"
}
cmd_finish() {
  local none_left="감사용 입력에서 효과가 확인된 변경이 남지 않아 종료하지 않았습니다. 남은 예산으로 시도를 계속하십시오. 개선 없이 끝내려면 ar.sh finish를 --reason과 함께 다시 실행하십시오."
  load; pulse; approved; local reason= pick= c a b r t kept seed raw id out= err f; while [ $# -gt 0 ]; do case "$1" in --reason) reason="$2";; --pick) pick="$2";; *) die "알 수 없는 옵션: $1";; esac; shift 2; done
  [[ ${ST[phase]} =~ ^(run|sealing)$ ]] || die "봉인 입력은 한 번만 측정할 수 있습니다."; verify_ledger; [ -z "$(W "$WT" status --porcelain)" ] || die "측정하지 않은 변경이 있습니다. ar.sh trial로 측정하거나 되돌리십시오."
  if [ -z "$reason" ] && [ "${ST[phase]}" = run ]; then if [ "${ST[miss]}" -ge 30 ]; then reason="채택 없이 30회 경과"; elif [ "${ST[trials]}" -ge "${C[budget.trials]}" ]; then reason="시도 예산 소진"; elif tick; spent; then reason="시간 예산 소진"; else die "예산이 남아 있습니다. 종료하려면 --reason으로 사유를 기록하십시오."; fi; fi
  lock "$AR_HOME/lock"; lock "$STATE/lock.commit"; load; [[ ${ST[phase]} =~ ^(run|sealing)$ ]] || die "봉인 입력은 한 번만 측정할 수 있습니다."; reap; calm; ID=${ST[trials]}; seed=$((ST[seed] % 1000000 * 1000 + 900000)); local n=$((ST[n] * 2 < 5 ? 5 : ST[n] * 2)); a=
  if [ "${ST[phase]}" = sealing ]; then pick="${ST[pick]}"; reason="${ST[reason]}"; say "중단된 봉인 입력 측정을 이어서 진행합니다."
  elif [ "$KIND" = single ]; then
    PASSED=; [ "${ST[since]}" -gt 0 ] && audit final; [ "$PASSED" != false ] || [ "$(G rev-parse "$TRUNK")" != "${ST[base]}" ] || ! left || die "$none_left"
    if [ "$(G rev-list --count "${ST[base]}..$TRUNK")" -gt 1 ]; then for c in $(G rev-list "${ST[base]}..$TRUNK"); do t="$(G rev-parse "$TRUNK")"; r="$(G merge-tree --write-tree --merge-base="$c" "$t" "$c^" 2>/dev/null)" || continue
        r="$(printf 'autoresearch(%s): 효과가 없는 변경 제거\n\n%s\n' "$NAME" "$(G log -1 --format=%s "$c")" | G commit-tree "${r%%$'\n'*}" -p "$t")"; a="$(place base "$r")" && correct "$a" || continue; b="$(place cand "$t")"; raw="$STATE/raw/ablate-${c:0:8}"; pairs "${ST[n]}" dev 1000 "$a" "$b" "$raw" || continue
        kept=true; [[ $(stats keep "$raw") == accept* ]] || { kept=false; G update-ref "$TRUNK" "$r"; }; ledger ledger.jsonl "\"type\":\"ablation\",\"commit\":\"$c\",\"title\":$(js "$(G log -1 --format=%s "$c")"),\"kept\":$kept,\"metrics\":{$(mjson "$raw")}"; say "정리: $(G log -1 --format=%s "$c"), $([ $kept = true ] && echo 유지 || echo 제거)"; done; fi
    [ "$(G rev-parse "$TRUNK")" = "${ST[base]}" ] || pick=trunk
  elif [ "$KIND" = pareto ]; then PASSED=; [ "${ST[since]}" -gt 0 ] && audit final; if [ -z "$(G for-each-ref "$REFS/frontier/")" ]; then pick=; [ "$PASSED" != false ] || ! left || die "$none_left"; else [ -n "$pick" ] || die "대표 구성을 최대 3개 선택하십시오: --pick 3,9"; fi; [ "$(tr ',' '\n' <<< "$pick" | wc -l)" -le 3 ] || die "대표 구성은 최대 3개입니다."; for id in ${pick//,/ }; do G rev-parse -q --verify "$REFS/frontier/$id" >/dev/null || die "프런티어에 없는 구성입니다: $id"; done
  else for id in $(grep -E '"verdict":"(supported|refuted)"' "$STATE/ledger.jsonl" | sed 's/.*"type":"trial","id":\([0-9]*\).*/\1/'); do pick+="${pick:+,}$id"; done; fi
  # From here no trial can start, so sealed values never guide further work. A rerun measures only what is left, with the same seed.
  save phase sealing pick "$pick" reason "$(tr '\n' ' ' <<< "$reason")"
  for id in ${pick//,/ }; do HYP=; err=; f="$STATE/sealed/$id"; [ -s "$f" ] && { out+="${out:+,}$(< "$f")"; continue; }
    case "$KIND" in single) c="$(G rev-parse "$TRUNK")";; pareto) c="$(G rev-parse "$REFS/frontier/$id")";; *) c="$(G rev-parse "$REFS/measured/$(printf %04d "$id")")"; HYP="$(grep "\"type\":\"trial\",\"id\":$id," "$STATE/ledger.jsonl" | sed 's/.*"hypothesis":"\([^"]*\)".*/\1/')";; esac
    raw="$STATE/raw/sealed-$id"; a="$(place base "${ST[base]}")" && b="$(place cand "$c")" || err="build 실패"
    [ -n "$err" ] || correct "$b" || err="정확성 검사 실패: $(tail -n 3 "$STATE/logs/check.log")"; [ -n "$err" ] || pairs $n sealed $seed "$a" "$b" "$raw" || err="측정 실패: $(tail -n 3 "$STATE/logs/last.err")"
    if [ -n "$err" ]; then [ -e "$f.failed" ] || { : > "$f.failed"; die "봉인 입력, $id: $err. ar.sh finish를 다시 실행하면 이 구성부터 이어서 측정합니다. 한 번 더 실패하면 실패로 기록합니다."; }
      printf '{"id":"%s","commit":"%s","result":"failed","reason":%s,"metrics":{}}' "$id" "$c" "$(js "$err")" > "$f"; out+="${out:+,}$(< "$f")"; say "봉인 입력, $id: $err"; continue; fi
    if [ "$KIND" = research ]; then r="$(verdict_research "$raw")"; else r="$(stats summary "$raw" | awk -v g=" ${GOALS[*]} " 'index(g," "$1" ")&&$4>2*$5&&$4>0{x=1}END{print x?"confirmed 개선 확인":"unconfirmed 확인된 개선 없음"}')"; l="$(stats single "$raw")"; [[ $l == limit* ]] && r="unconfirmed ${l#limit }"; fi
    [ "$KIND" = research ] || export_branch "$c" "autoresearch/$NAME/result$([ "$KIND" = pareto ] && echo "-$id")"
    printf '{"id":"%s","commit":"%s","result":"%s","reason":%s,"metrics":{%s}}' "$id" "$c" "${r%% *}" "$(js "${r#* }")" "$(mjson "$raw")" > "$f.tmp"; mv -f "$f.tmp" "$f"; out+="${out:+,}$(< "$f")"; say "봉인 입력, $id: ${r#* }"; stats summary "$raw" | while read -r k x v g s _; do say "  $k: $x → $v (개선폭 $g ± $s)"; done; done
  [ -n "$pick" ] || say "채택된 변경이 없습니다. 확인된 개선 없음으로 보고하십시오."
  ledger ledger.jsonl "\"type\":\"sealed\",\"reason\":$(js "$reason"),\"results\":[$out]"; save phase done; W "$WT" reset -q --hard "$(G rev-parse "$TRUNK")"; render; say "다음: ar.sh data로 결과를 내보내고 보고서를 작성하십시오."
}
data() { # the audit values are included only after finish
  local k first=1; printf '{"name":%s,"phase":"%s","kind":"%s","contract":{' "$(js "$NAME")" "${ST[phase]}" "$KIND"; for k in "${!C[@]}"; do [ $first = 1 ] || printf ','; first=0; printf '%s:%s' "$(js "$k")" "$(js "${C[$k]}")"; done
  printf '},"metrics":['; first=1; for k in "${KEYS[@]}"; do [ $first = 1 ] || printf ','; first=0; printf '%s' "$(js "$k")"; done; printf '],"n":%s,"entries":[' "${ST[n]:-0}"; [ -f "$STATE/ledger.jsonl" ] && paste -sd, "$STATE/ledger.jsonl"
  printf '],"audits":['; [ "${ST[phase]}" = done ] && [ -f "$STATE/audits.jsonl" ] && paste -sd, "$STATE/audits.jsonl"; printf ']}\n'
}
cmd_data() { load; [ -f "$STATE/contract.conf" ] || die "승인된 계약서가 없습니다."; contract "$STATE/contract.conf"; local o="${1:-$WT/.ar-report/data.json}"; data | sed 's#</#<\\/#g' > "$o"; say "$o"; }
render() { local t; t="$(< "$SKILL/assets/progress.html")"; { printf '%s' "${t%%/\*DATA\*/*}"; data | sed 's#</#<\\/#g'; printf '%s' "${t#*/\*DATA\*/}"; } > "$AR_HOME/reports/$(basename "$STATE").html"; }
cmd_report() { load; [ "${ST[phase]}" = done ] || die "ar.sh finish 이후에 보고서를 검사할 수 있습니다."; [ -f "${1:-}" ] || die "사용법: ar.sh report <report.html>"; local d="$STATE/report.data"; contract "$STATE/contract.conf"; data | sed 's#</#<\\/#g' > "$d"
  bash "$SKILL/scripts/check-report.sh" "$1" --data "$d" || exit 1; local r="${1%.html}.review.md"; [ -f "$r" ] || die "검수 기록이 없습니다: $r"; bash "$SKILL/scripts/check-report.sh" --review "$r" "$1" || exit 1
  save report "$(git hash-object "$1")"; cp "$1" "$AR_HOME/reports/$(basename "$STATE").html"; say "최종 보고서: $AR_HOME/reports/$(basename "$STATE").html"; }
cmd_close() {
  load; pulse; local w f c; MAINWT="${ST[main]}"; if [ "${1:-}" != --abandon ]; then [ "${ST[phase]}" = done ] || die "ar.sh finish를 먼저 실행하십시오."; [ -n "${ST[report]:-}" ] || die "검사를 통과한 보고서가 없습니다. 보고서 없이 끝내려면 --abandon을 사용하십시오."; fi
  for w in "$MAINWT"/.claude/worktrees/ar-"$NAME" "$MAINWT"/.claude/worktrees/ar-"$NAME"-w[0-9]*; do [ -d "$w" ] || continue
    if [ -n "$(W "$w" status --porcelain)" ]; then W "$w" add -A; c="$(echo "autoresearch($NAME): 측정하지 않은 변경" | W "$w" commit-tree "$(W "$w" write-tree)" -p HEAD)"; G update-ref "$REFS/unmeasured/$(basename "$w")" "$c"; say "측정하지 않은 변경 보존: $REFS/unmeasured/$(basename "$w")"; fi
    [ -d "$w/.ar-report" ] && { mkdir -p "$STATE/report"; cp -r "$w/.ar-report/." "$STATE/report/"; }; done
  cd "$MAINWT" || exit 1; for w in "$STATE"/run/*/* "$MAINWT"/.claude/worktrees/ar-"$NAME" "$MAINWT"/.claude/worktrees/ar-"$NAME"-w[0-9]*; do [ -d "$w" ] || continue; G worktree remove --force "$w" 2>/dev/null; [ ! -d "$w" ] || say "폴더를 지우지 못했습니다. 다른 폴더로 이동한 뒤 삭제하십시오: $w"; done
  if [ "${ST[phase]}" = run ] && [ -f "$STATE/contract.conf" ]; then contract "$STATE/contract.conf"; [ "$KIND" != single ] || [ "$(G rev-parse "$TRUNK")" = "${ST[base]}" ] || { export_branch "$(G rev-parse "$TRUNK")" "autoresearch/$NAME/unverified"; say "주의: 봉인 입력으로 확인하지 않은 변경입니다."; }; fi
  for f in "$AR_HOME"/active/*; do [ -f "$f" ] && grep -qxF "state=$STATE" "$f" && rm -f "$f"; done; rm -f "$AR_HOME/pending/$(cut -c1-6 <<< "${ST[hash]:-none}")"; save phase closed; say "실험을 종료했습니다. 시도 이력은 $REFS/trials/에 남아 있습니다."
}
cmd_help() { cat <<'H'
ar.sh [-C <worktree>] <명령>
  init <이름> [--from <commit>]  실험용 worktree와 계약서 초안 생성
  contract                       계약서 확정, 사용자에게 보여 줄 설명과 승인 코드 출력
  attach                         다른 세션에서 재개할 때 승인 코드 재발급
  qualify                        자격 시험
  trial --approach --title --why [--source] [--hypothesis]  변경을 측정하고 판정
  start <구성 번호>              지표가 여러 개일 때 출발점 변경
  worker                         작업자용 worktree 추가
  note <교훈>, status [개수]     교훈 기록, 진행 상황 조회
  finish [--reason] [--pick]     정리, 봉인 입력 측정, 결과 브랜치 생성
  data [파일], report <html>     결과 내보내기, 보고서 검사
  close [--abandon]              worktree 정리와 세션 제한 해제
H
}
[ "${1:-}" = -C ] && { cd "$2" || die "폴더가 없습니다: $2"; shift 2; }
cmd="${1:-help}"; shift || true; WK=1; HYP=
case "$cmd" in init|contract|attach|qualify|trial|start|worker|note|status|finish|data|report|close|help) "cmd_$cmd" "$@";; *) die "알 수 없는 명령: $cmd";; esac
