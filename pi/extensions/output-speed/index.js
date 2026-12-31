import { DEFAULT_REFRESH_MS, DEFAULT_WINDOW_MS, createOutputMeter } from "./meter.js";
import { addToolCount, countToolsFromEntries } from "./tools.js";
import { renderStatusText } from "./layout.js";

export { formatDuration, formatRate, renderStatusText } from "./layout.js";

export const STATUS_KEY = "kstack.output-speed";
const DELTA_TYPES = new Set(["text_delta", "thinking_delta", "toolcall_delta"]);

export function setupOutputSpeed(pi, {
  now = () => performance.now(),
  windowMs = DEFAULT_WINDOW_MS,
  refreshMs = DEFAULT_REFRESH_MS,
  widthSource = () => {
    const columns = process.stdout?.columns;
    return Number.isFinite(columns) && columns > 0 ? columns : 120;
  },
  subscribeResize = handler => {
    const stream = typeof process !== "undefined" ? process.stdout : undefined;
    if (!stream || stream.isTTY !== true || typeof stream.on !== "function" || typeof stream.off !== "function") return () => {};
    stream.on("resize", handler);
    return () => stream.off("resize", handler);
  },
  scheduler = {
    setInterval: (fn, ms) => setInterval(fn, ms),
    clearInterval: id => clearInterval(id),
  },
} = {}) {
  const meter = createOutputMeter({ windowMs, now });
  let timer = null;
  let active = false;
  let lastCtx = null;
  let uiCtx = null;
  let lastRendered = undefined;
  let turnStartedAt = null;
  let state = { phase: "ready" };
  let toolCounts = new Map();
  let unsubscribeResize = null;

  function canRender(ctx) {
    return ctx?.hasUI !== false && typeof ctx?.ui?.setStatus === "function";
  }

  function paint(ctx, force = false) {
    const target = ctx ?? uiCtx;
    if (target) uiCtx = target;
    if (!canRender(target)) return;
    const text = renderStatusText({ width: widthSource(), state, toolCounts });
    if (!force && text === lastRendered) return;
    lastRendered = text;
    target.ui.setStatus(STATUS_KEY, text);
  }

  function clearStatus(ctx) {
    const target = ctx ?? uiCtx;
    if (!canRender(target)) return;
    lastRendered = undefined;
    target.ui.setStatus(STATUS_KEY, undefined);
  }

  function ensureResizeListener() {
    if (unsubscribeResize) return;
    unsubscribeResize = subscribeResize(() => paint(uiCtx, true));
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
      state = { phase: "live", tps: meter.sample(now()).tps };
      paint(lastCtx);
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
    state = { phase: "ready" };
    toolCounts = countToolsFromEntries(ctx.sessionManager?.getBranch?.() ?? []);
    ensureResizeListener();
    paint(ctx, true);
  });

  pi.on("session_shutdown", (_event, ctx) => {
    turnStartedAt = null;
    reset();
    state = { phase: "ready" };
    toolCounts = new Map();
    clearStatus(ctx ?? uiCtx);
    unsubscribeResize?.();
    unsubscribeResize = null;
    uiCtx = null;
  });

  pi.on("session_tree", (_event, ctx) => {
    toolCounts = countToolsFromEntries(ctx.sessionManager?.getBranch?.() ?? []);
    paint(ctx);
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
    state = { phase: "waiting" };
    paint(ctx);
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
    state = result ? { phase: "final", ...result } : { phase: "empty" };
    paint(ctx ?? lastCtx);
    lastCtx = null;
  });

  pi.on("tool_execution_end", (event, ctx) => {
    if (event.parentToolCallId) return;
    addToolCount(toolCounts, event.toolName);
    paint(ctx);
  });
}

export default function outputSpeed(pi) {
  setupOutputSpeed(pi);
}
