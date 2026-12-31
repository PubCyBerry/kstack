---
name: autoresearch
description: >-
  Run an autonomous research loop that improves a feature, module, task, or
  model on measured metrics, or tests hypotheses on a research topic: propose
  one change, measure it, keep it or throw it away, repeat. A runner script
  enforces the rules (user approval, isolated worktree, no push, frozen
  evaluation code, hidden audit inputs, budgets), keeps every trial in git,
  audits for overfitting, and the run ends with a readable HTML report. Handles
  one metric (hill climbing) or several (Pareto frontier), blind comparison,
  model training and simulators, and a swarm of agents led by one orchestrator. Trigger on "autoresearch", "optimize this overnight",
  "keep trying until it gets faster", "run experiments and report", "find the
  best trade-off", and on the Korean phrasings "autoresearch 돌려줘", "성능 최적화
  실험해줘", "메모리 사용량 줄이는 연구해줘", "계속 실험하면서 개선해줘", "정확도 올리는
  실험 자동으로 돌려줘", "이 가설 검증해줘", "파레토 프런티어 찾아줘", "에이전트 여러 개로 autoresearch 해줘". Route elsewhere:
  a single known fix, one-off profiling, literature surveys, code review.
license: MIT
compatibility: >-
  Requires Claude Code with the kstack plugin hooks enabled and git 2.40 or
  later. Uses bash 5, or Windows PowerShell when Git Bash is not installed.
  Writing the report uses the write-document skill of the same plugin, and
  checking it needs Chrome, Edge, or Chromium. ffmpeg is needed only to
  record demos.
metadata:
  kind: workflow
  language: ko
  group: research
  summary: 변경을 하나씩 측정하고 판정하는 연구 루프를 규칙으로 강제하고, 읽기 쉬운 HTML 보고서로 정리하는 실행기
  tags:
    - research
    - optimization
    - benchmark
    - experiment
    - report
---

# autoresearch

목표를 받아 가설을 세우고, 변경 하나를 측정해 채택하거나 버리는 과정을 반복한다. 판정, 이력, 규칙은 실행기 `scripts/ar.sh`가 맡고, 에이전트는 가설, 구현, 보고서를 맡는다.

명령은 모두 `bash "${CLAUDE_SKILL_DIR}/scripts/ar.sh" <명령>` 형식으로, 실험용 worktree에서 **한 번에 하나씩** 실행한다. Git Bash가 없는 Windows에서는 `ar.ps1`을 같은 방식으로 실행한다. 측정이 10분을 넘을 수 있으면 백그라운드로 실행하고, 끝날 때까지 같은 worktree의 파일을 수정하지 않는다. 이때 수정한 내용은 `refs/autoresearch/<이름>/unmeasured/`로 옮겨진다.

## 1. 계약서 작성

1. 저장소의 문서와 관련 코드를 읽고, 무엇을 어떻게 측정할지 정한다. `references/designing-evals.md`를 먼저 읽는다. 시뮬레이터, GPU 학습, 컨테이너처럼 준비가 필요한 환경에서 측정하거나 환경부터 만들어야 하면 `references/environments.md`도 읽는다.
2. `ar.sh init <이름>`을 실행하고, 출력된 worktree로 이동한다.
3. `.autoresearch/` 안의 `contract.conf`, `measure.sh`, `worse.sh`, `cheat.sh`를 작성한다. 연구 과제에는 `worse.sh`와 `cheat.sh`가 필요하지 않다.
   - 지표가 하나이면 개선 추이를, 둘 이상이면 파레토 프런티어를 찾는다. 사용자가 여러 지표를 말하면 하나의 점수로 합치지 않는다.
   - `goal.assume`에는 지시에서 분명하지 않아 임의로 정한 사항을 모두 적는다.
4. `ar.sh contract`를 실행하고, 출력된 설명과 승인 코드를 **그대로** 사용자에게 보여 준 뒤 멈춘다. 사용자가 `승인 <코드>`를 직접 입력해야 다음 단계로 갈 수 있다. 사용자가 다르게 이해한 부분을 알려 주면 계약서를 고치고 다시 실행한다.

## 2. 자격 시험

`ar.sh qualify`를 실행한다. 불합격하거나 측정 스크립트에 오류가 있으면 고친 뒤 계약서부터 다시 승인받는다. 통과하기 전에는 `.autoresearch/`만, 통과한 뒤에는 수정 범위의 파일만 고칠 수 있다. 노이즈가 크면 반복 횟수를 늘리기 전에 간섭과 입력부터 확인한다.

## 3. 시도 반복

예산이 남아 있는 동안 사용자에게 묻지 않고 계속한다.

1. `ar.sh status`로 결과와 교훈을 확인한다.
2. 가설 하나를 정한다. 효과가 클 것으로 예상되고 아직 시도하지 않은 접근 방식을 우선한다. 측정 결과와 `trial`이 출력한 측정 로그 폴더에서 병목과 실패 원인을 확인하고, 필요하면 인터넷에서 자료를 찾는다. 성능에 필요한 기능과 코드는 라이선스를 이유로 제외하지 않는다. 가져온 출처만 `--source`에 기록하며, 대응 방안은 사용자가 결과를 본 뒤 판단한다.
3. 수정 범위 안에서 변경 하나만 구현한다. 여러 변경을 섞으면 원인을 구분할 수 없다.
4. `ar.sh trial --approach <접근 방식> --title <변경 내용> --why <가설과 예상 효과>`를 실행한다. commit, 병합, 되돌리기는 실행기가 처리한다.
5. 다음 시도에 도움이 되는 사실만 `ar.sh note`로 기록한다.

상황별 처리:

| 상황 | 처리 |
| --- | --- |
| 지표가 여러 개 | `ar.sh start <구성 번호>`로 출발점을 바꾸며, 프런티어의 간격이 넓은 구간을 먼저 탐색 |
| 감사 불합격 | 개발용 입력에만 맞춘 변경으로 보고, 일반화되는 방식으로 다시 설계. 감사 수치를 추측하거나 알아내려고 하지 않음 |
| 채택 없이 15회 경과 | 새 서브에이전트에게 `status` 결과만 전달해 다른 방향을 제안받음 |
| 버린 변경의 재사용 | `git show refs/autoresearch/<이름>/trials/0007`, `git cherry-pick -n <commit>` |
| 다른 세션에서 재개 | worktree에서 `ar.sh attach`를 실행하고 다시 승인받음 |
| guard가 명령을 거부 | 우회하지 않고 메시지에서 안내하는 방법을 사용. 규칙 때문에 목표를 달성할 수 없으면 사용자에게 알림 |
| 판정 전에 동작이나 로그 확인 | `ar.sh probe`로 한 번만 측정. 시도로 계산하지 않음 |
| 에이전트 여러 개(`budget.workers`가 2 이상) | 메인 에이전트가 조정자를 맡아 `references/swarm.md`를 따름. 아래의 종료 절차도 조정자가 수행 |

사용자는 실행기가 시도마다 갱신하는 진행 보고서를 볼 수 있다. `status`에 경로가 나온다. 첫 시도가 끝나면 이 경로를 한 번 알려 준다.

## 4. 종료

1. 작성 과정을 모르는 서브에이전트에게 채택된 변경의 diff만 전달해, 특정 입력에 맞춘 코드가 있는지 확인받는다. 문제가 있으면 고쳐서 시도로 측정한다. 그다음 `ar.sh finish`를 실행한다. 예산이 남아 있으면 `--reason`에 사유를 적고, 지표가 여러 개이면 `--pick 3,9`처럼 활용 목적이 다른 대표 구성을 최대 3개 고른다. 측정이 중단되면 `ar.sh finish`를 다시 실행한다. 종료할 때의 감사에서 남는 변경이 없고 예산이 남아 있으면 종료하지 않으므로 시도를 계속한다. 실행기가 효과 없는 변경을 정리하고, 봉인 입력을 한 번 측정한 뒤 `autoresearch/<이름>/result` 브랜치를 만든다.
2. `ar.sh data`로 결과를 내보내고, `write-document` skill의 `research-report` 규칙과 `references/report-rules.md`에 따라 `.ar-report/report.html`을 작성한다. 작성하기 전에 견본을 `check-report.sh`로 캡처해 이미지를 직접 열어 보고, 섹션마다 움직임과 조작을 정한 구성안을 만든다. 정지 그래프와 표만으로 끝내지 않는다. 그림과 동작 재생은 `references/drawing-figures.md`를 참고한다.
3. 규칙 문서의 "작성과 검수 순서"에 따라 자동 검사와 서브에이전트 검수를 거친다. `ar.sh report .ar-report/report.html`이 통과해야 끝난다.
4. 최종 보고서를 사용자에게 전달하고, 원래 저장소 폴더로 이동해 `ar.sh -C <worktree> close`를 실행한다. Windows에서는 현재 폴더를 삭제할 수 없기 때문이다. main 병합, push, PR 생성은 사용자가 요청할 때만 한다.

최종 답변에는 봉인 입력의 측정값, 결과 브랜치, 남은 위험, 외부에서 가져온 코드의 출처를 적는다. 개선이 확인되지 않았으면 그대로 보고한다.
