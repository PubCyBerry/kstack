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

## Development

Each extension has its own directory under [extensions](extensions/).
Register its `index.js` in the root [package.json](../package.json) under
`pi.extensions`. Keep helpers beside the entry point, as in
[async-shell](extensions/async-shell/), and put tests in [tests](tests/).

From the repository root, run the tests with Node.js 22.19 or newer.
Start a temporary Pi session with this checkout to try all three extensions.

```bash
node --test pi/tests/*.test.js
pi -e .
```

Ask Pi to run `sleep 12 && echo finished` with Bash. Check for a job ID after
10 seconds, one completion message and the full duration in `/tool-monitor`.
