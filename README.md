# kstack

Personal plugins for coding agents such as Claude Code and Codex.

## Installation

```bash
claude plugin marketplace add PubCyBerry/kstack
claude plugin install kstack@kstack
```

## Update

```bash
claude plugin marketplace update kstack
claude plugin update kstack@kstack
```

Run both commands in order. `claude plugin update` alone does not fetch a new release. Restart Claude Code or run `/reload-plugins` to apply the update.

## Uninstall

```bash
claude plugin marketplace remove kstack
```

Removing the marketplace also uninstalls the kstack plugin.

## Structure

| Path | Description |
|---|---|
| `.claude-plugin/marketplace.json` | Marketplace definition |
| `plugins/kstack/.claude-plugin/plugin.json` | Plugin manifest |
| `plugins/kstack/skills/` | Skills |
| `plugins/kstack/agents/` | Subagents |

## License

[MIT](LICENSE). Some files are adapted from other projects; see [third-party notices](plugins/kstack/THIRD_PARTY_NOTICES.md).
