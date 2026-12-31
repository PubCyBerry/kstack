#!/usr/bin/env bash
# One metric: approval, qualification, trials, rollback after a failed audit, and the final branch.
. "$(dirname "$0")/lib.sh"; repo
o="$(ar init demo)"; has "init" "$o" "실험용 worktree"; wt demo
toy_eval $'[metric "time"]\nlabel = 비용\nunit = ms\nbetter = lower\nminEffect = 2%\n[metric "mem"]\nlabel = 메모리\nbetter = lower\nrole = guard\nlimit = max 103%'
o="$(script ar contract 2>&1)"; has "call without the hook is refused" "$o" "확인값이 없습니다"
o="$(ar contract)"; has "contract shows the understanding" "$o" "이해한 목표: 비용 단축"; has "contract asks for approval" "$o" "승인 "
o2="$(ar qualify)"; has "measuring before approval is refused" "$o2" "승인되지 않은"
prompt "네 진행하세요" >/dev/null; prompt "$(grep -o '승인 [0-9a-f]\{6\}' <<< "$o" | head -1) 하지 마" >/dev/null; o2="$(ar qualify)"; has "only the exact phrase approves" "$o2" "승인되지 않은"
has "approval" "$(approve "$o")" "승인했습니다"; o="$(ar qualify)"; has "qualification" "$o" "자격 시험을 통과"; [ $FAILS = 0 ] || finish_tests
step() { echo "$1" > src/f.txt; ar trial --approach "$2" --title "$3" --why "test \"quote\" \\ back"; }
has "improvement accepted" "$(step '90 0 80' a 'ten percent')" "accepted"; has "worktree moves to the trunk" "$(cat src/f.txt)" "90 0 80"
has "regression rejected" "$(step '95 0 80' a 'worse')" "rejected"; has "rejected change is reverted" "$(cat src/f.txt)" "90 0 80"
has "broken code fails" "$(step 'x' b 'broken')" "failed"; has "guard metric limit" "$(step '89 0 80
' b 'noop'; echo)" "시도 4"
echo x > README.md; has "change outside the scope refused" "$(ar trial --approach a --title t --why w)" "수정 범위를 벗어난"; git -c core.hooksPath=/none checkout -q -- README.md
common="$T/repo/.git"; has "every trial has a ref" "$(git for-each-ref refs/autoresearch | grep -c trials)" "4"; has "note holds the result" "$(git notes --ref=autoresearch show refs/autoresearch/demo/trials/0001)" '"verdict":"accepted"'
git update-ref refs/heads/main HEAD 2>/dev/null && bad "main cannot move from the worktree" || ok "main cannot move from the worktree"; git commit -qm x --allow-empty 2>/dev/null; hasnt "main unchanged" "$(git log -1 --format=%s main)" "autoresearch"
v="$(ls "$AR_HOME"/exp/*/vars)"; sed -i 's/^period=.*/period=2/' "$v"
step '80 0 80' a 'real' >/dev/null; o="$(ar status)"; has "audit passed" "$(grep -c '"type":"audit","after":5,"pass":true' "$AR_HOME"/exp/*/ledger.jsonl)" "1"
step '82 10 80' c 'overfit one' >/dev/null; o="$(step '84 20 80' c 'overfit two')"; has "overfit caught by the audit" "$o" "감사: 불합격, 시도 6,7 제외"; hasnt "audit values stay hidden" "$o" "감사 개선폭"; has "trunk rolled back" "$(cat src/f.txt)" "80 0 80"
for i in 1 2 3 4 5; do o="$(step "8$i.5 0 80" d "miss $i")"; done; has "approach stopped after five misses" "$(step '70 0 80' d 'sixth')" "다른 접근 방식"; git -c core.hooksPath=/none checkout -q -- src
has "early finish needs a reason" "$(ar finish)" "--reason"; o="$(ar finish --reason 'test')"; has "sealed measurement confirms" "$o" "개선 확인"; has "sealed once only" "$(ar finish --reason again)" "한 번만"
has "result branch exists" "$(git log --format=%s autoresearch/demo/result | head -1)" "autoresearch(demo)"; hasnt "result branch has no evaluation files" "$(git ls-tree --name-only autoresearch/demo/result)" ".autoresearch"
o="$(ar data "$T/d.json")"; node -e 'const d=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log("trials",d.entries.filter(e=>e.type=="trial").length,"audits",d.audits.length,d.entries.at(-1).results[0].result)' "$T/d.json" > "$T/o" 2>&1; has "exported data is valid JSON" "$(cat "$T/o")" "trials 12 audits"
has "close needs a report" "$(ar close)" "보고서가 없습니다"; has "abandon closes" "$(ar close --abandon)" "종료했습니다"; cd "$T/repo"; [ ! -e .claude/worktrees/ar-demo ] && ok "worktree removed" || bad "worktree removed"; [ -z "$(ls "$AR_HOME/active")" ] && ok "session released" || bad "session released"
has "history survives" "$(git for-each-ref refs/autoresearch/demo/trials | wc -l | tr -d ' ')" "12"; has "user branch and files untouched" "$(git status --porcelain)$(git log --format=%s main)" "init"
finish_tests
