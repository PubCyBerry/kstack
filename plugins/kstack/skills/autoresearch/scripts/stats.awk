# Statistics and decisions. Input rows of a raw file: <pair> <metric> <base> <candidate>.
# Usage: awk -v mode=<mode> -v defs="key:better:rel|abs:min:role:limit;..." -f stats.awk <file> [front files]
#   summary  prints: metric base value gain se n sd   (gain > 0 is an improvement; percent when rel)
#   single   prints: accept|reject|limit <reason>; the gain must exceed the standard error and reach minEffect
#   keep     same without minEffect, for audits and for checking changes that were already accepted
#   pareto   same, and "drop <id>" for each frontier configuration the candidate dominates
#   -v sd0="key:sd;..." is the spread seen in qualification; it keeps a lucky small sample from looking exact
#   futile   prints "stop" when the pairs so far already rule out a gain of minEffect; it needs sd0, because a few pairs understate the spread
#   noise    prints: <pairs needed> <largest |gain|/se>
function abs(x) { return x < 0 ? -x : x }
function zfor(k) { return k <= 1 ? 1 : k == 2 ? 1.38 : k == 3 ? 1.58 : k == 4 ? 1.71 : 1.85 }
BEGIN {
  nd = split(defs, D, ";")
  for (i = 1; i <= nd; i++) { split(D[i], f, ":"); k = f[1]; key[i] = k; better[k] = f[2]; kind[k] = f[3]; min[k] = f[4]; role[k] = f[5]; lim[k] = f[6]; if (f[5] == "goal") goals++ }
  z = zfor(goals)
  ns = split(sd0, S0, ";"); for (i = 1; i <= ns; i++) { split(S0[i], f, ":"); floor0[f[1]] = f[2] + 0 }
}
function duel(c, h,  q, k, diff, t) { # sets ahead and behind: the goals where c is clearly better or worse than h
  ahead = behind = 0
  for (q = 1; q <= nd; q++) if (role[key[q]] == "goal") { k = key[q]; diff = fg[c, k] - fg[h, k]; t = z * sqrt(fs[c, k] ^ 2 + fs[h, k] ^ 2); if (diff > t && diff > 0) ahead++; if (-diff > t && diff < 0) behind++ }
}
# mode=front: the arguments are files of audit statistics, oldest first; prints the ids that stay on the frontier.
# A tie is not transitive, so clear losers leave first, and then a tie counts only against a configuration that stays. At least one always stays.
mode == "front" { if (FILENAME != last) { last = FILENAME; id = FILENAME; sub(/.*\//, "", id); ids[++nf] = id } fg[id, $1] = $4; fs[id, $1] = $5; next }
mode == "pareto" && FILENAME != ARGV[1] { if (FILENAME != last) { last = FILENAME; id = FILENAME; sub(/.*\//, "", id); ids[++nf] = id } fg[id, $1] = $4; fs[id, $1] = $5; next }
$2 in better {
  b = $3 + 0; c = $4 + 0; d = better[$2] == "lower" ? b - c : c - b
  if (kind[$2] == "rel") { if (b == 0) { bad = $2; next } d = d / abs(b) * 100 }
  n[$2]++; sb[$2] += b; sc[$2] += c; sd1[$2] += d; sq[$2] += d * d
}
END {
  if (mode == "front") {
    for (i = 1; i <= nf; i++) for (j = 1; j <= nf && !(i in out); j++) if (j != i && !(j in out)) { duel(ids[i], ids[j]); if (!ahead && behind) out[i] = 1 }
    for (i = 1; i <= nf; i++) { for (j = 1; j < i && !(i in out); j++) if (!(j in out)) { duel(ids[i], ids[j]); if (!ahead && !behind) out[i] = 1 } if (!(i in out)) print ids[i] }
    exit
  }
  if (bad != "") { print "error " bad " 기준값이 0이면 비율로 판정할 수 없습니다"; exit }
  for (i = 1; i <= nd; i++) {
    k = key[i]; m = n[k]; if (!m) { print "error " k " 측정값이 없습니다"; exit }
    g[k] = sd1[k] / m; v = m > 1 ? (sq[k] - m * g[k] * g[k]) / (m - 1) : 0; if (v < 1e-18) v = 0
    s[k] = sqrt(v); e[k] = (s[k] > floor0[k] ? s[k] : floor0[k]) / sqrt(m); B[k] = sb[k] / m; C[k] = sc[k] / m
    if (mode == "summary") printf "%s %.6g %.6g %.6g %.6g %d %.6g\n", k, B[k], C[k], g[k], e[k], m, s[k]
    if (mode == "futile") { if (role[k] == "goal" && floor0[k] > 0 && g[k] + 2 * e[k] < min[k] + 0) print "stop"; continue }
    if (mode == "noise") { if (role[k] == "goal") { q = (s[k] / min[k]) ^ 2; q = q > int(q) ? int(q) + 1 : q; if (q > need) need = q } r = e[k] > 0 ? abs(g[k]) / e[k] : (g[k] == 0 ? 0 : 99); if (r > worst) worst = r }
    if (lim[k] != "" && why == "") {
      split(lim[k], L, " "); val = L[2]; r = L[3]
      if (val ~ /%$/) { x = B[k] ? C[k] / B[k] * 100 : 0; tol = kind[k] == "rel" ? e[k] : 0 } else { x = C[k]; tol = 0 } val += 0
      if ((L[1] == "max" && x > val + tol) || (L[1] == "min" && x < val - tol)) why = k " 허용 범위 초과: " sprintf("%.4g", x) (L[2] ~ /%/ ? "%" : "") " (" lim[k] ")"
    }
  }
  if (mode == "futile") exit
  if (mode == "noise") { printf "%d %.3g\n", need, worst; exit }
  if (mode == "summary") exit
  if (why != "") { print "limit " why; exit }
  if (mode == "single" || mode == "keep") { for (i = 1; i <= nd; i++) if (role[key[i]] == "goal") { k = key[i]; small = mode == "single" && g[k] < min[k] + 0; print (g[k] > e[k] && !small ? "accept" : "reject") " " sprintf("%.3g", g[k]) " ± " sprintf("%.3g", e[k]) (g[k] > e[k] && small ? ", 최소 개선폭 " min[k] " 미달" : "") } exit }
  for (j = 1; j <= nf; j++) {
    id = ids[j]; ahead = behind = 0
    for (i = 1; i <= nd; i++) if (role[key[i]] == "goal") { k = key[i]; diff = g[k] - fg[id, k]; t = z * sqrt(e[k] ^ 2 + fs[id, k] ^ 2); if (diff > t && diff > 0 && diff >= min[k] + 0) ahead++; if (-diff > t && diff < 0) behind++ }
    if (!ahead) { print "reject " (id == 0 ? "기준" : "#" id) " 구성보다 우수한 지표가 없음"; exit }
    if (!behind) drop[++dn] = id
  }
  print "accept 파레토 최적"; for (j = 1; j <= dn; j++) print "drop " drop[j]
}
