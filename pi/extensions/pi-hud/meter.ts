export const DEFAULT_WINDOW_MS = 2000;
export const DEFAULT_REFRESH_MS = 200;

export function createOutputMeter({ windowMs = DEFAULT_WINDOW_MS, now = () => performance.now() } = {}) {
  let entries = [];
  let head = 0;
  let totalChars = 0;
  let firstDeltaAt = null;
  let startedAt = null;

  function begin(at = now()) {
    entries = [];
    head = 0;
    totalChars = 0;
    firstDeltaAt = null;
    startedAt = Number.isFinite(at) ? at : null;
  }

  function addDelta(chars, at = now()) {
    if (!Number.isFinite(chars) || chars <= 0) return;
    if (firstDeltaAt === null) firstDeltaAt = at;
    entries.push({ at, chars });
    totalChars += chars;
  }

  function prune(at) {
    const cutoff = at - windowMs;
    while (head < entries.length && entries[head].at <= cutoff) head += 1;
    if (head > 0 && head * 2 >= entries.length) {
      entries = entries.slice(head);
      head = 0;
    }
  }

  function sample(at = now()) {
    prune(at);
    let chars = 0;
    for (let i = head; i < entries.length; i += 1) chars += entries[i].chars;
    const elapsedMs = firstDeltaAt === null ? 0 : Math.max(0, at - firstDeltaAt);
    const spanMs = Math.min(windowMs, elapsedMs);
    const tps = chars > 0 && spanMs > 0 ? chars / 4 / (spanMs / 1000) : 0;
    return { tps, tokens: chars / 4, elapsedMs, windowMs };
  }

  function finish({ tokens: providerTokens, at = now(), durationMs } = {}) {
    const elapsedMs = firstDeltaAt !== null
      ? Math.max(0, at - firstDeltaAt)
      : Number.isFinite(durationMs) ? Math.max(0, durationMs) : 0;
    const hasProviderTokens = Number.isFinite(providerTokens) && providerTokens > 0;
    const totalTokens = hasProviderTokens ? Math.round(providerTokens) : Math.ceil(totalChars / 4);
    if (totalTokens <= 0 && totalChars <= 0) return null;
    const tps = elapsedMs > 0 ? totalTokens / (elapsedMs / 1000) : 0;
    const ttftMs = firstDeltaAt !== null && startedAt !== null
      ? Math.max(0, firstDeltaAt - startedAt)
      : undefined;
    return { tps, tokens: totalTokens, elapsedMs, estimated: !hasProviderTokens, ttftMs };
  }

  return { begin, addDelta, sample, finish };
}
