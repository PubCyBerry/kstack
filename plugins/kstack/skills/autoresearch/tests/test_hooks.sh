#!/usr/bin/env bash
# The commands in hooks.json, run by sh, bash, and Windows PowerShell exactly as registered. Claude Code uses sh on Linux, where it may be dash.
. "$(dirname "$0")/lib.sh"; export HOME="$T/h" USERPROFILE="$(cygpath -w "$T/h" 2>/dev/null || echo "$T/h")"; mkdir -p "$HOME"; unset AR_HOME; A="$HOME/.kstack/autoresearch"; R="$(cd "$SK/../.." && { pwd -W 2>/dev/null || pwd; })"
cmd() { node -e 'const h=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).hooks;process.stdout.write((process.argv[2]==="guard"?h.PreToolUse[0]:h.UserPromptSubmit[1]).hooks[0].command.split("${CLAUDE_PLUGIN_ROOT}").join(process.argv[3]))' "$R/hooks/hooks.json" "$1" "$R"; }
runs() { local c; c="$(cmd "$2")"; if [ "$1" != ps ]; then "$1" -c "$c"; else powershell.exe -NoProfile -Command "$c"; fi; }
push='{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"git push"}}'; shells="sh bash"; command -v powershell.exe >/dev/null && shells="sh bash ps"
for s in $shells; do rm -rf "$A"; o="$(runs $s guard <<< "$push" 2>&1)"; [ $? = 0 ] && [ -z "$o" ] && ok "$s: silent without an experiment" || bad "$s: silent without an experiment" "$o"; o="$(runs $s approve <<< '{"session_id":"s1","prompt":"승인 abcdef"}' 2>&1)"; [ -z "$o" ] && ok "$s: prompt hook silent" || bad "$s: prompt hook silent" "$o"
  mkdir -p "$A/active" "$A/pending" "$A/exp/x"; printf 'state=%s\nphase=run\n' "$T/h/.kstack/autoresearch/exp/x" > "$A/active/s1"; o="$(runs $s guard <<< "$push" 2>&1)"; [ $? = 2 ] && ok "$s: blocks in the experiment session" || bad "$s: blocks in the experiment session" "$o"; runs $s guard <<< "${push/s1/s2}" >/dev/null 2>&1 && ok "$s: other session free" || bad "$s: other session free"
  printf 'hash=abcdef12\n' > "$A/exp/x/vars"; : > "$A/exp/x/guard.list"; echo "$T/h/.kstack/autoresearch/exp/x" > "$A/pending/abcdef-s1"; has "$s: approval" "$(runs $s approve <<< '{"session_id":"s1","prompt":"승인 abcdef"}' 2>&1)" "승인했습니다"; done
finish_tests
