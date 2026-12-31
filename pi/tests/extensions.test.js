import assert from "node:assert/strict";
import test from "node:test";
import loopGuard from "../extensions/loop-guard/index.ts";
import { summarize } from "../extensions/tool-monitor/index.ts";

test("block the third consecutive identical call and stop a persistent loop", () => {
  const handlers = {};
  loopGuard({ on: (name, handler) => { handlers[name] = handler; } });
  const call = (input = { path: "a", offset: 1 }) => handlers.tool_call({ toolName: "read", input });
  assert.equal(call(), undefined);
  assert.equal(call({ offset: 1, path: "a" }), undefined);
  assert.equal(call().block, true);
  assert.equal(call().terminate, true);
  assert.equal(call({ path: "b" }), undefined);
  assert.equal(call(), undefined);
  assert.equal(call(), undefined);
  handlers.message_start({ message: { role: "user" } });
  assert.equal(call(), undefined);
  assert.equal(call(), undefined);
  handlers.session_start();
  assert.equal(call(), undefined);
});

test("monitor counts jobs once and replaces yield time with final runtime", () => {
  function entry(id, message) {
    return { id, type: "message", message: { role: "toolResult", durationMs: 10_000, ...message } };
  }
  const summary = summarize([
    entry("a", { toolName: "bash", details: { kstackJob: "1" } }),
    entry("b", { toolName: "bash", details: { kstackJob: "2" } }),
    entry("c", { toolName: "read", durationMs: 200, isError: true, content: "private" }),
    { type: "custom_message", customType: "kstack.shell.done",
      details: { jobId: "1", durationMs: 100_000, status: "failed" } },
  ]);
  assert.match(summary, /3 calls, 2 failed, 0 cancelled, 1 pending/);
  assert.match(summary, /bash  100.00s  failed  #a/);
  assert.doesNotMatch(summary, /private/);
});
