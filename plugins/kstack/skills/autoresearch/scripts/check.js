// Layout-independent report checks. Runs inside a headless browser page; check-report.sh and .ps1 build that page.
// Each finding is "<rule> <width> <message>". Rules are listed in ../../write-document/references/research-report.md and references/report-rules.md.
const WIDTHS = [1440, 1000, 390], HTML = document.getElementById("report").textContent.replace(/<\\\/script/g, "</script"), wait = ms => new Promise(r => setTimeout(r, ms)), found = new Set();
const fail = (rule, where, msg) => found.add(`${rule} ${where} ${msg}`.replace(/\s+/g, " ").slice(0, 220));
let shown = new WeakMap(), sized = new WeakMap(), sideways = new WeakMap(); // caches, reset for every width
const visible = e => { if (!e || e.nodeType !== 1) return true; if (!shown.has(e)) { const s = e.ownerDocument.defaultView.getComputedStyle(e); shown.set(e, s.display !== "none" && s.visibility !== "hidden" && +s.opacity >= .05 && visible(e.parentElement)); } return shown.get(e); };
const seen = e => { if (!sized.has(e)) { const r = e.getBoundingClientRect(); sized.set(e, r.width > 0 && r.height > 0 && visible(e) && e.checkVisibility()); } return sized.get(e); };
const name = e => { const t = (e.textContent || "").trim().replace(/\s+/g, " ").slice(0, 24); return `<${e.tagName.toLowerCase()}${e.className && e.className.baseVal === undefined ? "." + String(e.className).split(" ")[0] : ""}>${t ? ` "${t}"` : ""}`; };
const textNodes = (d, root = d.body) => { const w = d.createTreeWalker(root, 4), o = []; for (let n; n = w.nextNode();) if (n.textContent.trim() && !n.parentElement.closest("script,style,template,noscript")) o.push(n); return o; };
const rectOf = n => { const r = n.ownerDocument.createRange(); r.selectNodeContents(n); return [...r.getClientRects()].filter(q => q.width > 1); };
const hit = (a, b, m = 1.5) => a.left < b.right - m && b.left < a.right - m && a.top < b.bottom - m && b.top < a.bottom - m;
const paint = document.createElement("canvas").getContext("2d", { willReadFrequently: true });
const rgb = c => { if (!/^rgba?\(/.test(c)) { paint.clearRect(0, 0, 1, 1); paint.fillStyle = c; paint.fillRect(0, 0, 1, 1); const p = paint.getImageData(0, 0, 1, 1).data; return [p[0], p[1], p[2], p[3] / 255]; } const m = c.match(/[\d.]+/g); return m ? [+m[0], +m[1], +m[2], m[3] === undefined ? 1 : +m[3]] : [0, 0, 0, 0]; };
const lum = c => { const f = c.slice(0, 3).map(v => (v /= 255) <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4); return .2126 * f[0] + .7152 * f[1] + .0722 * f[2]; };
const mix = (a, b) => [0, 1, 2].map(i => a[i] * a[3] + b[i] * (1 - a[3])).concat(1);

function source() {
  const t = HTML.replace(/<script type="application\/json"[\s\S]*?<\/script>/g, "");
  if (/mermaid/i.test(t)) fail("G8", "all", "Mermaid를 사용함");
  if (!/<meta[^>]+name=["']?viewport/i.test(t)) fail("L2", "all", "viewport meta 태그가 없음");
  const D = new DOMParser().parseFromString(HTML, "text/html");
  D.querySelectorAll("img[src],video[src],source[src],script[src],iframe[src]").forEach(e => { if (/^(https?:)?\/\//.test(e.getAttribute("src"))) fail("M6", "all", "외부 주소를 불러옴: " + e.getAttribute("src").slice(0, 80)); });
  if (HTML.length > 14e6) fail("M6", "all", `파일 크기 ${(HTML.length / 1e6).toFixed(1)} MB`);
}
function words(d) {
  const nodes = textNodes(d).filter(n => !n.parentElement.closest("code,pre,[data-example]")), all = nodes.map(n => n.textContent.trim());
  const rules = [["W3", /개선\s?(전|후)(?![가-힣])/, "'Before/After'로 표기"], ["W4", /\d+\s?\/\s?\d+\s?(회|건|번|개)/, "뜻이 모호한 표기"], ["W5", /변화량\s*\(|\([−-]\s?[:=]/, "기호를 설명하는 이름"], ["W9", /[·〃—–]/, "사용하지 않는 기호"], ["G2", /(세로|가로)축은/, "축을 설명하는 문장"], ["W6", /(^|\s)[-−]\s?\d[\d.,]*\s?(ms|초|MB|GB|%)?\s?(단축|감소|절감)/, "부호와 방향을 함께 표기"]];
  for (const t of all) for (const [r, re, m] of rules) if (re.test(t)) fail(r, "all", `${m}: "${t.slice(0, 50)}"`);
  d.querySelectorAll("button,a,[role=button]").forEach(e => { if (!e.closest("[data-demo]") && /다시\s?재생|replay/i.test(e.textContent + (e.getAttribute("aria-label") || "") + e.title)) fail("M4", "all", `그래프 다시 재생 기능: ${name(e)}`); });
  const once = new Map(); d.querySelectorAll("p,li,figcaption,h2,h3,dd").forEach(e => { if (!seen(e) || e.closest("nav,[data-example],pre,[data-axis],[data-legend]") || e.querySelector("p,li")) return; const c = e.closest("[data-chart]"), at = c ? `${c.dataset.chart}: ` : ""; for (const s of e.textContent.split(/(?<=[.!?])\s+|\n/)) { const k = s.trim().replace(/\s+/g, " "); if (k.length < 18) continue; if (once.has(at + k)) fail("C5", "all", `같은 문장이 반복됨: "${k.slice(0, 50)}"`); once.set(at + k, 1); } });
  d.querySelectorAll("p").forEach(e => { const t = e.textContent.trim(); if (seen(e) && t.length > 220 && !e.closest("[data-example]")) fail("W7", "all", `긴 문단(${t.length}자): "${t.slice(0, 40)}"`); });
}
function structure(d, sealed) {
  const data = d.getElementById("data"); if (!data) fail("C7", "all", "id=data인 JSON이 없음"); else try { const a = JSON.parse(data.textContent), b = window.EXPECT; if (b && JSON.stringify(a) !== JSON.stringify(b)) fail("C7", "all", "JSON이 실행기가 내보낸 데이터와 다름"); } catch { fail("C7", "all", "JSON을 해석할 수 없음"); }
  const num = /[-−]?\d[\d,]*(\.\d+)?/g, heads = [...d.querySelectorAll("[data-headline]")]; if (!heads.length) fail("C2", "all", "data-headline 요소가 없음");
  const X = window.EXPECT, last = X?.entries?.filter(e => e.type === "sealed").at(-1), none = last && !last.results.some(r => Object.keys(r.metrics).length); // none: nothing was accepted, so there is no After
  for (const h of heads) { const t = h.textContent; if (!/[가-힣A-Za-z]{2,}/.test(t.replace(/Before|After|ms|MB|GB|단축|감소|절감|향상|개선|증가|시도|예산|채택/g, ""))) fail("C2", "all", "대표 수치에 지표 이름이 없음"); if (!none && (t.match(num) || []).length < 2) fail("C3", "all", "대표 수치에 Before와 After의 절대값이 없음"); }
  // Each headline must show the Before and After of some sealed result, in any unit and to the precision it is written with.
  const real = (X?.kind !== "research" && last?.results || []).flatMap(r => Object.entries(r.metrics).filter(([k]) => X.contract[`metric.${k}.source`] !== "judge").map(([, m]) => [m.base, m.value]));
  const near = (t, v) => (t.match(num) || []).some(s => { const n = Math.abs(parseFloat(s.replace(/,/g, "").replace("−", "-"))), half = .5 / 10 ** (s.split(".")[1] || "").length; return [1, 1e3, 1e6, 1e9, 60, 3600, 100, 1024, 1048576, 1073741824].flatMap(u => [u, 1 / u]).some(u => Math.abs(n * u - Math.abs(v)) <= half * u * 1.01 + Math.abs(v) * 1e-4); });
  if (real.length) for (const h of heads) if (!real.some(p => p.every(v => near(h.textContent, v)))) fail("C8", "all", `대표 수치가 봉인 입력의 측정값과 다름. 기록: ${real.map(p => p.join(" → ")).join(", ").slice(0, 80)}`);
  const text = d.body.textContent; if (heads.length && !none && X?.kind !== "research" && !(/Before/.test(text) && /After/.test(text))) fail("W3", "all", "Before와 After 표기가 없음");
  const charts = [...d.querySelectorAll("[data-chart]")].filter(seen); if (!charts.length) fail("G1", "all", "그래프(data-chart)가 없음");
  for (const c of charts) { const t = c.dataset.chart, y = c.querySelector('[data-axis="y"]'), v = t && (c.closest("section") || d.body).textContent.replace(/\s+/g, " "); if (!t || !v.includes(t.replace(/\s+/g, " "))) fail("G2", "all", `그래프 제목이 화면에 없음: "${t}"`); if (!y) fail("G2", "all", `세로축 이름이 없음: "${t}"`); else if (!/(낮|높|작|클|많|적|짧|길|빠)\S*수록\s?좋|(lower|higher) is better/i.test(y.textContent + (y.getAttribute("aria-label") || ""))) fail("G2", "all", `축 이름에 좋은 방향이 없음: "${y.textContent.trim().slice(0, 40)}"`); }
  const spread = (X?.entries || []).flatMap(e => Object.values(e.metrics || {})), exact = spread.length > 0 && spread.every(m => m.se === 0); // nothing was measured with noise
  if (exact); else if (charts.length && !d.querySelector("[data-error]")) fail("G4", "all", "오차 표시(data-error)가 없음"); else if (charts.length && !/95\s*%/.test(d.body.innerText)) fail("G4", "all", "오차 막대가 95% 신뢰구간이라는 표기가 없음");
  const ex = [...d.querySelectorAll("[data-example]")], ids = new Set((window.EXPECT?.entries || []).filter(e => e.type === "trial").map(e => String(e.id))); if (!ex.length) fail("C6", "all", "실제 사례(data-example)가 없음"); for (const e of ex) if (window.EXPECT && !ids.has(e.dataset.example)) fail("C6", "all", `기록에 없는 시도 번호: ${e.dataset.example}`);
  const toc = d.querySelector("nav[data-toc]"); if (!toc) fail("L1", "all", "목차(nav[data-toc])가 없음"); else { d.querySelectorAll("h2").forEach(h => { const id = h.id || h.closest("[id]")?.id; if (seen(h) && !(id && toc.querySelector(`a[href="#${CSS.escape(id)}"]`))) fail("L1", "all", `목차에 없는 제목: "${h.textContent.trim().slice(0, 30)}"`); }); if (!d.querySelector("button[aria-expanded]")) fail("L1", "all", "목차를 접고 펼치는 버튼(aria-expanded)이 없음"); }
  d.querySelectorAll("section").forEach(s => { if (seen(s) && s.textContent.replace(/\s+/g, "").length > 700 && !s.querySelector("svg,img,video,canvas,table,[data-plot]")) fail("G1", "all", `그림 없이 글로만 이어지는 섹션: ${name(s.querySelector("h2,h3") || s)}`); });
  d.querySelectorAll("video[controls]").forEach(() => fail("M5", "all", "내용을 가리는 기본 조작부(controls)를 사용함"));
}
// A static picture passes every other rule, so charts must answer the pointer and demos their controls.
async function alive(d) {
  const W = d.defaultView, hits = []; const mo = new W.MutationObserver(l => hits.push(...l.map(m => m.target).filter(t => !(t.closest ? t : t.parentElement)?.closest("nav")))); mo.observe(d.body, { subtree: true, childList: true, attributes: true, characterData: true });
  // A response is a DOM change, a repainted canvas, or a started animation inside "box", which must be still beforehand so that unrelated changes do not count. The table of contents follows scrolling, not the chart.
  const look = e => [...e.querySelectorAll("canvas")].map(c => { try { return c.toDataURL(); } catch { return ""; } }).join(), runs = e => e.getAnimations({ subtree: true }).length, moved = (box, a) => hits.some(t => box.contains(t)) || look(box) !== a;
  const quiet = async box => { for (let i = 0; i < 40; i++) { const a = look(box); hits.length = 0; await wait(150); if (!moved(box, a)) return true; } return false; };
  const changed = async (box, act, ms = 150) => { if (!await quiet(box)) return false; const a = look(box), g = runs(box); hits.length = 0; act(); await wait(ms); return moved(box, a) || runs(box) > g; };
  const point = (t, c, x, y) => { const send = (e, k, bubbles) => e.dispatchEvent(new W[k[0] === "p" ? "PointerEvent" : "MouseEvent"](k, { bubbles, clientX: x, clientY: y, view: W })); for (let e = t; e && c.contains(e); e = e.parentElement) for (const k of ["pointerenter", "mouseenter"]) send(e, k, false); for (const k of ["pointerover", "pointermove", "mouseover", "mousemove"]) send(t, k, true); };
  const charts = [...d.querySelectorAll("[data-chart]")].filter(seen), demos = [...d.querySelectorAll("[data-demo]")].filter(seen); let any = false;
  if (!await quiet(d.body)) { fail("M4", "all", "화면이 계속 바뀌어 조작에 반응하는지 확인할 수 없음. 동작 줄이기 설정(prefers-reduced-motion)에서는 자동 재생을 멈춰야 함"); mo.disconnect(); return; }
  for (const c of charts) { if (any) break; const p = c.querySelector("[data-plot]") || c; p.scrollIntoView({ block: "center", behavior: "instant" }); await wait(80); const r = p.getBoundingClientRect(), at = [];
    for (let i = 0; i < 24; i++) for (let j = 0; j < 12; j++) at.push([r.left + (i + .5) * r.width / 24, r.top + (j + .5) * r.height / 12]); for (const t of p.querySelectorAll("circle,rect,path,use,[tabindex]")) { const q = t.getBoundingClientRect(); at.push([q.left + q.width / 2, q.top + q.height / 2]); }
    any = await changed(d.body, () => { for (const [x, y] of at) { const t = d.elementFromPoint(x, y); if (t && c.contains(t)) point(t, c, x, y); } }); }
  if (charts.length && !any) fail("M4", "all", "포인터에 반응해 값을 보여 주는 그래프가 없음");
  if (!demos.length && !(d.body.dataset.noDemo || "").trim()) fail("M7", "all", "실제 동작을 재생하는 요소(data-demo)가 없음");
  for (const m of demos) { if (m.querySelector("video")) continue; m.scrollIntoView({ block: "center", behavior: "instant" }); await wait(80); let ok = false;
    for (const r of m.querySelectorAll("input[type=range]")) ok ||= await changed(m, () => { r.value = r.max || 100; r.dispatchEvent(new W.Event("input", { bubbles: true })); r.dispatchEvent(new W.Event("change", { bubbles: true })); });
    for (const b of m.querySelectorAll("button:not(:disabled)")) ok ||= await changed(m, () => b.click(), 600);
    if (!ok) fail("M7", "all", `조작해도 움직이지 않는 데모: "${m.dataset.demo}"`); }
  mo.disconnect();
}
function layout(d, w) {
  const win = d.defaultView, root = d.documentElement; if (root.scrollWidth > root.clientWidth + 1) fail("L2", w, `페이지가 가로로 ${root.scrollWidth - root.clientWidth}px 넘침`);
  const scroller = e => { const p = e.parentElement; if (!p || p === d.body) return false; if (!sideways.has(e)) sideways.set(e, /auto|scroll/.test(win.getComputedStyle(p).overflowX) || scroller(p)); return sideways.get(e); };
  for (const e of d.body.querySelectorAll("*")) { if (e.closest("svg,script,style") || !e.clientWidth || !seen(e)) continue; const s = win.getComputedStyle(e); if (e.scrollWidth > e.clientWidth + 2 && s.display !== "inline" && !/auto|scroll/.test(s.overflowX) && e.textContent.trim() && !/^(HTML|BODY)$/.test(e.tagName) && textNodes(d, e).some(n => seen(n.parentElement) && !scroller(n.parentElement) && rectOf(n).some(q => q.right > e.getBoundingClientRect().right + 2))) fail("L2", w, `내용이 상자를 ${e.scrollWidth - e.clientWidth}px 넘침: ${name(e)}`); }
  const boxes = []; for (const n of textNodes(d)) { const p = n.parentElement; if (!seen(p)) continue; const svg = p.closest("svg"), fs = parseFloat(win.getComputedStyle(p).fontSize) * (svg && p.getScreenCTM ? Math.abs(p.getScreenCTM().a) || 1 : 1); if (fs < 10.95 && !p.closest("sup,sub")) fail("L4", w, `글자 크기 ${fs.toFixed(1)}px: "${n.textContent.trim().slice(0, 24)}"`); for (const r of svg ? [p.getBoundingClientRect()] : rectOf(n)) boxes.push([r, p, n]); }
  const vis = boxes.filter(([, p]) => (p.closest("svg") || !scroller(p)) && !p.closest("nav,header,dialog") && win.getComputedStyle(p).position !== "fixed").sort((a, b) => a[0].top - b[0].top);
  for (let i = 0; i < vis.length; i++) for (let j = i + 1; j < vis.length && vis[j][0].top < vis[i][0].bottom; j++) { const [a, p] = vis[i], [b, q] = vis[j]; if (p === q || p.contains(q) || q.contains(p)) continue; if (hit(a, b, 2.5)) fail("G6", w, `글자가 겹침: "${vis[i][2].textContent.trim().slice(0, 18)}" / "${vis[j][2].textContent.trim().slice(0, 18)}"`); }
  for (const svg of d.querySelectorAll("svg")) { if (!seen(svg)) continue; const T = [...svg.querySelectorAll("text")].filter(seen).map(t => [t, t.getBoundingClientRect()]); if (!T.length) continue; for (const g of svg.querySelectorAll("line,path,polyline")) { if (!seen(g) || !g.getTotalLength || g.closest("defs,marker,clipPath")) continue; const s = win.getComputedStyle(g); if (s.stroke === "none" || +s.strokeOpacity < .15 || parseFloat(s.strokeWidth) > 8) continue; let L; try { L = g.getTotalLength(); } catch { continue; } const m = g.getScreenCTM(); if (!m || !L) continue; const k = Math.min(400, Math.ceil(L / 3)); next: for (const [t, r] of T) { if (win.getComputedStyle(t).paintOrder.startsWith("stroke")) continue; let c = 0; for (let i = 0; i <= k; i++) { const q = g.getPointAtLength(L * i / k), x = q.x * m.a + q.y * m.c + m.e, y = q.x * m.b + q.y * m.d + m.f; if (x > r.left + 1 && x < r.right - 1 && y > r.top + r.height * .22 && y < r.bottom - r.height * .22 && ++c > 1) { fail("G6", w, `선이 글자를 지나감: "${t.textContent.trim().slice(0, 24)}"`); continue next; } } } } }
  const sig = e => e.tagName + "." + String(e.className?.baseVal ?? e.className).split(" ")[0]; for (const g of d.querySelectorAll("body *")) { if (g.children.length < 2 || g.closest("svg,table,nav,pre,ul:not([data-row]),ol:not([data-row])") || !seen(g)) continue; const K = [...g.children].filter(seen), rows = {}; if (K.length < 2) continue; if (!g.matches("[data-row]") && !(K[0].className && K.every(k => sig(k) === sig(K[0])))) continue; K.forEach(k => { const t = Math.round(k.getBoundingClientRect().top); (rows[t] ??= []).push(k); }); for (const R of Object.values(rows)) { if (R.length < 2) continue; const P = R.map(k => [...k.querySelectorAll("h3,h4,p,button,video,img,figure,[class]")].filter(e => !e.closest("svg") && seen(e))), first = P.map(l => { const m = {}; l.forEach(e => m[sig(e)] ??= e); return m; }); for (const s of Object.keys(first[0])) { if (!first.every(f => f[s])) continue; const t = first.map(f => f[s].getBoundingClientRect().top), dy = Math.max(...t) - Math.min(...t); if (dy > 2) { fail("L3", w, `나란한 요소의 높이가 ${dy.toFixed(0)}px 어긋남: ${name(first[0][s])}`); break; } } } }
  for (const c of d.querySelectorAll("[data-chart]")) { const l = c.querySelector("[data-legend]"), p = c.querySelector("[data-plot]"); if (!l || !p || !seen(l) || !seen(p)) continue; const gap = p.getBoundingClientRect().top - l.getBoundingClientRect().bottom; if (gap < -2 || gap > 64) fail("G3", w, `범례가 그래프 바로 위에 있지 않음(${gap.toFixed(0)}px): "${c.dataset.chart}"`); }
  d.querySelectorAll("[data-legend]").forEach(l => { if (!l.closest("[data-chart]")) fail("G3", w, `그래프 밖에 있는 범례: ${name(l)}`); });
}
function contrast(d, mode) {
  const win = d.defaultView; for (const n of textNodes(d)) { const p = n.parentElement; if (p.closest("svg,video,button:disabled,[aria-hidden=true]") || !seen(p)) continue; const s = win.getComputedStyle(p); let bg = [255, 255, 255, 0], skip = false; const st = []; for (let e = p; e; e = e.parentElement) { const c = win.getComputedStyle(e); if (c.backgroundImage !== "none") skip = true; const q = rgb(c.backgroundColor); if (q[3] > 0) { st.push(q); if (q[3] === 1) break; } } if (skip) continue; bg = st.length && st.at(-1)[3] === 1 ? st.pop() : (mode === "dark" ? [18, 18, 18, 1] : [255, 255, 255, 1]); while (st.length) bg = mix(st.pop(), bg); const a = lum(mix(rgb(s.color), bg)), b = lum(bg), k = (Math.max(a, b) + .05) / (Math.min(a, b) + .05), fs = parseFloat(s.fontSize), big = fs >= 24 || fs >= 18.6 && +s.fontWeight >= 700; if (k < (big ? 2.95 : 4.45)) fail("L5", mode, `대비 ${k.toFixed(1)}: "${n.textContent.trim().slice(0, 24)}"`); }
}
(async () => {
  let crash = "";
  try {
  source();
  for (const w of WIDTHS) for (const mode of w === 1440 ? ["light", "dark"] : ["light"]) {
    const f = document.createElement("iframe"); f.style.cssText = `width:${w}px;height:900px;border:0;display:block;color-scheme:${mode}`; document.body.append(f); const errs = []; f.contentWindow.addEventListener("error", e => errs.push(e.message));
    const inject = `<script>addEventListener("error",e=>parent.postMessage("ERR "+e.message,"*"));addEventListener("unhandledrejection",e=>parent.postMessage("ERR "+e.reason,"*"))<\/script>`, on = e => String(e.data).startsWith("ERR ") && !/ResizeObserver loop/.test(e.data) && fail("L2", w, "스크립트 오류: " + e.data.slice(4)); addEventListener("message", on);
    f.srcdoc = HTML.replace(/<head[^>]*>|<!doctype[^>]*>/i, m => m + inject); await new Promise(r => f.onload = r); const d = f.contentDocument; await wait(300);
    for (let y = 0; y < d.documentElement.scrollHeight; y += 700) { f.contentWindow.scrollTo(0, y); await wait(60); } await wait(2200); f.contentWindow.scrollTo(0, 0); await wait(100);
    shown = new WeakMap(); sized = new WeakMap(); sideways = new WeakMap(); if (mode === "light") layout(d, w); if (w === 1440) contrast(d, mode); if (w === 1440 && mode === "light") { words(d); structure(d); if (d.getAnimations().some(a => a.effect?.getTiming().iterations === Infinity)) fail("M4", "all", "끝나지 않는 애니메이션이 있음"); await alive(d); }
    if (d.body.innerText.trim().length < 40) fail("L2", w, "내용이 표시되지 않음"); removeEventListener("message", on); f.remove();
  }
  } catch (e) { crash = "CHECK-ERROR " + e.stack; }
  const o = document.getElementById("result"); document.head.replaceChildren(); document.body.replaceChildren(o); o.textContent = crash || [...found].sort().join("\n") + "\nCHECK-DONE " + found.size;
})();
