export function summarize(entries) {
  const calls = [];
  const jobs = new Map();
  for (const entry of entries) {
    if (entry.type === "message" && entry.message.role === "toolResult") {
      const { toolName, durationMs, isError, details } = entry.message;
      const call = { toolName, durationMs, status: isError ? "failed" : "ok", id: entry.id };
      if (toolName === "bash" && details?.kstackJob) {
        call.status = "pending";
        jobs.set(details.kstackJob, call);
      }
      calls.push(call);
    }
    if (entry.type === "custom_message" && entry.customType === "kstack.shell.done") {
      const { jobId, durationMs, status } = entry.details;
      const call = jobs.get(jobId);
      if (call) Object.assign(call, { durationMs, status });
    }
  }

  const totals = { failed: 0, cancelled: 0, pending: 0 };
  for (const { status } of calls) {
    if (Object.hasOwn(totals, status)) totals[status]++;
  }
  const slowest = calls
    .filter(call => Number.isFinite(call.durationMs))
    .sort((a, b) => b.durationMs - a.durationMs)
    .slice(0, 5)
    .map(call => `${call.toolName}  ${(call.durationMs / 1000).toFixed(2)}s  ${call.status}  #${call.id}`);
  return [
    `${calls.length} calls, ${totals.failed} failed, ${totals.cancelled} cancelled, ${totals.pending} pending`,
    ...slowest,
  ].join("\n");
}

export default function toolMonitor(pi) {
  pi.registerCommand("tool-monitor", {
    description: "Show tool totals and the five slowest calls in this session branch",
    async handler(_args, ctx) {
      ctx.ui.notify(summarize(ctx.sessionManager.getBranch()), "info");
    },
  });
}
