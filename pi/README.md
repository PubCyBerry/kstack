# Pi extensions

Install the package from the repository root on each computer with Pi installed.
Tested with Pi 1.9.1.

```bash
pi install git:github.com/PubCyBerry/kstack
pi list
```

Use `pi config` to enable or disable individual extensions. Run
`pi update git:github.com/PubCyBerry/kstack` to update and
`pi remove git:github.com/PubCyBerry/kstack` to uninstall.

## async-shell

In interactive and RPC sessions, the model's `bash` tool returns its usual
result for short commands. After 10 seconds it returns a job ID, a running
status and the latest output. A running job has no exit code yet. Wait for
completion before using its results. The command keeps running in Pi and
reports back automatically, including up to 4,096 trailing characters.
A five-minute reminder leaves it running. Explicit timeouts still apply.

- `/jobs` lists active jobs and their output. Use `/jobs stop <id>` to request cancellation.
- The model can inspect and stop jobs with `shell_jobs`. Completion wakes the
  agent unless cancellation was requested.
- Up to four Bash commands can run at once per session, including foreground
  commands. An identical command in the same directory reuses the active job.
- Session shutdown, switching and `/reload` request cancellation through Pi.
  The OS can deny process termination. A cancellation request does not guarantee
  that the command stopped or that its side effects were rolled back.
- Print and JSON modes keep synchronous Bash behavior. User shell escapes,
  PowerShell and other tools keep their own execution policies.

This extension replaces the built-in `bash` tool. Enable only one Bash
replacement. It uses Pi's local executor, shell path and command prefix.
Keep it disabled if another extension supplies a sandbox or remote shell.

## tool-monitor

Run `/tool-monitor` to see totals and the five slowest top-level tool calls
on the current branch. Each row includes a session entry ID. The report reads
Pi's existing session history. A completed background job uses its full runtime.
Pending means no completion record exists on this branch, which can also occur
after a session switch. The initial handoff time is shown in that case.

## loop-guard

Two identical consecutive calls are allowed. The third is blocked with a hint.
On the fourth, Pi is asked to stop the loop if every result in that batch
requests termination. Different arguments, a different tool, a new user
message or a new session reset the count.

## output-speed

Shows output token throughput and tool usage in the footer status. Every state
has a readable label and an icon, and the status row stays present for the whole
session so the footer height does not jump between turns. It makes no network
requests: it reads only the deltas Pi already receives from the provider.

- Icons mark each metric: `⚡` output speed, `↓` output tokens, `🕒` TTFT, `⌛`
  generation time, `🔧` tools, `○` ready, `⏳` waiting, and `⚠` empty response.
- Before the first response the row reads `○ Output speed: no response yet`.
  When an assistant message starts it changes to `⏳ Output speed: waiting for
  first token...`, then updates every 200ms while output is arriving.
- Live updates read like `⚡ Output speed: ~42.3 tok/s`. The value is the
  estimated tokens in the last 2,000ms rolling window divided by the shorter of
  2,000ms and the time since the first delta. A stalled stream decays to zero.
  Live tokens are estimated from delta characters with Pi's `chars / 4`
  heuristic and marked with `~`.
- When the assistant message ends, the row reads like `⚡ Output speed: 46.7
  tok/s | ↓ Output tokens: 373 | 🕒 TTFT: 1.2s | ⌛ Generation time: 8.0s`.
  TTFT runs from `turn_start` to the first output delta. Generation time runs
  from the first delta to message end, so it excludes TTFT. Speed uses the
  provider-reported `usage.output` divided by generation time. If the provider
  reported no token count, the estimate is used and the values keep the leading
  `~`.
- The row also ends with a tool summary like `🔧 Tools: read ×3, bash ×2 | Total
  tool calls: 5`. Counts come from the current session branch when the session
  starts and after tree navigation, then each top-level `tool_execution_end`
  adds one call. Tool types are sorted by count, show at most four types, and
  add `+N more` when hidden. The total counts every call, including hidden
  types. Nested calls with `parentToolCallId` are not counted again.
- The layout adapts to the current terminal width on every paint and on resize.
  Wide terminals use full labels; narrower widths switch to compact labels and
  then icon-first fields, and reduce the number of visible tool types before
  falling back to the tool total. The final fallback truncates with `…` so the
  row never exceeds the terminal width.
- Empty or aborted responses without output show `⚠ Output speed: no output
  tokens` instead of clearing the row. A new assistant message changes the row
  back to the waiting state. Session shutdown or reload stops the refresh timer
  and clears the row. Print and JSON modes keep the extension inactive because
  they have no live footer.
- The timer exists only while a response is streaming, and each delta does only
  a constant-size append. Window pruning and footer updates happen on the
  200ms refresh tick instead of on every token, so streaming adds no per-token
  UI render work.

Start a temporary session with this checkout and ask for a long answer to see
live updates, followed by the final summary in the footer:

```bash
pi -e ./pi/extensions/output-speed/index.ts
```

Example rows:

```text
○ Output speed: no response yet | 🔧 Tools: none | Total tool calls: 0
⏳ Output speed: waiting for first token... | 🔧 Tools: read ×3, bash ×2 | Total tool calls: 5
⚡ Output speed: ~42.3 tok/s | 🔧 Tools: read ×3, bash ×2 | Total tool calls: 5
⚡ Output speed: 46.7 tok/s | ↓ Output tokens: 373 | 🕒 TTFT: 1.2s | ⌛ Generation time: 8.0s | 🔧 Tools: read ×3, bash ×2 | Total tool calls: 5
⚡ Output speed: ~18.7 tok/s | ↓ Output tokens: ~210 | 🕒 TTFT: 0.9s | ⌛ Generation time: 11.2s | 🔧 Tools: read ×3 | Total tool calls: 3
```

## Development

Each extension has its own directory under [extensions](extensions/).
Register its entry point (`index.ts` or `index.js`) in the root [package.json](../package.json) under
`pi.extensions`. Keep helpers beside the entry point, as in
[async-shell](extensions/async-shell/), and put tests in [tests](tests/).
Use `.ts` entry points and helpers when edits must apply on `/reload`.
Plain `.js` modules inside this `type: module` package stay cached by Node's
ESM loader even after Pi clears its extension cache.

From the repository root, run the tests with Node.js 22.19 or newer.
Start a temporary Pi session with this checkout to try all extensions.

```bash
node --test pi/tests/*.test.js
pi -e .
```

Ask Pi to run `sleep 12 && echo finished` with Bash. Check for a job ID after
10 seconds, one completion message and the full duration in `/tool-monitor`.
