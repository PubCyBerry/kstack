# kstack

Personal plugins for agent such as claude code, codex etc.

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
