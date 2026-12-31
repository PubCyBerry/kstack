import { createBashToolDefinition } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { createJobs } from "./jobs.ts";

export default function asyncShell(pi) {
  const jobs = createJobs(pi);
  pi.on("session_shutdown", jobs.shutdown);

  const bash = createBashToolDefinition(process.cwd());
  pi.registerTool({
    ...bash,
    description: bash.description + " In interactive sessions a long command returns a job ID after 10s. Completion is automatic. Use shell_jobs to inspect or cancel it.",
    outputSchema: Type.Union([bash.outputSchema, Type.Object({
      status: Type.Literal("running"), job_id: Type.String(), output: Type.String(),
    })]),
    execute(id, args, signal, onUpdate, ctx) {
      const { shellPath, shellCommandPrefix } = pi.getSettings();
      const tool = createBashToolDefinition(ctx.cwd, { shellPath, commandPrefix: shellCommandPrefix });
      const execute = (abort, update) => tool.execute(id, args, abort, update, ctx);
      if (!ctx.hasUI) return execute(signal, onUpdate);
      const key = JSON.stringify([ctx.cwd, shellPath, shellCommandPrefix, args.command]);
      return jobs.run(key, signal, onUpdate, execute);
    },
  });

  pi.registerTool({
    name: "shell_jobs",
    label: "Shell jobs",
    description: "List active jobs, inspect a job by ID, or cancel with id and cancel=true.",
    parameters: Type.Object({
      id: Type.Optional(Type.String()),
      cancel: Type.Optional(Type.Boolean()),
    }),
    async execute(_id, { id, cancel }) {
      return { content: [{ type: "text", text: jobs.control(id, cancel) }] };
    },
  });

  pi.registerCommand("jobs", {
    description: "List active shell jobs or cancel one with /jobs stop <id>",
    async handler(args, ctx) {
      const parts = args.trim().split(/\s+/);
      if (parts[0] && (parts[0] !== "stop" || parts.length !== 2)) {
        return ctx.ui.notify("Usage: /jobs or /jobs stop <id>", "warning");
      }
      try {
        ctx.ui.notify(jobs.control(parts[1], parts[0] === "stop"), "info");
      } catch (error) {
        ctx.ui.notify(error.message, "warning");
      }
    },
  });
}
