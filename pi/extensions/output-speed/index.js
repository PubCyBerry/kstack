import { DEFAULT_REFRESH_MS, DEFAULT_WINDOW_MS, createOutputMeter } from "./meter.js";

export const STATUS_KEY = "kstack.output-speed";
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
  const tps = formatRate(sample.tps);
  return sample.tps > 0 ? `~${tps} tok/s` : `${tps} tok/s`;
}

export function finalText(result) {
  const mark = result.estimated ? "~" : "";
  return `${mark}${formatRate(result.tps)} tok/s | ${mark}${result.tokens} tok | ${formatDuration(result.elapsedMs)}`;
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

  function canRender(ctx) {
    return ctx?.hasUI !== false && typeof ctx?.ui?.setStatus === "function";
  }

  function render(ctx, text, force = false) {
    if (!canRender(ctx)) return;
    if (!force && text === lastRendered) return;
    lastRendered = text;
    ctx.ui.setStatus(STATUS_KEY, text);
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
      render(lastCtx, liveText(meter.sample(now())));
    }, refreshMs);
    timer?.unref?.();
  }

  function reset() {
    stopTimer();
    active = false;
    lastCtx = null;
    meter.begin();
  }

  pi.on("session_start", (_event, ctx) => {
    reset();
    render(ctx, undefined, true);
  });

  pi.on("session_shutdown", (_event, ctx) => {
    const target = ctx ?? lastCtx;
    reset();
    render(target, undefined, true);
  });

  pi.on("message_start", (event, ctx) => {
    if (event.message?.role !== "assistant") return;
    reset();
    active = true;
    lastCtx = ctx;
    render(ctx, undefined);
  });

  pi.on("message_update", (event, ctx) => {
    const update = event.assistantMessageEvent;
    if (!update || !DELTA_TYPES.has(update.type)) return;
    const delta = update.delta;
    if (typeof delta !== "string" || delta.length === 0) return;
    if (!active) {
      stopTimer();
      meter.begin();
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
    render(ctx ?? lastCtx, result ? finalText(result) : undefined);
    lastCtx = null;
  });
}

export default function outputSpeed(pi) {
  setupOutputSpeed(pi);
}
