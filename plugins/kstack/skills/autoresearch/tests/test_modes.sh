#!/usr/bin/env bash
# Pareto frontier, blind judge, hypotheses, and parallel workers. Run one part with: test_modes.sh <pareto|judge|research|swarm|race|faults|audit|qualify>
. "$(dirname "$0")/lib.sh"; part="${1:-all}"; want() { [ "$part" = all ] || [ "$part" = "$1" ]; }
begin() { rm -rf "$T/repo" "$AR_HOME"; repo "${2:-100 0 80}"; ar init "$1" >/dev/null; wt "$1"; }
go() { local o; o="$(ar contract)"; approve "$o" >/dev/null; o="$(ar qualify)"; has "$1 qualification" "$o" "자격 시험을 통과"; [ $FAILS = 0 ] || finish_tests; }
step() { echo "$1" > src/f.txt; ar trial --approach "$2" --title "$2 $1" --why w; }
M2=$'[metric "time"]\nlabel = 시간\nbetter = lower\nminEffect = 2%\n[metric "acc"]\nlabel = 정확도\nunit = %\nbetter = higher\nminEffect = 0.5\nlimit = min 70'
if want pareto; then begin p; toy_eval "$M2"; go pareto
  o="$(step '80 0 80.4' fast)"; has "dominating configuration accepted" "$o" "accepted"; hasnt "baseline leaves the frontier" "$o" "프런티어: 기준"
  has "trade-off accepted" "$(step '60 0 76' trade)" "accepted"; o="$(step '85 0 78' bad)"; has "dominated rejected" "$o" "rejected"; has "both kept" "$o" "프런티어: 1 2"
  has "below the limit rejected" "$(step '30 0 60' cheap)" "허용 범위 초과"; has "start point" "$(ar start 1)" "구성 1"; has "start point files" "$(cat src/f.txt)" "80 0 80.4"
  has "slightly worse than a frontier point rejected" "$(step '81.5 0 79.6' same)" "rejected"; v="$(ls "$AR_HOME"/exp/*/vars)"; sed -i 's/^period=.*/period=1/' "$v"
  o="$(step '82 40 79.5' overfit)"; has "overfit configuration removed by the audit" "$o" "불합격, 시도 6"; has "evicted configuration restored" "$o" " 복구"; ar status > "$T/o"; has "status lists the frontier" "$(cat "$T/o")" "구성 2:"
  has "finish needs a pick" "$(ar finish --reason t)" "--pick"; o="$(ar finish --reason t --pick 1,2)"; has "sealed for both" "$o" "봉인 입력, 2: 개선 확인"; has "result branches" "$(git branch --list 'autoresearch/p/result-*' | wc -l | tr -d ' ')" "2"; fi
if want judge; then begin j; toy_eval $'[metric "win"]\nlabel = 블라인드 비교 우세\nbetter = higher\nminEffect = 0.5\nsource = judge\n[judge]\ncommand = bash .autoresearch/judge.sh'
  echo 'a=$(cut -d" " -f3 "$AR_A/src/f.txt"); b=$(cut -d" " -f3 "$AR_B/src/f.txt"); [ "$a" = "$b" ] && echo tie || { [ "$a" -gt "$b" ] && printf "A\r\n" || echo B; }' > .autoresearch/judge.sh; echo 'echo "100 0 70" > src/f.txt' > .autoresearch/worse.sh; go judge
  has "better output wins" "$(step '100 0 90' q)" "accepted"; has "worse output loses" "$(step '100 0 85' q)" "rejected"; has "tie is not an improvement" "$(step '99 0 90' q)" "rejected"; fi
if want research; then begin r; toy_eval $'[goal]\nkind = research\n[metric "effect"]\nlabel = 효과\nbetter = higher\nminEffect = 1'; { printf '[metric "valid"]\nlabel = 유효 표본\nbetter = higher\nrole = guard\nlimit = min 90\n'; cat .autoresearch/contract.conf; } > "$T/c"; cp "$T/c" .autoresearch/contract.conf
  cat > .autoresearch/measure.sh <<'M'
[ "$AR_HYPOTHESIS" = h5 ] && echo metric valid 0 || echo metric valid 100; [ "$AR_HYPOTHESIS" = null ] && e=0 || e="$(cat "src/$AR_HYPOTHESIS")"; [ -n "$e" ] || exit 0; awk -v e="$e" -v s="$AR_SEED" 'BEGIN{printf "metric effect %.4f\n",e+(s%2?.4:-.4)}'
M
  go research; h() { echo "$2" > "src/$1"; ar trial --approach a --title "$1" --why w --hypothesis "$1"; }
  has "supported" "$(h h1 3)" "supported"; has "refuted" "$(h h2 0.2)" "refuted"; has "unresolved" "$(h h3 1.0)" "unresolved"; o="$(h h4 '')"; has "missing value is a failed trial" "$o" "failed"; has "missing value is named" "$o" "effect"; o="$(h h5 3)"; has "invalid measurement supports nothing" "$o" "unresolved, valid 허용 범위 초과"; o="$(ar finish --reason t)"; has "retested on sealed inputs" "$o" "봉인 입력, 2"
  begin rc; toy_eval $'[goal]\nkind = research\n[metric "effect"]\nlabel = 효과\nbetter = higher\nminEffect = 1'; sed -i 's/^command = bash .*/&\nparallel = true/' .autoresearch/contract.conf
  cat > .autoresearch/measure.sh <<'M'
[ "$AR_HYPOTHESIS" = null ] && e=0 || e="$(cat src/shared)"; [ "$AR_HYPOTHESIS" != slow ] || { touch "$SLOW"; while [ ! -e "$SLOW.go" ]; do sleep .2; done; }; awk -v e="$e" -v s="$AR_SEED" 'BEGIN{printf "metric effect %.4f\n",e+(s%2?.4:-.4)}'
M
  export SLOW="$T/slow"; go research; echo 3 > src/shared; has "shared code, effect 3" "$(ar trial --approach a --title t1 --why w --hypothesis h1)" "supported"; ar worker >/dev/null
  cd "$T/repo/.claude/worktrees/ar-rc-w2"; echo x > src/note; ar trial --approach b --title t2 --why w --hypothesis slow > "$T/slow.out" & while [ ! -e "$SLOW" ]; do sleep .2; done
  wt rc; echo 0 > src/shared; has "later trial changes the shared code" "$(ar trial --approach a --title t3 --why w --hypothesis h3)" "refuted"; touch "$SLOW.go"; wait; has "measured before the change" "$(cat "$T/slow.out")" "supported"
  wt rc; o="$(ar finish --reason t)"; for i in 1:3 2:3 3:0; do has "trial ${i%:*} rechecked at its own commit" "$(grep -A1 "봉인 입력, ${i%:*}:" <<< "$o")" "효과 ${i#*:},"; done; fi
if want race; then begin c; toy_eval $'[metric "time"]\nlabel = 시간\nbetter = lower\nminEffect = 2%'; sed -i 's/^command = bash .*/&\nparallel = true/' .autoresearch/contract.conf
  sed -i '1i [ ! -e "$SLOW.$AR_SPLIT" ] || { touch "$SLOW"; while [ ! -e "$SLOW.go" ]; do sleep .2; done; }' .autoresearch/measure.sh; export SLOW="$T/slow"; go race; ar worker >/dev/null; w2="$T/repo/.claude/worktrees/ar-c-w2"
  until_file() { local i; for i in $(seq 300); do [ -e "$1" ] && return; sleep .2; done; bad "timeout: $1"; finish_tests; }; vars="$(ls "$AR_HOME"/exp/*/vars)"; val() { grep "^$1=" "$vars" | cut -d= -f2; }
  sed -i 's/^period=.*/period=1/' "$vars"; touch "$SLOW.audit"; step '90 0 80' one > "$T/a" & until_file "$SLOW"; cd "$w2"; echo '80 0 80' > src/f.txt; ar trial --approach two --title t --why w > "$T/b" & i=0; while [ "$(val trials)" != 2 ] && [ $((i += 1)) -lt 300 ]; do sleep .2; done; touch "$SLOW.go"; wait
  has "trial count survives another worker's audit" "$(val trials)" 2; rm -f "$SLOW"*; wt c; has "next trial gets a new number" "$(step '70 0 80' three)" "시도 3"; hasnt "no duplicate trial numbers" "$(grep -o '"type":"trial","id":[0-9]*' "${vars%vars}ledger.jsonl" | sort | uniq -d)" trial
  echo '60 0 80' > src/f.txt; echo a > "$w2/src/w2.txt"; hook Bash command "bash ar.sh trial"; hook Bash command "bash ar.sh trial"; o="$(script ar trial --approach one --title t --why w 2>&1)"; cd "$w2"; o2="$(script ar trial --approach two --title t --why w 2>&1)"; has "two hook confirmations, first call" "$o" "시도 4"; has "two hook confirmations, second call" "$o2" "시도 5"
  echo b > src/w2.txt; has "third call without a hook refused" "$(script ar trial --approach two --title t --why w 2>&1)" "확인값이 없습니다"
  touch "$SLOW.dev"; ar trial --approach two --title t --why w > "$T/b" & until_file "$SLOW"; rm "$SLOW.dev"; wt c; t="$(git rev-parse autoresearch/c/trunk)"; o="$(ar finish --reason t)"; has "finish during a trial" "$o" "봉인 입력, trunk"; t="$(git rev-parse autoresearch/c/trunk)"; touch "$SLOW.go"; wait
  has "late result refused" "$(cat "$T/b")" "실험이 종료되어"; has "trunk unchanged after finish" "$(git rev-parse autoresearch/c/trunk)" "$t"; has "phase stays done" "$(val phase)" "done"; fi
if want faults; then begin f "100 100"; toy_eval $'[metric "time"]\nlabel = 시간\nbetter = lower\nminEffect = 2%\n[metric "mem"]\nlabel = 메모리\nbetter = lower\nrole = guard\nlimit = max 105%'
  sed -i -e 's/^command = "grep.*/command = bash .autoresearch\/check.sh/' -e 's/^editable = .*/&\neditable = *.sh/' .autoresearch/contract.conf; echo 'read -r c m < src/f.txt; echo "$((c * 106 / 100)) $m" > src/f.txt' > .autoresearch/worse.sh
  echo 'if grep -q "[0-9n]" src/f.txt && ! grep -q broken src/f.txt; then exit 0; fi; printf "\033[31mred\033[0m \001\n"; exit 1' > .autoresearch/check.sh
  cat > .autoresearch/measure.sh <<'M'
read -r c m < src/f.txt; [ ! -e "$FLAG.$AR_SPLIT" ] || exit 3; if [ -e "$FLAG.slow" ]; then touch "$FLAG.on"; sleep 30; fi
printf 'metric time %s\nmetric mem %s\nmetric mem %s\n' "$c" "$m" "$m"
M
  export FLAG="$T/flag"; go faults; t() { echo "$1" > src/f.txt; ar trial --approach "$2" --title t --why w; }; dir="$(ls -d "$AR_HOME"/exp/*)"
  o="$(t 'nan 100' a)"; has "NaN is a failed trial" "$o" "failed"; has "NaN is named" "$o" "time nan"; has "infinity is a failed trial" "$(t 'inf 100' a)" "failed"; has "gain below minEffect rejected" "$(t '99 100' b)" "최소 개선폭 2 미달"
  echo 'echo metric time 1' > .autoresearch/measure.sh; has "evaluation code cannot be a candidate" "$(ar trial --approach a --title t --why w)" "수정 범위를 벗어난"; git -c core.hooksPath=/none checkout -q -- .
  has "within the limit" "$(t '90 104' c)" "accepted"; o="$(t '80 107' c)"; has "limit holds against the original code" "$o" "rejected"; has "limit reason" "$o" "처음 코드와 비교해"; has "back within the limit" "$(t '80 103' c)" "accepted"
  has "check fails with control characters" "$(t broken d)" "failed"; ar data "$T/d.json" >/dev/null; node -e 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))' "$T/d.json" 2>/dev/null && ok "data stays valid JSON" || bad "data stays valid JSON"
  touch "$FLAG.slow"; t '70 100' e > "$T/o" 2>&1 & i=0; while [ ! -e "$FLAG.on" ] && [ $((i += 1)) -lt 300 ]; do sleep .2; done; p="$(head -n 1 "$dir"/running/*)"; [ "$IMPL" = ps1 ] && command -v taskkill >/dev/null && MSYS_NO_PATHCONV=1 taskkill /T /F /PID "$p" >/dev/null 2>&1 || kill -9 "$p"; wait; rm -f "$FLAG".*
  has "next trial after a killed one" "$(t '75 100' e)" "시도 9: accepted"; has "killed trial is recorded" "$(grep '"id":8,' "$dir/ledger.jsonl")" "측정 도중 중단"
  touch "$FLAG.sealed"; has "sealed measurement fails" "$(ar finish --reason t)" "다시 실행하면"; has "no trial after sealing starts" "$(t '70 100' e)" "단계가 아닙니다"; git -c core.hooksPath=/none checkout -q -- .
  rm "$FLAG.sealed"; o="$(ar finish)"; has "sealed measurement resumes" "$o" "이어서"; has "sealed result" "$o" "개선 확인"; has "sealed only once" "$(ar finish)" "한 번만"
  begin f2 "100 100"; has "names reserved for workers" "$(cd "$T/repo" && rm -f "$AR_HOME"/active/* && ar init x-w2)" "실험 이름에 쓸 수 없습니다"; fi
if want audit; then T0="$T"; mkdir -p "$T/a b"; T="$T/a b"; AR_HOME="$T/home"; begin a "100 100 0"; m1=$'[metric "time"]\nlabel = 시간\nbetter = lower\nminEffect = 2%'; m3="$m1"$'\n[metric "mem"]\nlabel = 메모리\nbetter = lower\nminEffect = 2%'
  files() { toy_eval "$1"; sed -i 's/^command = "grep.*/command = "[ -s src\/f.txt ] \&\& grep -q [0-9] src\/f.txt"/' .autoresearch/contract.conf; echo 'read -r c m x < src/f.txt; echo "$((c * 106 / 100)) $m $x" > src/f.txt' > .autoresearch/worse.sh
    printf '%s\n' 'read -r c m x < src/f.txt; [ "$x" != crash ] || [ "$AR_SPLIT" = dev ] || { echo wrong result >&2; exit 3; }; [ "$x" != fit ] || [ "$AR_SPLIT" = dev ] || c=120; echo "metric time $c"; echo "metric mem $m"' > .autoresearch/measure.sh; }
  every() { sed -i 's/^period=.*/period=1/' "$(ls -d "$AR_HOME"/exp/*)/vars"; }
  files "$m1"; echo 'exit 9' >> .autoresearch/measure.sh; o="$(ar contract)"; approve "$o" >/dev/null; has "qualification stops on a broken script" "$(ar qualify)" "측정에 실패"; allowed "script can be repaired" Edit file_path "$PWD/.autoresearch/measure.sh"
  sed -i '$d' .autoresearch/measure.sh; has "repair needs a new approval" "$(ar qualify)" "contract부터"; go repaired; denied "evaluation frozen after qualification" Edit file_path "$PWD/.autoresearch/measure.sh"
  every; has "crash on audit inputs fails the audit" "$(step '90 100 crash' x)" "불합격, 시도 1 제외"; every; has "run goes on" "$(step '90 100 0' x)" "감사: 통과"
  v="$(ls -d "$AR_HOME"/exp/*)/vars"; sed -i "s/^last=.*/last=$(($(date +%s) - 43200))/" "$v"; hasnt "paused time is not charged" "$(step '80 100 0' x)" "예산"; SID=s9; export CLAUDE_CODE_SESSION_ID=s9; o="$(ar attach)"; has "resume advice" "$(approve "$o")" "ar.sh status"; SID=sess-1; export CLAUDE_CODE_SESSION_ID=sess-1; o="$(ar attach)"; approve "$o" >/dev/null
  sed -i 's/^used=.*/used=99999/' "$v"; has "time budget still ends the run" "$(step '70 100 0' x)" "시간 예산을 모두"; git -c core.hooksPath=/none checkout -q -- .; has "abandon keeps unverified work apart" "$(ar close --abandon)" "autoresearch/a/unverified"; [ -z "$(git -C "$T/repo" branch --list autoresearch/a/result)" ] && ok "no result branch without sealed inputs" || bad "no result branch without sealed inputs"
  begin b "100 100 0"; files "$m3"; sed -i 's/^\[check\]/[judge]\ncommand = true\n&/; s/^label = 메모리/&\nsource = judge/; s/^minEffect = 2%/minEffect = 2/' .autoresearch/contract.conf; has "blind comparison on a frontier refused" "$(ar contract)" "블라인드 비교는"
  sed -i '/^source = judge/d; s/^editable = .*/editable = src\//' .autoresearch/contract.conf; has "folder as a scope refused" "$(ar contract)" "'src/*'처럼"; sed -i 's/^editable = .*/editable = src\/*\neditable = lib\/*/' .autoresearch/contract.conf; has "scope without files" "$(ar contract)" "'lib/*'와 일치하는"
  go frontier; every; o="$(step '80 100 fit' x)"; has "overfit configuration leaves" "$o" "불합격, 시도 1 제외"; has "new start point" "$o" "출발점을 기준으로"; has "files of the start point" "$(cat src/f.txt)" "100 100 0"; every; has "crashing configuration leaves" "$(step '80 100 crash' x)" "불합격, 시도 2 제외"
  o="$(ar finish --reason t)"; has "finish without an accepted configuration" "$o" "채택된 변경이 없습니다"; has "phase done" "$(ar status)" "단계: done"
  T="$T0"; AR_HOME="$T/home"; begin d; export CLAUDE_CODE_SESSION_ID=s8 SID=s8; has "draft resumed in another session" "$(ar attach)" "계약서를 작성하는 단계"; has "draft can be closed" "$(ar close --abandon)" "종료했습니다"; export CLAUDE_CODE_SESSION_ID=sess-1 SID=sess-1
  if [ "$IMPL" = bash ]; then for i in 0:0 1:10 2:11.3 3:12.6; do echo "t 0 0 ${i#*:} 1" > "$T/${i%:*}"; done; fr() { awk -v mode=front -v defs="t:lower:rel:2:goal:" -f "$SK/scripts/stats.awk" "$@" | tr '\n' ' '; }; has "frontier never empties on a chain of ties" "$(fr "$T/0" "$T/1" "$T/2" "$T/3")" "2 "; fi; fi
if want swarm; then begin s; toy_eval $'[metric "time"]\nlabel = 시간\nbetter = lower\nminEffect = 2%'; echo "one" > "$T/x"; go swarm
  o="$(ar worker)"; has "second worktree" "$o" "작업자 2"; has "worker limit" "$(ar worker)" "2개입니다"; allowed "worker may edit its own worktree" Edit file_path "$T/repo/.claude/worktrees/ar-s-w2/src/f.txt"
  cd "$T/repo/.claude/worktrees/ar-s-w2"; echo add > src/new.txt; echo '95 0 80' > src/f.txt; wt s; echo other > src/other.txt; echo '100 0 80' > src/f.txt; o="$(step '90 0 80' one)"; has "first worker accepted" "$o" "accepted"
  cd "$T/repo/.claude/worktrees/ar-s-w2"; has "stale conflicting change" "$(ar trial --approach two --title t --why w)" "conflict"; has "worker reset to the new trunk" "$(cat src/f.txt)" "90 0 80"
  cp src/other.txt src/copy.txt; has "worker continues" "$(step '80 0 80' two)" "accepted"; wt s; echo more > src/more.txt; o="$(ar trial --approach one --title noop --why w)"; has "change is remeasured on the latest trunk" "$o" "time: "; hasnt "old base is not used" "$o" "90."; fi
if want qualify; then begin q; toy_eval $'[metric "time"]\nlabel = 시간\nbetter = lower\nminEffect = 2%'; echo 'exit 0' > .autoresearch/cheat.sh; o="$(ar contract)"; approve "$o" >/dev/null; o="$(ar qualify)"; has "weak correctness check fails" "$o" "속임수: 불합격"; allowed "contract editable again" Edit file_path "$PWD/.autoresearch/cheat.sh"
  echo 'echo "" > src/f.txt' > .autoresearch/cheat.sh; echo 'exit 0' > .autoresearch/worse.sh; o="$(ar contract)"; approve "$o" >/dev/null; has "insensitive measurement fails" "$(ar qualify)" "민감도: 불합격"
  toy_eval $'[metric "time"]\nlabel = 시간\nbetter = lower\nminEffect = 0.05%'; o="$(ar contract)"; approve "$o" >/dev/null; has "noise too large for the goal" "$(ar qualify)" "노이즈: 불합격"
  sed -i 's/editable = .*/editable = **/' .autoresearch/contract.conf; has "unlimited scope refused" "$(ar contract)" "쓸 수 없는 경로"; fi
finish_tests
