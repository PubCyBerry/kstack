import assert from "node:assert/strict";
import test from "node:test";
import { createOutputMeter } from "../extensions/output-speed/meter.ts";
import { addToolCount, countToolsFromEntries, toolsText } from "../extensions/output-speed/tools.ts";
import { cellWidth, formatDuration, formatRate, renderStatusText } from "../extensions/output-speed/layout.ts";
import { STATUS_KEY, setupOutputSpeed } from "../extensions/output-speed/index.ts";

const NO_TOOLS = "🔧 Tools: none | Total tool calls: 0";
const withStatus = (base, tools = NO_TOOLS) => `${base} | ${tools}`;

function createClock() {
  let value = 0;
  return { now: () => value, set: next => { value = next; } };
}

test("rolling window keeps recent deltas, slides out old ones and decays when idle", () => {
  const clock = createClock();
  const meter = createOutputMeter({ windowMs: 2000, now: clock.now });
  meter.begin();
  meter.addDelta(40, 1000);
  assert.equal(meter.sample(1000).tps, 0);
  assert.equal(meter.sample(1500).tps, 20);
  assert.equal(meter.sample(2000).tps, 10);
  meter.addDelta(40, 2500);
  const sample = meter.sample(3000);
  assert.equal(sample.tps, 5);
  assert.equal(sample.tokens, 10);
  assert.equal(sample.elapsedMs, 2000);
  assert.equal(meter.sample(3500).tps, 5);
  assert.equal(meter.sample(4500).tps, 0);
  assert.equal(meter.sample(4500).tokens, 0);
});

test("begin resets the window and ignores non-positive deltas", () => {
  const clock = createClock();
  const meter = createOutputMeter({ windowMs: 1000, now: clock.now });
  meter.begin();
  meter.addDelta(100, 0);
  meter.addDelta(0, 10);
  meter.addDelta(-4, 20);
  meter.begin();
  assert.deepEqual(meter.sample(500), { tps: 0, tokens: 0, elapsedMs: 0, windowMs: 1000 });
});

test("finish prefers provider output tokens and measures from the first delta", () => {
  const clock = createClock();
  const meter = createOutputMeter({ now: clock.now });
  meter.begin();
  meter.addDelta(400, 1000);
  const result = meter.finish({ tokens: 120, at: 3000, durationMs: 9000 });
  assert.deepEqual(result, { tps: 60, tokens: 120, elapsedMs: 2000, estimated: false, ttftMs: 1000 });
});

test("finish falls back to the streamed estimate and reports estimated", () => {
  const clock = createClock();
  const meter = createOutputMeter({ now: clock.now });
  meter.begin();
  meter.addDelta(41, 1000);
  const result = meter.finish({ tokens: 0, at: 2000 });
  assert.deepEqual(result, { tps: 11, tokens: 11, elapsedMs: 1000, estimated: true, ttftMs: 1000 });
});

test("finish uses message duration when no deltas were streamed", () => {
  const clock = createClock();
  const meter = createOutputMeter({ now: clock.now });
  meter.begin();
  const result = meter.finish({ tokens: 50, at: 5000, durationMs: 2000 });
  assert.deepEqual(result, { tps: 25, tokens: 50, elapsedMs: 2000, estimated: false, ttftMs: undefined });
});

test("finish returns null when there was no output", () => {
  const clock = createClock();
  const meter = createOutputMeter({ now: clock.now });
  meter.begin();
  assert.equal(meter.finish({ tokens: 0, at: 1000 }), null);
  assert.equal(meter.finish({ tokens: 0, at: 1000, durationMs: 500 }), null);
});

test("formatters keep labels, icons and estimated markers", () => {
  assert.equal(formatRate(0), "0.0");
  assert.equal(formatRate(42.34), "42.3");
  assert.equal(formatRate(142.6), "143");
  assert.equal(formatDuration(400), "0.4s");
  assert.equal(formatDuration(65_000), "1m 05s");

  const final = { phase: "final", tps: 42.34, tokens: 512, elapsedMs: 11300, estimated: false, ttftMs: 1200 };
  assert.equal(
    renderStatusText({ width: 200, state: final }),
    "⚡ Output speed: 42.3 tok/s | ↓ Output tokens: 512 | 🕒 TTFT: 1.2s | ⌛ Generation time: 11.3s | 🔧 Tools: none | Total tool calls: 0",
  );
  assert.equal(
    renderStatusText({ width: 200, state: { ...final, tps: 5, tokens: 1, elapsedMs: 200, ttftMs: 300, estimated: true } }),
    "⚡ Output speed: ~5.0 tok/s | ↓ Output tokens: ~1 | 🕒 TTFT: 0.3s | ⌛ Generation time: 0.2s | 🔧 Tools: none | Total tool calls: 0",
  );
  assert.equal(renderStatusText({ width: 200, state: { phase: "live", tps: 42.3 } }),
    "⚡ Output speed: ~42.3 tok/s | 🔧 Tools: none | Total tool calls: 0");
  assert.equal(renderStatusText({ width: 200, state: { phase: "ready" } }),
    `○ Output speed: no response yet | ${NO_TOOLS}`);
  assert.equal(renderStatusText({ width: 200, state: { phase: "waiting" } }),
    `⏳ Output speed: waiting for first token... | ${NO_TOOLS}`);
  assert.equal(renderStatusText({ width: 200, state: { phase: "empty" } }),
    `⚠ Output speed: no output tokens | ${NO_TOOLS}`);
});

test("adaptive layout stays inside the terminal width and shrinks detail", () => {
  const final = { phase: "final", tps: 46.7, tokens: 373, ttftMs: 1200, elapsedMs: 8000, estimated: false };
  const tools = new Map([["read", 3], ["bash", 2]]);
  const wide = renderStatusText({ width: 200, state: final, toolCounts: tools });
  assert.equal(wide,
    "⚡ Output speed: 46.7 tok/s | ↓ Output tokens: 373 | 🕒 TTFT: 1.2s | ⌛ Generation time: 8.0s | 🔧 Tools: read ×3, bash ×2 | Total tool calls: 5");
  const narrow = renderStatusText({ width: 80, state: final, toolCounts: tools });
  assert.equal(narrow,
    "⚡ 46.7 tok/s | ↓ 373 tok | 🕒 1.2s | ⌛ 8.0s | 🔧 read ×3, bash ×2 | Total: 5");
  for (const width of [200, 163, 140, 120, 100, 80, 60, 40, 20]) {
    const text = renderStatusText({ width, state: final, toolCounts: tools });
    assert.ok(cellWidth(text) <= width, `status width ${cellWidth(text)} exceeds ${width}`);
  }

  const manyTools = new Map([["read", 3], ["bash", 2], ["grep", 1], ["edit", 1], ["write", 1]]);
  const compact = renderStatusText({ width: 120, state: final, toolCounts: manyTools });
  assert.ok(cellWidth(compact) <= 120);
  assert.match(compact, /\+1 more/);
  assert.match(compact, /Total: 8/);
  const truncated = renderStatusText({ width: 20, state: final, toolCounts: manyTools });
  assert.equal(cellWidth(truncated), 20);
  assert.match(truncated, /…$/);
});

test("counts tools from branch entries and renders bounded summaries", () => {
  const entries = [
    { type: "message", message: { role: "toolResult", toolName: "read" } },
    { type: "message", message: { role: "assistant" } },
    { type: "custom_message", message: { role: "toolResult", toolName: "read" } },
    { type: "message", message: { role: "toolResult", toolName: "bash" } },
    { type: "message", message: { role: "toolResult", toolName: "read" } },
  ];
  const counts = countToolsFromEntries(entries);
  assert.deepEqual([...counts], [["read", 2], ["bash", 1]]);
  assert.equal(toolsText(counts), "Tools: read ×2, bash ×1 | Total tool calls: 3");

  addToolCount(counts, "bash");
  assert.equal(toolsText(counts), "Tools: read ×2, bash ×2 | Total tool calls: 4");

  addToolCount(counts, "  edit\nfile ");
  assert.equal(toolsText(counts), "Tools: read ×2, bash ×2, edit file ×1 | Total tool calls: 5");
  assert.equal(toolsText(new Map()), "Tools: none | Total tool calls: 0");
  assert.equal(toolsText(counts, 0, { totalLabel: "Total" }), "Total: 5");

  const many = new Map([["a", 5], ["b", 4], ["c", 3], ["d", 2], ["e", 1]]);
  assert.equal(toolsText(many), "Tools: a ×5, b ×4, c ×3, d ×2, +1 more | Total tool calls: 15");
});

function setupExtension(branchEntries = [], initialWidth = 200) {
  const clock = createClock();
  const handlers = {};
  const statuses = [];
  const intervals = new Map();
  let width = initialWidth;
  let resizeHandler = null;
  let nextId = 1;
  const scheduler = {
    setInterval(fn, ms) {
      const id = nextId++;
      intervals.set(id, { fn, ms, unref() {} });
      return { id, unref() {} };
    },
    clearInterval(id) {
      intervals.delete(id.id ?? id);
    },
  };
  const pi = { on: (name, handler) => { handlers[name] = handler; } };
  const ctx = {
    hasUI: true,
    ui: {
      setStatus(key, text) {
        if (key === STATUS_KEY) statuses.push(text);
      },
    },
    sessionManager: {
      getBranch: () => branchEntries,
    },
  };
  setupOutputSpeed(pi, {
    now: clock.now,
    windowMs: 1000,
    refreshMs: 100,
    scheduler,
    widthSource: () => width,
    subscribeResize: handler => {
      resizeHandler = handler;
      return () => { resizeHandler = null; };
    },
  });
  const tick = () => {
    for (const { fn } of intervals.values()) fn();
  };
  const status = () => statuses.at(-1);
  const emit = (name, event) => handlers[name](event, ctx);
  const assistant = (extra = {}) => ({ role: "assistant", ...extra });
  const setWidth = next => {
    width = next;
    resizeHandler?.();
  };
  return {
    clock, handlers, statuses, intervals, tick, status, emit, assistant, ctx, setWidth,
    resizeAttached: () => resizeHandler !== null,
  };
}

test("streams labeled live estimates every refresh tick and finalizes with provider tokens", () => {
  const app = setupExtension();
  app.emit("session_start", { type: "session_start" });
  assert.equal(app.status(), withStatus("○ Output speed: no response yet"));

  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_start", { message: app.assistant() });
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token..."));

  app.clock.set(100);
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "text_delta", delta: "hello world" },
  });
  assert.equal(app.intervals.size, 1);
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token..."));

  app.clock.set(200);
  app.tick();
  assert.equal(app.status(), withStatus("⚡ Output speed: ~27.5 tok/s"));

  app.clock.set(300);
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "thinking_delta", delta: "1234567890" },
  });
  app.clock.set(400);
  app.tick();
  assert.equal(app.status(), withStatus("⚡ Output speed: ~17.5 tok/s"));
  assert.equal(app.intervals.size, 1);

  app.clock.set(500);
  app.emit("message_end", {
    message: app.assistant({ usage: { output: 8 }, durationMs: 400 }),
  });
  assert.equal(app.status(), withStatus("⚡ Output speed: 20.0 tok/s | ↓ Output tokens: 8 | 🕒 TTFT: 0.1s | ⌛ Generation time: 0.4s"));
  assert.equal(app.intervals.size, 0);
  assert.equal(app.statuses.some(text => text === undefined), false);
});

test("keeps the status row present through waiting, estimation and shutdown", () => {
  const app = setupExtension();
  app.emit("session_start", { type: "session_start" });
  app.emit("message_start", { message: { role: "user" } });
  assert.equal(app.status(), withStatus("○ Output speed: no response yet"));

  app.clock.set(600);
  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "text_delta", delta: "abcd" },
  });
  assert.equal(app.intervals.size, 1);
  app.clock.set(700);
  app.tick();
  assert.equal(app.status(), withStatus("⚡ Output speed: ~10.0 tok/s"));

  app.clock.set(700);
  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_start", { message: app.assistant() });
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token..."));
  assert.equal(app.intervals.size, 0);

  app.clock.set(800);
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "toolcall_delta", delta: "{}" },
  });
  app.clock.set(900);
  app.tick();
  assert.equal(app.status(), withStatus("⚡ Output speed: ~5.0 tok/s"));
  app.emit("message_end", { message: { role: "toolResult" } });
  assert.equal(app.intervals.size, 1);

  app.clock.set(1000);
  app.emit("message_end", { message: app.assistant({ usage: { output: 0 } }) });
  assert.equal(app.status(), withStatus("⚡ Output speed: ~5.0 tok/s | ↓ Output tokens: ~1 | 🕒 TTFT: 0.1s | ⌛ Generation time: 0.2s"));
  assert.equal(app.intervals.size, 0);
  assert.equal(app.statuses.slice(0, -1).includes(undefined), false);

  app.clock.set(1100);
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "text_delta", delta: "x" },
  });
  assert.equal(app.intervals.size, 1);
  app.emit("session_shutdown", { type: "session_shutdown" });
  assert.equal(app.intervals.size, 0);
  assert.equal(app.status(), undefined);
  assert.equal(app.resizeAttached(), false);
});

test("tracks tool usage and total calls across status states", () => {
  const branch = [{ type: "message", message: { role: "toolResult", toolName: "grep" } }];
  const app = setupExtension(branch);
  app.emit("session_start", { type: "session_start" });
  assert.equal(app.status(), withStatus("○ Output speed: no response yet", "🔧 Tools: grep ×1 | Total tool calls: 1"));

  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_start", { message: app.assistant() });
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token...", "🔧 Tools: grep ×1 | Total tool calls: 1"));

  app.emit("tool_execution_end", { toolName: "read" });
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token...", "🔧 Tools: grep ×1, read ×1 | Total tool calls: 2"));

  app.emit("tool_execution_end", { toolName: "read" });
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token...", "🔧 Tools: read ×2, grep ×1 | Total tool calls: 3"));

  app.emit("tool_execution_end", { toolName: "bash", parentToolCallId: "parent" });
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token...", "🔧 Tools: read ×2, grep ×1 | Total tool calls: 3"));

  app.emit("session_tree", { type: "session_tree" });
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token...", "🔧 Tools: grep ×1 | Total tool calls: 1"));

  branch.push(
    { type: "message", message: { role: "toolResult", toolName: "read" } },
    { type: "message", message: { role: "toolResult", toolName: "read" } },
    { type: "message", message: { role: "toolResult", toolName: "bash" } },
  );
  app.emit("session_tree", { type: "session_tree" });
  assert.equal(app.status(), withStatus("⏳ Output speed: waiting for first token...", "🔧 Tools: read ×2, grep ×1, bash ×1 | Total tool calls: 4"));
});

test("repaints when the terminal width changes", () => {
  const app = setupExtension([], 200);
  app.emit("session_start", { type: "session_start" });
  assert.equal(app.status(), withStatus("○ Output speed: no response yet"));
  assert.equal(app.resizeAttached(), true);

  app.setWidth(40);
  assert.equal(app.status(), "○ No response yet | 🔧 none | Total: 0");
  assert.ok(cellWidth(app.status()) <= 40);

  app.setWidth(200);
  assert.equal(app.status(), withStatus("○ Output speed: no response yet"));
});

test("shows a labeled empty result instead of collapsing the footer row", () => {
  const app = setupExtension();
  app.emit("session_start", { type: "session_start" });
  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_start", { message: app.assistant() });
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "toolcall_start" },
  });
  assert.equal(app.intervals.size, 0);
  app.emit("message_end", { message: app.assistant({ usage: { output: 0 } }) });
  assert.equal(app.status(), withStatus("⚠ Output speed: no output tokens"));
  assert.equal(app.intervals.size, 0);
  assert.equal(app.statuses.includes(undefined), false);

  const handlers = {};
  setupOutputSpeed({ on: (name, handler) => { handlers[name] = handler; } }, {
    scheduler: { setInterval() { throw new Error("should not schedule"); }, clearInterval() {} },
    subscribeResize: () => () => {},
  });
  const ctx = { hasUI: false, ui: { setStatus() { throw new Error("should not render"); } } };
  handlers.session_start({ type: "session_start" }, ctx);
  handlers.message_start({ message: { role: "assistant" } }, ctx);
  handlers.message_update({
    message: { role: "assistant" },
    assistantMessageEvent: { type: "text_delta", delta: "abc" },
  }, ctx);
  handlers.message_end({ message: { role: "assistant", usage: { output: 2 } } }, ctx);
});
