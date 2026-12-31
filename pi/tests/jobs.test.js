import assert from "node:assert/strict";
import test from "node:test";
import { createJobs } from "../extensions/async-shell/jobs.ts";

const ok = { content: [{ type: "text", text: "finished" }], structuredContent: { exit_code: 0 } };

function setup(t) {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const messages = [];
  const jobs = createJobs({ sendMessage: (msg, opts) => messages.push({ ...msg, opts }) });
  const task = Promise.withResolvers();
  const start = (key = "cmd", signal) => jobs.run(key, signal, undefined, (abort, update) => {
    abort.throwIfAborted();
    abort.addEventListener("abort", () => task.reject(new Error("aborted")), { once: true });
    update({ content: [{ type: "text", text: "progress" }] });
    return task.promise;
  });
  return { jobs, messages, task, start, tick: ms => t.mock.timers.tick(ms) };
}

test("short commands retain Pi results and do not notify", async t => {
  const { messages, task, start, tick } = setup(t);
  const result = start();
  task.resolve(ok);
  assert.equal(await result, ok);
  tick(300_000);
  assert.deepEqual(messages, []);
});

test("yield, report progress, warn once at five minutes and finish without polling", async t => {
  const { jobs, messages, task, start, tick } = setup(t);
  const result = start();
  await Promise.resolve();
  tick(10_000);
  const { structuredContent, details } = await result;
  assert.equal(structuredContent.status, "running");
  assert.match(structuredContent.output, /progress/);
  assert.equal(details.kstackJob, structuredContent.job_id);
  assert.equal((await start()).structuredContent.job_id, details.kstackJob);
  tick(300_000);
  assert.equal(messages.length, 1);
  assert.equal(messages[0].opts.triggerTurn, false);
  assert.match(jobs.control(), /running/);
  task.resolve(ok);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(messages.length, 2);
  assert.equal(messages[1].details.status, "ok");
  assert.equal(messages[1].opts.triggerTurn, true);
  assert.match(messages[1].content, /finished/);
  assert.equal(jobs.control(), "No active jobs.");
});

test("cancelling a job sends an abort without waking the model", async t => {
  const { jobs, messages, start, tick } = setup(t);
  const result = start();
  tick(10_000);
  const { details } = await result;
  jobs.control(details.kstackJob, true);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(messages[0].details.status, "cancelled");
  assert.equal(messages[0].opts.triggerTurn, false);
  assert.throws(() => jobs.control(details.kstackJob), /Unknown/);
});

test("a delayed exit cannot block shutdown or leak results into a new session", async t => {
  const { jobs, messages, task, tick } = setup(t);
  const result = jobs.run("slow", undefined, undefined, () => task.promise);
  await Promise.resolve();
  tick(10_000);
  const { details } = await result;
  assert.match(jobs.control(details.kstackJob, true), /awaiting exit/);
  jobs.shutdown();
  assert.equal(jobs.control(), "No active jobs.");
  assert.equal(await jobs.run("slow", undefined, undefined, () => ok), ok);
  task.resolve(ok);
  await new Promise(resolve => setImmediate(resolve));
  tick(300_000);
  assert.deepEqual(messages, []);
});

test("background errors reach the session and release the job slot", async t => {
  const { jobs, messages, task, start, tick } = setup(t);
  const result = start();
  tick(10_000);
  await result;
  task.reject(new Error("timeout"));
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(messages[0].details.status, "failed");
  assert.match(messages[0].content, /timeout/);
  assert.equal(jobs.control(), "No active jobs.");
});

test("foreground abort propagates and the returned job detaches from the old signal", async t => {
  const { jobs, messages, start, tick } = setup(t);
  const first = new AbortController();
  const result = start("first", first.signal);
  tick(10_000);
  await result;
  first.abort();
  assert.match(jobs.control(), /running/);
  const second = new AbortController();
  const stopped = jobs.run("second", second.signal, undefined, async signal => {
    signal.throwIfAborted();
    return ok;
  });
  second.abort();
  assert.equal((await stopped).isError, true);
  await jobs.shutdown();
  assert.deepEqual(messages, []);
});

test("limit concurrent jobs and suppress stale notifications on session shutdown", async t => {
  const { jobs, messages, start, tick } = setup(t);
  const running = ["a", "b", "c", "d"].map(key => start(key));
  await assert.rejects(start("e"), /limit/);
  tick(10_000);
  await Promise.all(running);
  await jobs.shutdown();
  tick(300_000);
  assert.deepEqual(messages, []);
  assert.equal(jobs.control(), "No active jobs.");
});
