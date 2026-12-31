#!/usr/bin/env bash
# UserPromptSubmit hook. Records the approval only when the whole prompt is "승인 <code>".
# "autoresearch 해제" removes the restrictions from this session. approve.ps1 holds the same rules.
AR_HOME="${AR_HOME:-$HOME/.kstack/autoresearch}"; here="${BASH_SOURCE[0]%/*}"
{ IFS= read -r sid; IFS= read -r _; IFS= read -r _; IFS= read -r prompt; } < <(LC_ALL=C awk -f "$here/fields.awk")
[[ $sid =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
prompt="${prompt#"${prompt%%[! ]*}"}"; prompt="${prompt%"${prompt##*[! ]}"}"
say() { printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"%s"}}\n' "$1"; exit 0; }
if [ "$prompt" = "autoresearch 해제" ]; then
  [ -f "$AR_HOME/active/$sid" ] || exit 0; rm -f "$AR_HOME/active/$sid"
  say "autoresearch: 이 세션의 실험 제한을 해제했습니다. 실험을 재개하려면 ar.sh attach를 실행한 뒤 다시 승인받아야 합니다."
fi
[[ $prompt =~ ^(승인|approve)\ ([0-9a-f]{6})$ ]] || exit 0
code="${BASH_REMATCH[2]}"; pend="$AR_HOME/pending/$code-$sid"
[ -f "$pend" ] || say "autoresearch: 승인 코드 $code에 해당하는 계약서가 이 세션에 없습니다. 계약서가 바뀌었다면 새 코드로 승인받아야 합니다."
IFS= read -r state < "$pend"; hash=; phase=
while IFS='=' read -r k v; do case "$k" in hash) hash="$v";; phase) phase="$v";; esac; done < "$state/vars"
[ "${hash:0:6}" = "$code" ] || say "autoresearch: 계약서가 바뀌어 승인 코드 $code를 쓸 수 없습니다."
printf 'hash=%s\nsession=%s\ntime=%(%Y-%m-%dT%H:%M:%S%z)T\n' "$hash" "$sid" -1 > "$state/approval"
[ "$phase" = draft ] && next="ar.sh qualify를 실행하십시오." || { phase=run; next="ar.sh status로 진행 상황을 확인하고 이어서 진행하십시오."; }
{ printf 'state=%s\nphase=%s\n' "$state" "$phase"; cat "$state/guard.list"; } > "$AR_HOME/active/$sid"; rm -f "$pend"
say "autoresearch: 사용자가 계약서를 승인했습니다. $next"
