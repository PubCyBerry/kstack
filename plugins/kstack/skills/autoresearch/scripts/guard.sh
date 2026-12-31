#!/usr/bin/env bash
# PreToolUse hook. Applies only to a session registered in ~/.kstack/autoresearch/active/<session id>;
# every other session exits at once. Exit code 2 blocks the tool call. guard.ps1 holds the same rules.
AR_HOME="${AR_HOME:-$HOME/.kstack/autoresearch}"
deny() { printf 'autoresearch: %s\n' "$1" >&2; exit 2; }
norm() {
  V="${1//\\//}"; [[ $V == "~" || $V == "~/"* ]] && V="${HOME//\\//}${V:1}"; V="${V,,}"
  while [[ $V == *//* ]]; do V="${V//\/\///}"; done; while [[ $V == */./* ]]; do V="${V/\/.\///}"; done; [[ $V =~ ^/([a-z])(/.*)?$ ]] && V="${BASH_REMATCH[1]}:${BASH_REMATCH[2]}"
}
resolve() { # P = $1 as an absolute path without . or .., relative to the hook's cwd and cut at the first glob
  local p s o=() IFS=/ root=; norm "$1"; p="$V"; [[ $V == /* || $V =~ ^[a-z]: ]] || { norm "$cwd"; p="$V/$p"; }
  [[ $p =~ ^[a-z]: ]] || root=/; set -f; for s in $p; do case "$s" in ''|.) ;; *[*?\[\{]*) break;; ..) [ ${#o[@]} -eq 0 ] || unset 'o[-1]';; *) o+=("$s");; esac; done; set +f; P="$root${o[*]}"
}
searches_hidden() { # true if $1 is a hidden path, or a folder above or below one
  local h; [[ $1 =~ ^([/\\~]|[A-Za-z]:) ]] || [ -n "$cwd" ] || return 0; resolve "$1"
  for h in "${hide[@]}"; do [[ $P == "$h" || $P == "$h"/* || $h == "${P%/}"/* ]] && return 0; done; return 1
}
main_deny() { [[ $at != *\$* ]] || deny "이동한 폴더를 확인할 수 없어 거부했습니다. cd에 실험용 worktree의 절대 경로를 사용하십시오."; deny "기본 작업 폴더의 파일은 수정할 수 없습니다: $1"; }
in_main() { # true if $1, relative to the folder $at that the command runs in, is in the main checkout and not in an experiment worktree
  local t cwd="$at"; [[ -n $repo && $1 != [\$\&]* && $1 != nul ]] || return 1; [[ -n $cwd || $1 =~ ^(/|~|[a-z]:) ]] || return 1; resolve "$1"; [[ $P == "$repo" || $P == "$repo"/* ]] || return 1
  for t in "${trees[@]}"; do [[ $P == "$t" || $P == "$t"/* ]] && return 1; done; return 0
}
here="${BASH_SOURCE[0]%/*}"
{ IFS= read -r sid; IFS= read -r tool; IFS= read -r path; IFS= read -r cmd; IFS= read -r cwd; IFS= read -r agent; } < <(LC_ALL=C awk -f "$here/fields.awk")
[[ $sid =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
reg="$AR_HOME/active/$sid"; [ -f "$reg" ] || exit 0
[ -n "${WSL_DISTRO_NAME:-}${WSL_INTEROP:-}" ] && deny "WSL bash는 지원하지 않습니다. Git Bash에서 실행하십시오."
[ -n "$tool" ] || deny "hook 입력을 해석하지 못했습니다."
state=; phase=; swarm=; repo=; trees=(); scope=(); hide=()
while IFS='=' read -r k v; do case "$k" in state) state="$v";; phase) phase="$v";; swarm) swarm=1;; repo) norm "$v"; repo="$V";; tree) norm "$v"; trees+=("$V");; scope) scope+=("${v,,}");; hide) norm "$v"; hide+=("$V");; esac; done < "$reg"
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
      if [ "$phase" = draft ]; then [[ $rel == .autoresearch/* ]] && exit 0; deny "자격 시험을 통과하기 전에는 .autoresearch/ 안의 계약서와 평가 코드만 작성할 수 있습니다."; fi
      [[ $rel == .autoresearch/* ]] && deny "승인된 계약서와 평가 코드는 수정할 수 없습니다."
      for s in "${scope[@]}"; do [[ $rel == $s ]] && exit 0; done
      deny "계약서의 수정 범위를 벗어난 파일입니다: $rel"
    done
    deny "실험용 worktree 밖의 파일은 수정할 수 없습니다: ${trees[*]}";;
  Grep) searches_hidden "${path:-.}" && deny "실행기의 기록이나 감사용 입력, 봉인 입력이 포함된 폴더는 검색할 수 없습니다. 검색할 폴더를 좁히십시오.";;
  CronCreate|ScheduleWakeup|Bash|PowerShell|Monitor)
    [ "$tool" = PowerShell ] && low="${cmd//\`\"/ }" || low="${cmd//\\\"/ }"; low="${low//\\//}"; low="${low,,}"
    [[ $low =~ (승인|approve)[[:space:]]+[0-9a-f]{6}([^0-9a-f]|$) || $low =~ autoresearch[[:space:]]+해제 || $low =~ approve\.(sh|ps1) ]] && deny "승인은 사용자가 직접 입력한 문구로만 기록됩니다."
    [[ $tool == CronCreate || $tool == ScheduleWakeup ]] && exit 0
    for h in "${hide[@]}"; do alt="$h"; [[ $h =~ ^([a-z]):/(.*)$ ]] && alt="/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"; [[ $low == *"$h"* || $low == *"$alt"* ]] && deny "실행기의 기록과 감사용 입력, 봉인 입력의 경로가 포함된 명령입니다."; done
    [[ $low == *.kstack* || $low == *ar_home* || $low == *core.hookspath* || $low == *--no-verify* || $low == *claude_code_session_id* ]] && deny "실행기의 설정을 우회하는 명령입니다."
    shell='(^|[^a-z0-9_.-])((ba|z|da|k)?sh|powershell|pwsh|xargs|eval|source|iex|invoke-expression)(\.exe)?([^a-z0-9_]|$)'
    # A here-document is data unless a shell reads it or it holds a substitution that runs. fields.awk turned its newlines into " ; ".
    out=; rest="$low"
    while [[ $rest =~ \<\<-?[[:space:]]*([\"\']?)([a-z0-9_]+)[\"\']?(.*)$ ]]; do
      q="${BASH_REMATCH[1]}"; tag="${BASH_REMATCH[2]}"; tail="${BASH_REMATCH[3]}"; out+="${rest%"${BASH_REMATCH[0]}"}<<"; rest="$tail"; [[ $tail == *' ; '* ]] || continue
      first="${tail%%' ; '*}"; x=" ; ${tail#*' ; '} ;"; body="${x%%" ; $tag ;"*}"; [ "$body" != "$x" ] || continue; rest=" ;${x#*" ; $tag ;"}"
      [[ "${out##*;} $first" =~ $shell || ( -z $q && ( $body == *'$('* || $body == *'`'* ) ) ]] && out+="$first$body" || out+=" text $first"
    done; low="$out${rest% ;}"
    # Text given to ar.sh options, search patterns, and echo is not a command. A substitution inside double quotes still runs, so it stays.
    piped=; [[ $low =~ \|[[:space:]]*([^\|\;\&[:space:]]*/)?((ba|z|da|k)?sh|powershell|pwsh|xargs|iex|invoke-expression)([^a-z0-9_]|$) ]] && piped=1
    out=; rest="$low"
    while [[ $rest =~ (--(approach|title|why|source|reason|hypothesis)[[:space:]=]+|ar\.(sh|ps1)[\"\']?[[:space:]]+(-c[[:space:]]+(\"[^\"]*\"|\'[^\']*\'|[^[:space:]]+)[[:space:]]+)?(note|assign[[:space:]]+[0-9]+)[[:space:]]+|(rg|[ef]?grep|echo|printf)([[:space:]]+-[^[:space:]]+)*[[:space:]]+)(\"[^\"]*\"|\'[^\']*\')(.*)$ ]]; do
      m="${BASH_REMATCH[1]}"; q="${BASH_REMATCH[9]}"; tail="${BASH_REMATCH[10]}"; out+="${rest%"${BASH_REMATCH[0]}"}$m"; rest="$tail"
      if [[ $m == *--files* || $m == *--regexp=* || ( -n $piped && ( $m == echo* || $m == printf* ) ) ]]; then out+="$q"; elif [[ $q == \"* && ( $q == *'$('* || $q == *'`'* ) ]]; then out+=" ${q:1:${#q}-2} "; else out+=" text "; fi
    done; scan="$out$rest"
    # Simple assignments, such as w=/path; cd "$w", are filled in.
    rest="$scan"
    while [[ $rest =~ (^|[\;\|\&])[[:space:]]*(export[[:space:]]+)?\$?([a-z_][a-z0-9_]*)[[:space:]]?=[[:space:]]?(\"[^\"]*\"|\'[^\']*\'|[^[:space:]\;\|\&\"\']+)(.*)$ ]]; do k="${BASH_REMATCH[3]}"; v="${BASH_REMATCH[4]//[\"\']/}"; rest="${BASH_REMATCH[5]}"; [[ $v != *[\$\`]* ]] || continue
      while [[ $scan =~ ^(.*)\$(\{$k\}|$k)(([^a-z0-9_].*)?)$ ]]; do pre="${BASH_REMATCH[1]}"; tail="${BASH_REMATCH[3]}"; scan="$pre$v$tail"; done; done
    c="$scan"; while [[ $c =~ (--[a-z-]+[[:space:]=]+|(rg|[ef]?grep)([[:space:]]+-[^[:space:]]+)*[[:space:]]+)[\"\']?claude ]]; do c="${c%%"${BASH_REMATCH[0]}"*} ${c#*"${BASH_REMATCH[0]}"}"; done
    [[ $c =~ (^|[^a-z0-9_./-])claude(\.exe|\.cmd)?[\"\']?[[:space:]]+[^[:space:]\;\|\&\)] || $c =~ (^|[\;\|\&\(])[[:space:]]*claude(\.exe|\.cmd)?[[:space:]]*($|[\;\|\&\)]) ]] && deny "claude를 다시 호출할 수 없습니다."
    # gh changes the remote repository, so only its read commands are allowed.
    rest="$scan"
    while [[ $rest =~ (^|[^a-z0-9_./-]|/bin/)gh(\.exe)?[\"\']?[[:space:]]+([^\;\|]*)(.*)$ ]]; do
      v="${BASH_REMATCH[3]}"; rest="${BASH_REMATCH[4]}"
      if [[ $v =~ ^api[[:space:]] ]]; then [[ $v =~ [[:space:]](-x|--method)[[:space:]=]*(post|put|patch|delete) || ( $v =~ [[:space:]](-f|--field|--raw-field|--input) && ! $v =~ [[:space:]](-x|--method)[[:space:]=]*get ) ]] || continue
      else [[ $v =~ ^(search|status|help|version|--version|auth[[:space:]]+status|[a-z-]+[[:space:]]+(list|view|diff|checks|status|watch|download|clone))([[:space:]\&]|$) ]] && continue; fi
      deny "실험 중에는 gh로 원격 저장소를 변경할 수 없습니다."
    done
    # Paths: a folder that contains a hidden path, and changes to the main checkout.
    # Inside quotes > ; | & are text, except in bash -c "...", and in a POSIX shell * ? [ { ~ are not expanded.
    out=; rest="$scan"
    while [[ $rest =~ (\"[^\"]*\"|\'[^\']*\')(.*)$ ]]; do q="${BASH_REMATCH[1]}"; tail="${BASH_REMATCH[2]}"; pre="${rest%"${BASH_REMATCH[0]}"}"; rest="$tail"
      if [[ $pre =~ (sh|powershell)(\.exe)?([[:space:]]+-[^[:space:]]+)*[[:space:]]+-c(ommand)?[[:space:]]+$ ]]; then out+="$pre ; ${q:1:${#q}-2} ; "; elif [[ $q == *[\>\;\|\&]* ]]; then out+="$pre text "; elif [ "$tool" = PowerShell ]; then out+="$pre$q"; else out+="$pre${q//[*?\[\{~]/_}"; fi; done
    words="$out$rest"; at="$cwd"; words="${words//\$\{home\}/\~}"; words="${words//\$home/\~}"; words="${words//\$env:userprofile/\~}"; IFS=$'\n' read -rd '' -a parts <<< "${words//[;|&]/$'\n'}"
    for part in "${parts[@]}"; do
      [[ $part =~ (^|[^a-z0-9_./-])(rg|[ef]?grep|findstr|select-string|sls|cd|pushd|set-location|find)(\.exe)?[[:space:]] ]] && walks=1 || walks=
      [[ $part =~ (^|[^a-z0-9_./-])(rm|mv|cp|touch|tee|truncate|rsync|ln|dd|patch|(sed|perl)([[:space:]]+-[^[:space:]]+)*[[:space:]]+(-[a-z]*i|--in-place)|(set|add|clear)-content|out-file|(remove|move|copy|new)-item)[^a-z] ]] && { writes="${BASH_REMATCH[2]}"; args="${part#*"$writes"}"; } || writes=
      to="$part"; while [[ $to =~ \>+[[:space:]]*[\"\']?([^\>[:space:]\"\'\)]+)(.*)$ ]]; do to="${BASH_REMATCH[2]}"; w="${BASH_REMATCH[1]}"; in_main "$w" && main_deny "$w"; done
      into=; [[ $part =~ (^|[^a-z0-9_./-])(curl|wget|iwr|invoke-webrequest)(\.exe)?[[:space:]] ]] && into='(-[a-z]*o|--output|--output-document|-outfile)'
      [[ $part =~ (^|[^a-z0-9_./-])tar[[:space:]]+(-?[a-z]*x|--extract|.*[[:space:]](-[a-z]*x|--extract)) ]] && into='(-c|--directory)'; [[ $part =~ (^|[^a-z0-9_./-])unzip[[:space:]] ]] && into='(-d)'
      [[ $part =~ (^|[^a-z0-9_./-])(cp|copy-item|expand-archive|mv|move-item|install|ln)[[:space:]] ]] && into='(-destination|-destinationpath|-t|--target-directory)'
      to="$part"; while [ -n "$into" ] && [[ $to =~ [[:space:]]${into}[[:space:]=]+[\"\']?([^[:space:]\"\']+)(.*)$ ]]; do w="${BASH_REMATCH[2]}"; to="${BASH_REMATCH[3]}"; [[ $w == -* ]] || ! in_main "$w" || main_deny "$w"; done
      read -ra words <<< "${part//[\"\'()=,\`<>]/ }"
      for w in "${words[@]}"; do
        if [[ $w =~ ^([a-z]:/|/[^/]{2,}|~(/|$)) ]] || { [ -n "$walks" ] && [[ $w == [/.~]* || $w == [a-z]: ]]; }; then h="$cwd"; cwd="$at"; searches_hidden "$w" && deny "실행기의 기록이나 감사용 입력, 봉인 입력이 포함된 폴더에는 접근할 수 없습니다: $w"; cwd="$h"; fi
      done
      [[ $part =~ ^[[:space:]\(]*install[[:space:]]+(.*)$ ]] && { writes=install; args="${BASH_REMATCH[1]}"; }
      if [ -n "$writes" ]; then while [[ $args =~ [0-9]*\>+[[:space:]]*[^[:space:]]+ ]]; do args="${args/"${BASH_REMATCH[0]}"/ }"; done; read -ra words <<< "${args//[\"\'()=,\`]/ }"
        last=; for w in "${words[@]}"; do [[ $w == -* ]] || last="$w"; done
        for w in "${words[@]}"; do [[ $w != -* ]] && { [[ ! $writes =~ ^(cp|copy-item|rsync|ln|install)$ ]] || [ "$w" = "$last" ]; } && in_main "$w" && main_deny "$w"; done; fi
      [[ $part =~ ^[[:space:]\(]*(cd|pushd|set-location)[[:space:]]+(.+)$ ]] && { v="${BASH_REMATCH[2]//[\"\')]/}"; v="${v%"${v##*[! ]}"}"; h="$cwd"; cwd="$at"; resolve "$v"; cwd="$h"; at="$P"; }
    done
    # Outside material may be checked out in a temporary folder.
    away='^([a-z]:)?(/.*)?/(tmp|temp|folders)/[^$]+$'; rest="$scan"; reads='^(branch([[:space:]]+(--show-current|--list|--all|-a|-r|-v|-vv))*|worktree[[:space:]]+list([[:space:]]+--porcelain)?|stash[[:space:]]+(list|show)[^;|&]*|remote([[:space:]]+-v)?|config[[:space:]]+(--get|--list|-l)[^;|&]*|tag([[:space:]]+(-l|--list)[^;|&]*)?|reflog([[:space:]]+show[^;|&]*)?)[[:space:]]*($|[;|&)])'
    while [[ $rest =~ (^|[^a-z0-9_./-]|/(bin|cmd)/)git(\.exe)?[\"\']?([[:space:]].*)$ ]]; do
      rest="${BASH_REMATCH[4]}"; before="${scan%"$rest"}"; dir=; gd=
      while [[ $rest =~ ^[[:space:]]+(-[^[:space:]\;\|\&\)]*)(.*)$ ]]; do o="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[2]}"; [[ $o != --git-dir* && $o != --work-tree* ]] || gd=1
        [[ $o == -c || $o == --git-dir || $o == --work-tree ]] && [[ $rest =~ ^[[:space:]]+(\"[^\"]*\"|\'[^\']*\'|[^[:space:]\;\|\&]+)(.*)$ ]] || continue
        v="${BASH_REMATCH[1]//[\"\']/}"; rest="${BASH_REMATCH[2]}"; [[ $o != -c || $v == *=* ]] || { [[ $v =~ ^(/|~|[a-z]:) ]] && dir="$v" || dir="${dir:+$dir/}$v"; }; done
      rest="${rest#"${rest%%[! ]*}"}"; sub="${rest%%[[:space:]\;\|\&\)\"\']*}"; tail="${rest#"$sub"}"
      [[ $sub$tail =~ $reads ]] && continue
      at="$cwd"; [[ $before =~ .*(^|[^a-z0-9_./-])(cd|pushd|set-location)[[:space:]]+(\"[^\"]*\"|\'[^\']*\'|[^[:space:]\;\|\&]+) ]] && { v="${BASH_REMATCH[3]}"; resolve "${v//[\"\']/}"; at="$P"; }
      [ -z "$dir" ] || { h="$cwd"; cwd="$at"; resolve "$dir"; cwd="$h"; at="$P"; }
      case "$sub" in
        ''|status|diff|show|log|grep|blame|ls-files|ls-tree|cat-file|hash-object|rev-parse|rev-list|merge-base|describe|shortlog|show-ref|for-each-ref|ls-remote|version|help|check-ignore) continue;;
        clone|init) # allowed for outside material, in a folder that is not part of this repository
          args="${tail%%[;|&]*}"; while [[ $args =~ [0-9]*\>+[[:space:]]*[^[:space:]]*|(--depth|--branch|--filter|--origin|-b|-c|-o|-j)[[:space:]]+[^[:space:]]+ ]]; do args="${args/"${BASH_REMATCH[0]}"/ }"; done
          read -ra words <<< "${args//[\"\'()]/ }"; m=(); for w in "${words[@]}"; do [[ $w == -* ]] || m+=("$w"); done; [ $sub = init ] && n=1 || n=2; h="$cwd"; cwd="$at"; [ ${#m[@]} -ge $n ] && resolve "${m[n-1]}" || resolve .; cwd="$h"; unset m
          [[ -n $at && $P != "$repo" && $P != "$repo"/* ]] || deny "git $sub은 이 저장소 밖의 폴더를 대상으로만 실행할 수 있습니다."; continue;;
        checkout|switch|fetch|pull|submodule) norm "$at"; [[ -n $gd || ! $V/ =~ $away || $V/ == "$repo"/* ]] || continue;;&
        restore|apply) ;;
        checkout) [[ $tail =~ ^[[:space:]]+(--|[^-[:space:]][^[:space:]]*[[:space:]]+--)[[:space:]] ]] || deny "git checkout은 '-- <파일>' 형식만 쓸 수 있습니다.";;
        cherry-pick) [[ $tail =~ ^[[:space:]]+(-n|--no-commit)[[:space:]] ]] || deny "git cherry-pick은 -n과 함께만 쓸 수 있습니다.";;
        notes) [[ $tail =~ [[:space:]](show|list)([[:space:]]|$) ]] || deny "git notes는 조회만 할 수 있습니다."; continue;;
        *) deny "실험 중에는 'git $sub'을 직접 실행할 수 없습니다. commit과 병합은 실행기가 수행합니다.";;
      esac
      # restore, apply, checkout --, and cherry-pick -n change files, so they must run inside an experiment worktree.
      [ -n "$at" ] || deny "명령을 실행하는 폴더를 확인하지 못했습니다."; norm "$at"; ok=; for t in "${trees[@]}"; do [[ $V == "$t" || $V == "$t"/* ]] && ok=1; done
      [ -n "$ok" ] || deny "git $sub은 실험용 worktree 안에서만 실행할 수 있습니다: ${trees[*]}"
    done
    [[ -n $swarm && -n $agent && $scan =~ ar\.(sh|ps1)[\"\']?[[:space:]]+(-c[[:space:]]+(\"[^\"]*\"|\'[^\']*\'|[^[:space:]]+)[[:space:]]+)?[\"\']?(contract|attach|qualify|worker|assign|merge|finish|report|close)([^a-z]|$) ]] && deny "조정자만 실행할 수 있는 명령입니다: ${BASH_REMATCH[4]}. 작업자는 결과를 보고하고, 이 명령은 메인 에이전트가 실행합니다."
    [[ $low =~ ar\.(sh|ps1) ]] && { [ -d "$state/pulse" ] || mkdir -p "$state/pulse"; printf '%s\n' "$sid" > "$state/pulse/$$-$RANDOM$RANDOM"; };;
esac
exit 0
