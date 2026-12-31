#!/usr/bin/env bash
# Checks a report against the research-report rules of write-document and references/report-rules.md in a headless browser. Needs Chrome, Edge, or Chromium only.
# Usage: check-report.sh <report.html> [--data <data.json>] [--shots <dir>]
#        check-report.sh --review <review.md> <report.html>
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && { pwd -W 2>/dev/null || pwd; })"; die() { echo "check-report: $*" >&2; exit 1; }
if [ "${1:-}" = --review ]; then
  [ -f "$2" ] || die "검수 기록이 없습니다: $2"; grep -q "$(git hash-object "$3")" "$2" || die "검수 기록이 현재 보고서의 것이 아닙니다. 첫 줄에 보고서의 hash $(git hash-object "$3")를 적으십시오."
  common="$here/../../write-document/references/research-report.md"; [ -f "$common" ] || die "write-document skill이 필요합니다: $common"
  n=0; for r in $({ grep -E '^\| [A-Z][0-9]+ ' "$common"; grep -E '^\| [A-Z][0-9]+ .*검수' "$here/../references/report-rules.md"; } | cut -d' ' -f2); do grep -Eq "^[-|* ]*${r}[ :|]+통과" "$2" || { echo "$(grep -E "^[-|* ]*${r}[ :|]" "$2" | head -1 | sed 's/^$/없음/' | grep . || echo "$r 판정 없음")"; n=$((n + 1)); }; done
  [ $n = 0 ] || die "검수에서 해결되지 않은 항목 $n개"; echo "검수 통과"; exit 0
fi
html="${1:-}"; [ -f "$html" ] || die "사용법: check-report.sh <report.html> [--data <json>] [--shots <폴더>]"; shift; data=; shots=
while [ $# -gt 0 ]; do case "$1" in --data) data="$2";; --shots) shots="$2";; *) die "알 수 없는 옵션: $1";; esac; shift 2; done
B="${AR_BROWSER:-}"; [ -n "$B" ] || for b in "/c/Program Files/Google/Chrome/Application/chrome.exe" "/c/Program Files (x86)/Microsoft/Edge/Application/msedge.exe" "/c/Program Files/Microsoft/Edge/Application/msedge.exe" "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" google-chrome chromium chromium-browser microsoft-edge; do command -v "$b" >/dev/null 2>&1 && { B="$b"; break; }; done
[ -n "$B" ] || die "Chrome, Edge, Chromium 중 하나가 필요합니다. 경로를 AR_BROWSER로 지정할 수 있습니다."
tmp="$(mktemp -d)"; tmp="$(cd "$tmp" && { pwd -W 2>/dev/null || pwd; })"; trap 'rm -rf "$tmp" 2>/dev/null' EXIT; abs="$(cd "$(dirname "$html")" && { pwd -W 2>/dev/null || pwd; })/$(basename "$html")"
# Reduced motion shows every element at once; entrance animations would leave blank areas in the captures.
run() { timeout 90 "$B" --headless=new --disable-gpu --no-sandbox --no-first-run --hide-scrollbars --force-prefers-reduced-motion --allow-file-access-from-files --user-data-dir="$tmp/$1" "${@:2}" 2>/dev/null; }
{ printf '<!doctype html><meta charset="utf-8"><body style="margin:0"><pre id="result"></pre><script type="text/plain" id="report">'; sed 's#</script#<\\/script#g' "$abs"; printf '</script><script>window.EXPECT='; [ -n "$data" ] && cat "$data" || printf null; printf '</script><script>'; cat "$here/check.js"; printf '</script>'; } > "$tmp/check.html"
if [ -n "$shots" ]; then # 1440-1.png, 1440-2.png, ... are full screens; 390.png and dark.png put all screens side by side; demo.png shows the start, middle, and end of each demo
  mkdir -p "$shots"; s="$(cd "$shots" && { pwd -W 2>/dev/null || pwd; })"; rm -f "$s"/1440-*.png "$s"/390.png "$s"/dark.png "$s"/demo.png; page="file:///$(cd "$here" && { pwd -W 2>/dev/null || pwd; } | sed 's#^/##')/shots.html#src=file:///${abs#/}"
  high="$(run h --window-size=1500,1000 --virtual-time-budget=8000 --dump-dom "$page")"; screens() { local h; h="$(printf '%s' "$high" | sed -n "s/.*HEIGHT $1 \([0-9]*\);.*/\1/p" | head -n 1)"; h=$(((${h:-2000} + 1999) / 2000)); echo $((h > 12 ? 12 : h)); }
  shot() { run "s$1" --window-size="$2,2000" --force-device-scale-factor="$3" --blink-settings=preferredColorScheme="$4" --virtual-time-budget=8000 --screenshot="$s/$1.png" "$page&$5" >/dev/null; }
  k="$(printf '%s' "$high" | sed -n 's/.*DEMO \([0-9]*\);.*/\1/p' | head -n 1)"; k="${k:-0}"; [ "$k" -le 4 ] || k=4; [ "$k" = 0 ] || run demo --window-size="2724,$((k * 772 - 12))" --force-device-scale-factor=0.6 --virtual-time-budget=12000 --screenshot="$s/demo.png" "$page&w=900&demo=$k" >/dev/null
  d="$(screens 1440)"; m="$(screens 390)"; shot 390 $((m * 402 - 12)) 1 1 "w=390&from=0&n=$m" & shot dark $((d * 1452 - 12)) 0.5 0 "w=1440&from=0&n=$d" & wait
  for ((i = 1; i <= d; i++)); do shot "1440-$i" 1440 1 1 "w=1440&from=$((i - 1))&n=1" & [ $((i % 3)) != 0 ] || wait; done; wait; echo "캡처: $s"
fi
out="$(run c --window-size=1500,1000 --virtual-time-budget=60000 --dump-dom "file:///${tmp#/}/check.html" | sed -e 's/.*<pre id="result">//' -e 's/<\/pre>.*//' -e 's/&lt;/</g; s/&gt;/>/g; s/&quot;/"/g; s/&amp;/\&/g')"
[[ $out == *CHECK-DONE* ]] || die "브라우저에서 검사가 끝나지 않았습니다. ${out:0:300}"
n="${out##*CHECK-DONE }"; n="${n%%[!0-9]*}"; [ "$n" = 0 ] && { echo "자동 검사 통과"; exit 0; }; sed '/CHECK-DONE/d;/^$/d;/^<!DOCTYPE/d' <<< "$out"; die "자동 검사 위반 $n건"
