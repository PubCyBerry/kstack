# Skill Card: `autoresearch`

## Description

기능, 모듈, 작업, 모델의 지표를 개선하거나 가설을 검증하는 연구 루프를 실행합니다. 에이전트가 변경을 하나씩 제안하면 실행기가 측정하고 판정하며, 모든 시도를 git에 남깁니다. 끝나면 읽기 쉬운 HTML 보고서를 작성합니다.

This skill is ready for commercial and non-commercial use under the MIT license.

## Owner

PubCyBerry <https://github.com/pubcyberry>

## License / Terms of Use

MIT. See [LICENSE](../../LICENSE).

## Use Case

측정할 수 있는 목표를 두고 여러 방법을 자동으로 실험하려는 개발자와 연구자

## Deployment Geography

Global.

## Requirements / Dependencies

| 단계 | 필요한 것 |
| --- | --- |
| 실험 | Claude Code, kstack 플러그인의 hook, git 2.40 이상, bash 5 이상 또는 Windows PowerShell 5.1 이상 |
| 보고서 검사 | Chrome, Edge, Chromium 중 하나 |
| 화면 녹화(선택) | ffmpeg |

## Known Risks and Mitigations

| 위험 | 완화 방법 |
| --- | --- |
| 지시를 잘못 이해한 채 진행 | 이해한 내용과 가정을 보여 주고, 사용자가 승인 코드를 입력해야 측정 가능 |
| 사용자의 작업 훼손 | 전용 worktree에서만 수정. main 이동, 병합, push 거부 |
| 측정 노이즈나 과적합 | 자격 시험, 반복 측정, 감사용 입력, 봉인 입력 |
| 평가 코드나 기록 조작 | 승인 시점의 hash와 다르면 시도 거부, hook에서 수정 거부, 기록에 이전 기록의 hash 포함 |
| 에이전트가 작성한 스크립트를 통한 우회 | 완전히 막지 못함. 더 강한 격리가 필요하면 Docker 컨테이너에서 측정 |
| 일반 세션에 미치는 영향 | 진행 중인 실험이 없으면 hook이 규칙을 읽지 않고 종료 |

## Side Effects

- 저장소: `autoresearch/<이름>/` 브랜치, `refs/autoresearch/`, `refs/notes/autoresearch`, `.claude/worktrees/ar-<이름>`, `.git/info/exclude`, `extensions.worktreeConfig` 설정
- 사용자 폴더: `~/.kstack/autoresearch/`에 기록과 보고서 저장

## References

- [연구 보고서의 규칙과 예제](../write-document/references/research-report.md)
- [autoresearch 보고서 규칙](references/report-rules.md)
- [평가 설계](references/designing-evals.md)
- [측정 환경](references/environments.md)
- [여러 에이전트로 진행](references/swarm.md)
