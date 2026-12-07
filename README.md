# kstack

개인 작업 방식에 맞춘 Claude Code 플러그인입니다. [pstack](https://github.com/cursor/plugins/tree/main/pstack)(MIT, Lauren Tan)에서 필요한 skill을 골라 Claude Code에 맞게 고쳐 담습니다.

## 설치

```bash
claude plugin marketplace add PubCyBerry/kstack
claude plugin install kstack@kstack
```

## 구조

| 경로 | 내용 |
|---|---|
| `.claude-plugin/marketplace.json` | 마켓플레이스 정의 |
| `plugins/kstack/.claude-plugin/plugin.json` | 플러그인 매니페스트 |
| `plugins/kstack/skills/` | skill. 추가 예정 |
| `plugins/kstack/agents/` | subagent. 추가 예정 |

## 출처

pstack에서 가져온 파일에는 원본의 MIT 저작권 고지를 함께 둡니다.
