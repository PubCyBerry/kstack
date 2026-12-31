# kstack

Personal plugins for coding agents, including Claude Code and Pi.

## Pi

```bash
pi install git:github.com/PubCyBerry/kstack
```

Run `pi update git:github.com/PubCyBerry/kstack` to update this package.
Use `pi config` to select individual extensions. See the [Pi guide](pi/README.md)
for job controls, limits and local development.

## Claude Code installation

```bash
claude plugin marketplace add PubCyBerry/kstack
claude plugin install kstack@kstack
```

## Output style

The plugin includes `fluent-output`, an output style with Korean writing rules. To use it, select it in `/config` or add this to `~/.claude/settings.json`:

```json
"outputStyle": "kstack:fluent-output"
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
| `package.json` | Pi package manifest |
| `pi/extensions/` | Pi extensions, one directory per extension |
| `pi/tests/` | Pi extension tests |
| `.claude-plugin/marketplace.json` | Marketplace definition |
| `plugins/kstack/.claude-plugin/plugin.json` | Plugin manifest |
| `plugins/kstack/skills/` | Skills |
| `plugins/kstack/agents/` | Subagents |
| `plugins/kstack/hooks/` | Hooks. Adds the current date and time to the context on every turn, and enforces the autoresearch rules in sessions that run an experiment |
| `plugins/kstack/output-styles/` | Output styles |

## License

[MIT](LICENSE). Some files are adapted from other projects; see [third-party notices](plugins/kstack/THIRD_PARTY_NOTICES.md).
