import { DEFAULT_REFRESH_MS, DEFAULT_WINDOW_MS, createOutputMeter } from "./meter.js";
import { addToolCount, countToolsFromEntries, toolsText } from "./tools.js";

export const STATUS_KEY = "kstack.output-speed";
export const READY_TEXT = "Output speed: no response yet";
export const WAITING_TEXT = "Output speed: waiting for first token...";
export const NO_OUTPUT_TEXT = "Output speed: no output tokens";
const DELTA_TYPES = new Set(["text_delta", "thinking_delta", "toolcall_delta"]);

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

export function liveText(sample) {
  const mark = sample.tps > 0 ? "~" : "";
  return `Output speed: ${mark}${formatRate(sample.tps)} tok/s`;
}

export function finalText(result) {
  const mark = result.estimated ? "~" : "";
  const ttft = Number.isFinite(result.ttftMs) ? ` | TTFT: ${formatDuration(result.ttftMs)}` : "";
  return `Output speed: ${mark}${formatRate(result.tps)} tok/s | Output tokens: ${mark}${result.tokens}${ttft} | Generation time: ${formatDuration(result.elapsedMs)}`;
}

export function setupOutputSpeed(pi, {
  now = () => performance.now(),
  windowMs = DEFAULT_WINDOW_MS,
  refreshMs = DEFAULT_REFRESH_MS,
  scheduler = {
    setInterval: (fn, ms) => setInterval(fn, ms),
    clearInterval: id => clearInterval(id),
  },
} = {}) {
  const meter = createOutputMeter({ windowMs, now });
  let timer = null;
  let active = false;
  let lastCtx = null;
  let lastRendered = undefined;
  let turnStartedAt = null;
  let baseText = READY_TEXT;
  let toolCounts = new Map();

  function canRender(ctx) {
    return ctx?.hasUI !== false && typeof ctx?.ui?.setStatus === "function";
  }

  function statusText() {
    return `${baseText} | ${toolsText(toolCounts)}`;
  }

  function paint(ctx, force = false) {
    if (!canRender(ctx)) return;
    const text = statusText();
    if (!force && text === lastRendered) return;
    lastRendered = text;
    ctx.ui.setStatus(STATUS_KEY, text);
  }

  function setBase(ctx, text, force = false) {
    baseText = text;
    paint(ctx, force);
  }

  function clearStatus(ctx) {
    if (!canRender(ctx)) return;
    lastRendered = undefined;
    ctx.ui.setStatus(STATUS_KEY, undefined);
  }

  function stopTimer() {
    if (timer === null) return;
    scheduler.clearInterval(timer);
    timer = null;
  }

  function startTimer(ctx) {
    if (timer !== null || !canRender(ctx)) return;
    timer = scheduler.setInterval(() => {
      if (!active || !lastCtx) {
        stopTimer();
        return;
      }
      setBase(lastCtx, liveText(meter.sample(now())));
    }, refreshMs);
    timer?.unref?.();
  }

  function reset(startAt) {
    stopTimer();
    active = false;
    lastCtx = null;
    meter.begin(startAt);
  }

  pi.on("session_start", (_event, ctx) => {
    turnStartedAt = null;
    reset();
    toolCounts = countToolsFromEntries(ctx.sessionManager?.getBranch?.() ?? []);
    setBase(ctx, READY_TEXT, true);
  });

  pi.on("session_shutdown", (_event, ctx) => {
    const target = ctx ?? lastCtx;
    turnStartedAt = null;
    reset();
    toolCounts = new Map();
    clearStatus(target);
  });

  pi.on("session_tree", (_event, ctx) => {
    toolCounts = countToolsFromEntries(ctx.sessionManager?.getBranch?.() ?? []);
    paint(ctx ?? lastCtx);
  });

  pi.on("turn_start", () => {
    turnStartedAt = now();
  });

  pi.on("message_start", (event, ctx) => {
    if (event.message?.role !== "assistant") return;
    const startAt = turnStartedAt ?? now();
    reset(startAt);
    turnStartedAt = null;
    active = true;
    lastCtx = ctx;
    setBase(ctx, WAITING_TEXT);
  });

  pi.on("message_update", (event, ctx) => {
    const update = event.assistantMessageEvent;
    if (!update || !DELTA_TYPES.has(update.type)) return;
    const delta = update.delta;
    if (typeof delta !== "string" || delta.length === 0) return;
    if (!active) {
      const startAt = turnStartedAt ?? now();
      stopTimer();
      meter.begin(startAt);
      turnStartedAt = null;
      active = true;
    }
    lastCtx = ctx;
    meter.addDelta(delta.length, now());
    startTimer(ctx);
  });

  pi.on("message_end", (event, ctx) => {
    const message = event.message;
    if (message?.role !== "assistant" || !active) return;
    stopTimer();
    active = false;
    const result = meter.finish({
      tokens: message.usage?.output,
      at: now(),
      durationMs: message.durationMs,
    });
    setBase(ctx ?? lastCtx, result ? finalText(result) : NO_OUTPUT_TEXT);
    lastCtx = null;
  });

  pi.on("tool_execution_end", (event, ctx) => {
    if (event.parentToolCallId) return;
    addToolCount(toolCounts, event.toolName);
    paint(ctx ?? lastCtx);
  });
}

export default function outputSpeed(pi) {
  setupOutputSpeed(pi);
}
