import { randomUUID } from "node:crypto";

function tail(result) {
  const text = result.content?.filter(part => part.type === "text").map(part => part.text).join("\n") ?? "";
  return text.length > 4096 ? "[last 4096 characters]\n" + text.slice(-4096) : text;
}

export function createJobs(pi, { yieldMs = 10_000, warnMs = 300_000, limit = 4 } = {}) {
  const active = new Map();

  function describe(job) {
    const status = job.controller.signal.aborted ? "cancellation requested, awaiting exit" : "running";
    const seconds = Math.round((performance.now() - job.start) / 1000);
    return `Job ${job.id} ${status} (${seconds}s elapsed)\n${job.output}`;
  }

  function control(id, cancel = false) {
    if (!id && !cancel) return [...active.values()].map(describe).join("\n") || "No active jobs.";
    const job = active.get(id);
    if (!job) throw new Error("Unknown or finished job.");
    if (cancel) job.controller.abort();
    return describe(job);
  }

  async function run(key, signal, onUpdate, execute) {
    signal?.throwIfAborted();
    for (const job of active.values()) {
      if (job.key === key) return pending(job, true);
    }
    if (active.size >= limit) throw new Error("Shell job limit reached. Inspect shell_jobs before retrying.");

    const job = {
      key, id: randomUUID().slice(0, 8), controller: new AbortController(),
      start: performance.now(), background: false, output: "",
    };
    active.set(job.id, job);
    const abort = () => job.controller.abort();
    signal?.addEventListener("abort", abort, { once: true });
    const update = result => {
      job.output = tail(result);
      if (!job.background) onUpdate?.(result);
    };

    const yielded = new Promise(resolve => {
      job.release = () => resolve({ isError: true, content: [{ type: "text", text: "Session closed" }] });
      job.timer = setTimeout(() => {
        job.background = true;
        resolve(pending(job, false));
      }, yieldMs);
    });
    const done = Promise.resolve()
      .then(() => {
        job.controller.signal.throwIfAborted();
        return execute(job.controller.signal, update);
      })
      .catch(error => ({
        isError: true, content: [{ type: "text", text: error.message ?? String(error) }],
      }))
      .then(result => {
        clearTimeout(job.timer);
        clearTimeout(job.warning);
        if (!active.delete(job.id) || !job.background) return result;
        const cancelled = job.controller.signal.aborted;
        const status = cancelled ? "cancelled" : result.isError ? "failed" : "ok";
        const durationMs = Math.round(performance.now() - job.start);
        pi.sendMessage({
          customType: "kstack.shell.done",
          display: true,
          content: `Job ${job.id} ${cancelled ? "exited after cancellation request" : status} (${durationMs}ms)\n${tail(result)}`,
          details: { jobId: job.id, status, durationMs },
        }, { triggerTurn: !cancelled, deliverAs: "steer" });
        return result;
      });
    try {
      const result = await Promise.race([done, yielded]);
      if (job.background && active.has(job.id)) {
        job.warning = setTimeout(() => {
          if (active.has(job.id)) pi.sendMessage({
            customType: "kstack.shell.slow", display: true,
            content: `Job ${job.id} is still running. Check /jobs or cancel with /jobs stop ${job.id}.`,
          }, { triggerTurn: false });
        }, Math.max(0, warnMs - (performance.now() - job.start)));
      }
      return result;
    } finally {
      signal?.removeEventListener("abort", abort);
    }
  }

  function pending(job, duplicate) {
    const output = describe(job) + "\nCompletion will be delivered automatically. Do not repeat the command.";
    return {
      content: [{ type: "text", text: output }],
      details: duplicate ? undefined : { kstackJob: job.id },
      structuredContent: { status: "running", job_id: job.id, output },
    };
  }

  function shutdown() {
    for (const job of active.values()) {
      clearTimeout(job.timer);
      clearTimeout(job.warning);
      job.background = true;
      job.release();
      job.controller.abort();
    }
    active.clear();
  }

  return { run, control, shutdown };
}
