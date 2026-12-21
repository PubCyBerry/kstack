#!/usr/bin/env bash
# UserPromptSubmit hook: adds the current local date and time to the context on every turn.
# Uses the numeric offset (%z) because %Z prints a garbled Korean time zone name in Git Bash.
date_str="$(date '+%Y-%m-%d %H:%M:%S %z')"
printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"Current date/time: %s"}}\n' "$date_str"
