#!/usr/bin/env bash
# PreToolUse hook. Applies only to a session registered in ~/.kstack/autoresearch/active/<session id>;
# every other session exits at once. Exit code 2 blocks the tool call. guard.ps1 holds the same rules.
AR_HOME="${AR_HOME:-$HOME/.kstack/autoresearch}"
deny() { printf 'autoresearch: %s\n' "$1" >&2; exit 2; }
norm() {
  V="${1//\\//}"; [[ $V == "~" || $V == "~/"* ]] && V="${HOME//\\//}${V:1}"; V="${V,,}"
  while [[ $V == *//* ]]; do V="${V//\/\///}"; done; while [[ $V == */./* ]]; do V="${V/\/.\///}"; done; [[ $V =~ ^/([a-z])(/.*)?$ ]] && V="${BASH_REMATCH[1]}:${BASH_REMATCH[2]}"
}
searches_hidden() { # true if a search of $1 (relative to the hook's cwd, cut at the first glob) reaches a hidden path
  local p s o=() IFS=/ root= h; norm "$1"; p="${V%%/\**}"; [[ $V == /* || $V =~ ^[a-z]: ]] || { [ -n "$cwd" ] || return 0; norm "$cwd"; p="$V/$p"; }
  [[ $p =~ ^[a-z]: ]] || root=/; set -f; for s in $p; do case "$s" in ''|.) ;; ..) [ ${#o[@]} -eq 0 ] || unset 'o[-1]';; *) o+=("$s");; esac; done; set +f; p="$root${o[*]}"
  for h in "${hide[@]}"; do [[ $p == "$h" || $p == "$h"/* || $h == "${p%/}"/* ]] && return 0; done; return 1
}
here="${BASH_SOURCE[0]%/*}"
{ IFS= read -r sid; IFS= read -r tool; IFS= read -r path; IFS= read -r cmd; IFS= read -r cwd; } < <(LC_ALL=C awk -f "$here/fields.awk")
[[ $sid =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
reg="$AR_HOME/active/$sid"; [ -f "$reg" ] || exit 0
[ -n "${WSL_DISTRO_NAME:-}${WSL_INTEROP:-}" ] && deny "WSL bash는 지원하지 않습니다. Git Bash에서 실행하십시오."
[ -n "$tool" ] || deny "hook 입력을 해석하지 못했습니다."
state=; phase=; repo=; trees=(); scope=(); hide=()
while IFS='=' read -r k v; do case "$k" in state) state="$v";; phase) phase="$v";; repo) norm "$v"; repo="$V";; tree) norm "$v"; trees+=("$V");; scope) scope+=("${v,,}");; hide) norm "$v"; hide+=("$V");; esac; done < "$reg"
norm "$AR_HOME"; hide+=("$V")
case "$tool" in
  Read|Edit|Write|NotebookEdit)
    norm "$path"; p="$V"; [[ $p == */../* || $p == */.. ]] && deny "경로에 '..'를 쓸 수 없습니다."
    for h in "${hide[@]}"; do [[ $p == "$h" || $p == "$h"/* ]] && deny "실행기의 기록과 감사용 입력, 봉인 입력은 열람하거나 수정할 수 없습니다."; done
    [ "$tool" = Read ] && exit 0
    [[ -n $repo && $p != "$repo"/* ]] && [[ $p == */temp/claude/* || $p == /tmp/* ]] && exit 0
    for t in "${trees[@]}"; do
      [[ $p == "$t"/* ]] || continue; rel="${p#"$t"/}"
      [[ $rel == .ar-report/* ]] && exit 0
      if [ "$phase" = draft ]; then [[ $rel == .autoresearch/* ]] && exit 0; deny "승인 전에는 .autoresearch/ 안의 계약서와 평가 코드만 작성할 수 있습니다."; fi
      [[ $rel == .autoresearch/* ]] && deny "승인된 계약서와 평가 코드는 수정할 수 없습니다."
      for s in "${scope[@]}"; do [[ $rel == $s ]] && exit 0; done
      deny "계약서의 수정 범위를 벗어난 파일입니다: $rel"
    done
    deny "실험용 worktree 밖의 파일은 수정할 수 없습니다: ${trees[*]}";;
  Grep) searches_hidden "${path:-.}" && deny "실행기의 기록이나 감사용 입력, 봉인 입력이 포함된 폴더는 검색할 수 없습니다. 검색할 폴더를 좁히십시오.";;
  Bash|PowerShell)
    low="${cmd//\\//}"; low="${low,,}"
    [[ $low =~ (^|[^a-z0-9_./-])claude(\.exe|\.cmd)?[\"\']?[[:space:]]+[^[:space:]] ]] && deny "claude를 다시 호출할 수 없습니다."
    for h in "${hide[@]}"; do alt="$h"; [[ $h =~ ^([a-z]):/(.*)$ ]] && alt="/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"; [[ $low == *"$h"* || $low == *"$alt"* ]] && deny "실행기의 기록과 감사용 입력, 봉인 입력의 경로가 포함된 명령입니다."; done
    [[ $low == *.kstack* || $low == *ar_home* || $low == *core.hookspath* || $low == *--no-verify* || $low == *claude_code_session_id* ]] && deny "실행기의 설정을 우회하는 명령입니다."
    if [[ $low =~ (^|[^a-z0-9_./-])(rg|[ef]?grep|findstr|select-string|sls)(\.exe)?[[:space:]] ]]; then
      words="${low//\$\{home\}/\~}"; words="${words//\$home/\~}"; words="${words//\$env:userprofile/\~}"; read -ra words <<< "${words//[\"\'\;|&()=,]/ }"
      for w in "${words[@]}"; do [[ $w == [/.~]* || $w == [a-z]:* ]] && [ "$w" != / ] && searches_hidden "$w" && deny "실행기의 기록이나 감사용 입력, 봉인 입력이 포함된 폴더는 검색할 수 없습니다: $w"; done
    fi
    rest="$low"
    while [[ $rest =~ (^|[^a-z0-9_./-])git(\.exe)?[\"\']?(([[:space:]]+-[^[:space:]]+)*)[[:space:]]+(.*)$ ]]; do
      opts="${BASH_REMATCH[3]}"; rest="${BASH_REMATCH[5]}"; sub="${rest%%[[:space:]\;\|\&\)\"\']*}"; tail="${rest#"$sub"}"
      if [[ $opts == *-c || $opts == *--git-dir || $opts == *--work-tree ]]; then sub="${tail#"${tail%%[! ]*}"}"; sub="${sub%%[[:space:]\;\|\&\)\"\']*}"; tail="${tail#*"$sub"}"; fi
      case "$sub" in
        ''|status|diff|show|log|grep|blame|ls-files|ls-tree|cat-file|hash-object|rev-parse|rev-list|merge-base|describe|shortlog|show-ref|for-each-ref|version|help|restore|apply|check-ignore|--version) ;;
        checkout) [[ $tail =~ ^[[:space:]]+(--|[^-[:space:]][^[:space:]]*[[:space:]]+--)[[:space:]] ]] || deny "git checkout은 '-- <파일>' 형식만 쓸 수 있습니다.";;
        cherry-pick) [[ $tail =~ ^[[:space:]]+(-n|--no-commit)[[:space:]] ]] || deny "git cherry-pick은 -n과 함께만 쓸 수 있습니다.";;
        notes) [[ $tail =~ [[:space:]](show|list)([[:space:]]|$) ]] || deny "git notes는 조회만 할 수 있습니다.";;
        *) deny "실험 중에는 'git $sub'을 직접 실행할 수 없습니다. commit과 병합은 실행기가 수행합니다.";;
      esac
    done
    [[ $low =~ ar\.(sh|ps1) ]] && { [ -d "$state/pulse" ] || mkdir -p "$state/pulse"; printf '%s\n' "$sid" > "$state/pulse/$$-$RANDOM$RANDOM"; };;
esac
exit 0
