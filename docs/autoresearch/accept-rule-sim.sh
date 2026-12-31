#!/usr/bin/env bash
# Compares accept rules at an equal budget of benchmark runs. Needs only bash and awk.
# Unit: the noise SD of one run. rho: typical effect of a change divided by that SD.
# "general" is the change on unseen inputs, "dev" the extra change that shows up only on the dev inputs.
set -euo pipefail
sim() {
  awk -v world="$1" -v rho="$2" -v reps="${REPS:-1500}" -v budget=200 '
    function norm() { return sqrt(-2*log(1-rand())) * cos(6.283185307*rand()) }
    function expo() { return -log(1-rand()) }
    function pairs(d, n) { return d + norm()*sqrt(2/n) }
    function propose(  u, h) {
      u = rand(); general = u < .5 ? 0 : (u < .8 ? -rho*expo() : rho*expo()); dev = 0
      if (world == "strong") { h = rand() < .4 ? rho*expo() : 0; general -= h/2; dev = 1.5*h }
      else if (rand() < .3) dev = norm()*rho/2 }
    function loop(rule, every, np, crit,  ok, passes, adapt, used, total, good, since, x, i, s, q, v) {
      used = 10; total = good = since = claim = passes = 0; adapt = rule == "adapt"            # 10 runs are reserved for the sealed measurement
      while (used + 2 <= budget) {
        propose(); used += 2; x = pairs(general+dev, 1)
        if (x <= sqrt(2)) continue
        if (rule == "recheck") {                              # five fresh pairs before keeping anything
          used += 10; s = q = 0
          for (i = 0; i < 5; i++) { v = pairs(general+dev, 1); s += v; q += v*v }
          x = s/5; if (x <= 2*sqrt((q-s*s/5)/4/5)) continue }
        total += general; since++; claim += x
        if (every && since >= every && used+2*np <= budget) { # audit: np pairs on unseen inputs, crit standard errors
          used += 2*np; since = 0; ok = pairs(total-good, np) > crit*sqrt(2/np)
          if (ok) good = total; else total = good
          if (adapt) { if (!ok) { every = 2; passes = 0 } else if (++passes >= 2) { every = every*2 > 40 ? 40 : every*2; passes = 0 } } } }
      return total }
    BEGIN { srand(20261229)
      n = split(ENVIRON["RULES"] ? ENVIRON["RULES"] : "audit-0-3-0 audit-10-3-0 audit-4-3-0 audit-2-3-0 recheck-0-3-0 audit-10-8-2 adapt-10-3-0 adapt-10-3-1 adapt-10-8-1 adapt-10-8-2", R, " ")
      for (r = 1; r <= n; r++) { split(R[r], p, "-"); t = c = 0
        for (i = 0; i < reps; i++) { t += loop(p[1], p[2], p[3], p[4]); c += claim }
        printf "%-6s rho=%d %-13s true=%6.1f claimed=%6.1f\n", world, rho, R[r], t/reps, c/reps } }'
}
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
for w in mild strong; do for r in 1 3; do sim $w $r > "$out/$w$r" & done; done; wait
cat "$out"/mild1 "$out"/mild3 "$out"/strong1 "$out"/strong3
