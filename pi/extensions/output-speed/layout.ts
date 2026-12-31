import { DEFAULT_MAX_VISIBLE_TOOLS, toolsText } from "./tools.ts";

export const ICONS = {
  ready: "○",
  waiting: "⏳",
  live: "⚡",
  empty: "⚠",
  tokens: "↓",
  ttft: "🕒",
  generation: "⌛",
  tools: "🔧",
};

export function formatRate(tps) {
  if (!Number.isFinite(tps) || tps <= 0) return "0.0";
  return tps >= 100 ? tps.toFixed(0) : tps.toFixed(1);
}

export function formatDuration(ms) {
  const seconds = Math.max(0, ms) / 1000;
  if (seconds < 60) return `${seconds.toFixed(1)}s`;
  const minutes = Math.floor(seconds / 60);
  const rest = Math.floor(seconds % 60);
  return `${minutes}m ${String(rest).padStart(2, "0")}s`;
}

function isWideCodePoint(cp) {
  return cp >= 0x1100 && (
    cp <= 0x115f ||
    cp === 0x2329 ||
    cp === 0x232a ||
    (cp >= 0x2e80 && cp <= 0xa4cf && cp !== 0x303f) ||
    (cp >= 0xac00 && cp <= 0xd7a3) ||
    (cp >= 0xf900 && cp <= 0xfaff) ||
    (cp >= 0xfe10 && cp <= 0xfe19) ||
    (cp >= 0xfe30 && cp <= 0xfe6f) ||
    (cp >= 0xff00 && cp <= 0xff60) ||
    (cp >= 0xffe0 && cp <= 0xffe6)
  );
}

function codePointWidth(cp) {
  if (cp === 0x200d || cp === 0xfe0e || cp === 0xfe0f) return 0;
  if (cp >= 0x1f000 || cp === 0x231b || cp === 0x23f1 || cp === 0x23f3 || cp === 0x26a0 || cp === 0x26a1) return 2;
  return isWideCodePoint(cp) ? 2 : 1;
}

export function cellWidth(text) {
  let width = 0;
  for (const ch of text) width += codePointWidth(ch.codePointAt(0));
  return width;
}

export function truncateWidth(text, width) {
  if (width <= 0) return "";
  if (cellWidth(text) <= width) return text;
  const target = width - 1;
  let result = "";
  let used = 0;
  for (const ch of text) {
    const next = codePointWidth(ch.codePointAt(0));
    if (used + next > target) break;
    result += ch;
    used += next;
  }
  return `${result}…`;
}

const TIERS = [
  {
    speed: (rate, mark) => `${ICONS.live} Output speed: ${mark}${rate} tok/s`,
    tokens: (mark, count) => `${ICONS.tokens} Output tokens: ${mark}${count}`,
    ttft: text => `${ICONS.ttft} TTFT: ${text}`,
    generation: text => `${ICONS.generation} Generation time: ${text}`,
    ready: `${ICONS.ready} Output speed: no response yet`,
    waiting: `${ICONS.waiting} Output speed: waiting for first token...`,
    empty: `${ICONS.empty} Output speed: no output tokens`,
    toolsLabel: "Tools",
    totalLabel: "Total tool calls",
  },
  {
    speed: (rate, mark) => `${ICONS.live} Output speed: ${mark}${rate} tok/s`,
    tokens: (mark, count) => `${ICONS.tokens} Out tokens: ${mark}${count}`,
    ttft: text => `${ICONS.ttft} TTFT: ${text}`,
    generation: text => `${ICONS.generation} Gen time: ${text}`,
    ready: `${ICONS.ready} Output speed: no response yet`,
    waiting: `${ICONS.waiting} Output speed: waiting for first token...`,
    empty: `${ICONS.empty} Output speed: no output tokens`,
    toolsLabel: "Tools",
    totalLabel: "Total calls",
  },
  {
    speed: (rate, mark) => `${ICONS.live} Speed: ${mark}${rate} tok/s`,
    tokens: (mark, count) => `${ICONS.tokens} Tokens: ${mark}${count}`,
    ttft: text => `${ICONS.ttft} TTFT ${text}`,
    generation: text => `${ICONS.generation} Gen ${text}`,
    ready: `${ICONS.ready} No response yet`,
    waiting: `${ICONS.waiting} Waiting for first token...`,
    empty: `${ICONS.empty} No output tokens`,
    toolsLabel: "Tools",
    totalLabel: "Total",
  },
  {
    speed: (rate, mark) => `${ICONS.live} ${mark}${rate} tok/s`,
    tokens: (mark, count) => `${ICONS.tokens} ${mark}${count} tok`,
    ttft: text => `${ICONS.ttft} ${text}`,
    generation: text => `${ICONS.generation} ${text}`,
    ready: `${ICONS.ready} No response yet`,
    waiting: `${ICONS.waiting} Waiting...`,
    empty: `${ICONS.empty} No output`,
    toolsLabel: "",
    totalLabel: "Total",
  },
];

function metricText(state, tier) {
  switch (state.phase) {
    case "live": {
      const mark = state.tps > 0 ? "~" : "";
      return tier.speed(formatRate(state.tps), mark);
    }
    case "final": {
      const mark = state.estimated ? "~" : "";
      const parts = [
        tier.speed(formatRate(state.tps), mark),
        tier.tokens(mark, state.tokens),
      ];
      if (Number.isFinite(state.ttftMs)) parts.push(tier.ttft(formatDuration(state.ttftMs)));
      parts.push(tier.generation(formatDuration(state.elapsedMs)));
      return parts.join(" | ");
    }
    case "waiting":
      return tier.waiting;
    case "empty":
      return tier.empty;
    case "ready":
    default:
      return tier.ready;
  }
}

function toolsSegment(counts, visible, tier) {
  const body = toolsText(counts, visible, {
    toolsLabel: tier.toolsLabel,
    totalLabel: tier.totalLabel,
  });
  return `${ICONS.tools} ${body}`;
}

export function renderStatusText({ width, state, toolCounts = new Map() }) {
  const targetWidth = Number.isFinite(width) && width > 0 ? Math.floor(width) : 120;
  const counts = toolCounts ?? new Map();
  const maxVisible = Math.min(DEFAULT_MAX_VISIBLE_TOOLS, counts.size);
  let best = null;
  let bestScore = -1;

  for (let index = 0; index < TIERS.length; index += 1) {
    const tier = TIERS[index];
    const rank = TIERS.length - index;
    const metric = metricText(state, tier);
    const visibleOptions = counts.size === 0
      ? [0]
      : Array.from({ length: maxVisible + 1 }, (_, offset) => maxVisible - offset);
    for (const visible of visibleOptions) {
      const text = `${metric} | ${toolsSegment(counts, visible, tier)}`;
      if (cellWidth(text) > targetWidth) continue;
      const score = visible * 10 + rank;
      if (score > bestScore) {
        best = text;
        bestScore = score;
      }
    }
  }

  if (best) return best;
  const dense = TIERS[TIERS.length - 1];
  const fallback = `${metricText(state, dense)} | ${toolsSegment(counts, 0, dense)}`;
  return truncateWidth(fallback, targetWidth);
}
