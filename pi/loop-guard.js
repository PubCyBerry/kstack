import { isDeepStrictEqual } from "node:util";

export default function loopGuard(pi) {
  let last;
  let count = 0;

  function reset() {
    last = undefined;
    count = 0;
  }

  pi.on("session_start", reset);
  pi.on("message_start", ({ message }) => {
    if (message.role === "user") reset();
  });

  pi.on("tool_call", ({ toolName, input }) => {
    const call = { toolName, input };
    if (!isDeepStrictEqual(last, call)) {
      last = structuredClone(call);
      count = 1;
      return;
    }
    if (++count < 3) return;
    return {
      block: true,
      reason: "Repeated identical tool call. Use the previous result or change approach.",
      terminate: count >= 4,
    };
  });
}
