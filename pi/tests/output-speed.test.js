import assert from "node:assert/strict";
import test from "node:test";
import { createOutputMeter } from "../extensions/output-speed/meter.js";
import { addToolCount, countToolsFromEntries, toolsText } from "../extensions/output-speed/tools.js";
import {
  NO_OUTPUT_TEXT,
  READY_TEXT,
  STATUS_KEY,
  WAITING_TEXT,
  finalText,
  formatDuration,
  formatRate,
  liveText,
  setupOutputSpeed,
} from "../extensions/output-speed/index.js";

const NO_TOOLS = "Tools: none | Total tool calls: 0";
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

test("formatters label every value and keep estimated markers", () => {
  assert.equal(formatRate(0), "0.0");
  assert.equal(formatRate(42.34), "42.3");
  assert.equal(formatRate(142.6), "143");
  assert.equal(formatDuration(400), "0.4s");
  assert.equal(formatDuration(65_000), "1m 05s");
  assert.equal(liveText({ tps: 42.34 }), "Output speed: ~42.3 tok/s");
  assert.equal(liveText({ tps: 0 }), "Output speed: 0.0 tok/s");
  assert.equal(finalText({ tps: 42.34, tokens: 512, elapsedMs: 11300, estimated: false }),
    "Output speed: 42.3 tok/s | Output tokens: 512 | Generation time: 11.3s");
  assert.equal(finalText({ tps: 42.34, tokens: 512, elapsedMs: 11300, estimated: false, ttftMs: 1200 }),
    "Output speed: 42.3 tok/s | Output tokens: 512 | TTFT: 1.2s | Generation time: 11.3s");
  assert.equal(finalText({ tps: 5, tokens: 1, elapsedMs: 200, estimated: true, ttftMs: 300 }),
    "Output speed: ~5.0 tok/s | Output tokens: ~1 | TTFT: 0.3s | Generation time: 0.2s");
});

test("counts tools from branch entries and renders a bounded summary", () => {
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
  assert.equal(toolsText(new Map()), NO_TOOLS);

  const many = new Map([["a", 5], ["b", 4], ["c", 3], ["d", 2], ["e", 1]]);
  assert.equal(toolsText(many), "Tools: a ×5, b ×4, c ×3, d ×2, +1 more | Total tool calls: 15");
});

function setupExtension(branchEntries = []) {
  const clock = createClock();
  const handlers = {};
  const statuses = [];
  const intervals = new Map();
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
  setupOutputSpeed(pi, { now: clock.now, windowMs: 1000, refreshMs: 100, scheduler });
  const tick = () => {
    for (const { fn } of intervals.values()) fn();
  };
  const status = () => statuses.at(-1);
  const emit = (name, event) => handlers[name](event, ctx);
  const assistant = (extra = {}) => ({ role: "assistant", ...extra });
  return { clock, handlers, statuses, intervals, tick, status, emit, assistant, ctx };
}

test("streams labeled live estimates every refresh tick and finalizes with provider tokens", () => {
  const app = setupExtension();
  app.emit("session_start", { type: "session_start" });
  assert.equal(app.status(), withStatus(READY_TEXT));

  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_start", { message: app.assistant() });
  assert.equal(app.status(), withStatus(WAITING_TEXT));

  app.clock.set(100);
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "text_delta", delta: "hello world" },
  });
  assert.equal(app.intervals.size, 1);
  assert.equal(app.status(), withStatus(WAITING_TEXT));

  app.clock.set(200);
  app.tick();
  assert.equal(app.status(), withStatus("Output speed: ~27.5 tok/s"));

  app.clock.set(300);
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "thinking_delta", delta: "1234567890" },
  });
  app.clock.set(400);
  app.tick();
  assert.equal(app.status(), withStatus("Output speed: ~17.5 tok/s"));
  assert.equal(app.intervals.size, 1);

  app.clock.set(500);
  app.emit("message_end", {
    message: app.assistant({ usage: { output: 8 }, durationMs: 400 }),
  });
  assert.equal(app.status(), withStatus("Output speed: 20.0 tok/s | Output tokens: 8 | TTFT: 0.1s | Generation time: 0.4s"));
  assert.equal(app.intervals.size, 0);
  assert.equal(app.statuses.some(text => text === undefined), false);
});

test("keeps the status row present through waiting, estimation and shutdown", () => {
  const app = setupExtension();
  app.emit("session_start", { type: "session_start" });
  app.emit("message_start", { message: { role: "user" } });
  assert.equal(app.status(), withStatus(READY_TEXT));

  app.clock.set(600);
  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "text_delta", delta: "abcd" },
  });
  assert.equal(app.intervals.size, 1);
  app.clock.set(700);
  app.tick();
  assert.equal(app.status(), withStatus("Output speed: ~10.0 tok/s"));

  app.clock.set(700);
  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_start", { message: app.assistant() });
  assert.equal(app.status(), withStatus(WAITING_TEXT));
  assert.equal(app.intervals.size, 0);

  app.clock.set(800);
  app.emit("message_update", {
    message: app.assistant(),
    assistantMessageEvent: { type: "toolcall_delta", delta: "{}" },
  });
  app.clock.set(900);
  app.tick();
  assert.equal(app.status(), withStatus("Output speed: ~5.0 tok/s"));
  app.emit("message_end", { message: { role: "toolResult" } });
  assert.equal(app.intervals.size, 1);

  app.clock.set(1000);
  app.emit("message_end", { message: app.assistant({ usage: { output: 0 } }) });
  assert.equal(app.status(), withStatus("Output speed: ~5.0 tok/s | Output tokens: ~1 | TTFT: 0.1s | Generation time: 0.2s"));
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
});

test("tracks tool usage and total calls across status states", () => {
  const branch = [{ type: "message", message: { role: "toolResult", toolName: "grep" } }];
  const app = setupExtension(branch);
  app.emit("session_start", { type: "session_start" });
  assert.equal(app.status(), withStatus(READY_TEXT, "Tools: grep ×1 | Total tool calls: 1"));

  app.emit("turn_start", { type: "turn_start" });
  app.emit("message_start", { message: app.assistant() });
  assert.equal(app.status(), withStatus(WAITING_TEXT, "Tools: grep ×1 | Total tool calls: 1"));

  app.emit("tool_execution_end", { toolName: "read" });
  assert.equal(app.status(), withStatus(WAITING_TEXT, "Tools: grep ×1, read ×1 | Total tool calls: 2"));

  app.emit("tool_execution_end", { toolName: "read" });
  assert.equal(app.status(), withStatus(WAITING_TEXT, "Tools: read ×2, grep ×1 | Total tool calls: 3"));

  app.emit("tool_execution_end", { toolName: "bash", parentToolCallId: "parent" });
  assert.equal(app.status(), withStatus(WAITING_TEXT, "Tools: read ×2, grep ×1 | Total tool calls: 3"));

  branch.push(
    { type: "message", message: { role: "toolResult", toolName: "read" } },
    { type: "message", message: { role: "toolResult", toolName: "read" } },
    { type: "message", message: { role: "toolResult", toolName: "bash" } },
  );
  app.emit("session_tree", { type: "session_tree" });
  assert.equal(app.status(), withStatus(WAITING_TEXT, "Tools: read ×2, grep ×1, bash ×1 | Total tool calls: 4"));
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
  assert.equal(app.status(), withStatus(NO_OUTPUT_TEXT));
  assert.equal(app.intervals.size, 0);
  assert.equal(app.statuses.includes(undefined), false);

  const handlers = {};
  setupOutputSpeed({ on: (name, handler) => { handlers[name] = handler; } }, {
    scheduler: { setInterval() { throw new Error("should not schedule"); }, clearInterval() {} },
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
