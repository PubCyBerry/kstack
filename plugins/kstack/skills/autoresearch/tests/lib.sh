# shellcheck shell=bash
# Shared helpers. IMPL=bash (default) or IMPL=ps1 selects the implementation under test.
set -uo pipefail
SK="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && { pwd -W 2>/dev/null || pwd; })"; IMPL="${IMPL:-bash}"
T="$(mktemp -d)"; T="$(cd "$T" && { pwd -W 2>/dev/null || pwd; })"; trap 'cd /; [ -n "${KEEP:-}" ] && cp -r "$AR_HOME/reports/." "$KEEP/"; rm -rf "$T"' EXIT
export AR_HOME="$T/home" CLAUDE_CODE_SESSION_ID=sess-1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_GLOBAL="$T/gitconfig"; printf '[core]\n\tautocrlf = false\n[init]\n\tdefaultBranch = main\n' > "$T/gitconfig"
FAILS=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; [ -n "${2:-}" ] && echo "     $2" | head -c 600; FAILS=$((FAILS + 1)); }
esc() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/\\n}"; printf %s "$s"; }
script() { if [ "$IMPL" = ps1 ]; then AR_NO_BASH=1 "${PS_EXE:-powershell.exe}" -NoProfile -ExecutionPolicy Bypass -File "$SK/scripts/$1.ps1" "${@:2}"; else bash "$SK/scripts/$1.sh" "${@:2}"; fi; }
hook() { printf '{"session_id":"%s","cwd":"%s","hook_event_name":"PreToolUse",%s"tool_name":"%s","tool_input":{"%s":"%s"}}' "${SID:-sess-1}" "$(esc "${CWD:-$T/repo}")" "${AGENT:+"\"agent_id\":\"$AGENT\","}" "$1" "$2" "$(esc "$3")" | script guard; }
prompt() { printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","prompt":"%s"}' "${SID:-sess-1}" "$(esc "$1")" | script approve; }
ar() { hook Bash command "bash ar.sh $1" >/dev/null 2>&1; script ar "$@" 2>&1; }
has() { [[ $2 == *"$3"* ]] && ok "$1" || bad "$1" "$2"; }
hasnt() { [[ $2 != *"$3"* ]] && ok "$1" || bad "$1" "$2"; }
denied() { hook "$2" "$3" "$4" >/dev/null 2>&1; [ $? = 2 ] && ok "deny: $1" || bad "deny: $1"; }
allowed() { local o; o="$(hook "$2" "$3" "$4" 2>&1)" && ok "allow: $1" || bad "allow: $1" "$o"; }
approve() { local c; c="$(grep -o '승인 [0-9a-f]\{6\}' <<< "$1" | head -1)"; prompt "$c"; }
finish_tests() { [ $FAILS = 0 ] && echo "PASS $(basename "$0")" || { echo "FAILED $(basename "$0"): $FAILS"; exit 1; }; }
# A toy project: src/f.txt holds "<true cost> <gain on dev inputs only> <accuracy>"; measure.sh adds seeded noise.
repo() {
  mkdir -p "$T/repo/src" && cd "$T/repo" && git init -q && echo "${1:-100 0 80}" > src/f.txt && echo keep > README.md && git add -A && git commit -qm init
}
wt() { cd "$T/repo/.claude/worktrees/ar-$1"; }
toy_eval() { # writes the evaluation files; $1 = metric sections
  cat > .autoresearch/measure.sh <<'M'
read -r c o q < src/f.txt; [ "$AR_SPLIT" = dev ] || o=0
awk -v c="$c" -v o="$o" -v q="$q" -v s="$AR_SEED" -v r="$RANDOM" 'BEGIN{srand(s*7+r);printf "metric time %.4f\nmetric acc %.4f\nmetric mem %.4f\n",(c-o)*(1+(rand()-.5)*NOISE),q+(rand()-.5)*NOISE*20,50+c/10}' NOISE="${NOISE:-0.02}"
M
  sed -i 's/NOISE="${NOISE:-0.02}"$//; s/-v c=/-v NOISE=0.02 -v c=/' .autoresearch/measure.sh
  rm -f .autoresearch/*.ps1; echo 'read -r c o q < src/f.txt; echo "$((c * 106 / 100)) $o $q" > src/f.txt' > .autoresearch/worse.sh; echo 'echo "" > src/f.txt' > .autoresearch/cheat.sh
  { printf '[goal]\nsummary = 비용 단축\nassume = 없음\nwont = push\nacceptExample = 5%% 단축\nrejectExample = 정확도 하락\n%s\n[measure]\ncommand = bash .autoresearch/measure.sh\nmaxBusy = 101\n[check]\ncommand = "grep -Eq \\"^[0-9.]+ [0-9.]+ [0-9.]+$\\" src/f.txt"\n[scope]\neditable = src/*\n[budget]\ntrials = %s\nhours = 1\nworkers = %s\n' "$1" "${2:-40}" "${3:-1}"; } > .autoresearch/contract.conf
}
