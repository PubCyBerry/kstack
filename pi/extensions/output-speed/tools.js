export const DEFAULT_MAX_VISIBLE_TOOLS = 4;

function cleanToolName(name) {
  return name.replace(/\s+/g, " ").trim();
}

export function addToolCount(counts, name) {
  if (typeof name !== "string") return counts;
  const cleaned = cleanToolName(name);
  if (!cleaned) return counts;
  counts.set(cleaned, (counts.get(cleaned) ?? 0) + 1);
  return counts;
}

export function countToolsFromEntries(entries = []) {
  const counts = new Map();
  for (const entry of entries) {
    if (entry?.type !== "message" || entry.message?.role !== "toolResult") continue;
    addToolCount(counts, entry.message.toolName);
  }
  return counts;
}

export function totalToolCalls(counts) {
  let total = 0;
  for (const count of counts.values()) total += count;
  return total;
}

export function toolsText(counts, maxVisible = DEFAULT_MAX_VISIBLE_TOOLS) {
  const total = totalToolCalls(counts);
  if (counts.size === 0) return `Tools: none | Total tool calls: ${total}`;
  const sorted = [...counts.entries()].sort((a, b) => b[1] - a[1]);
  const visible = maxVisible > 0 ? sorted.slice(0, maxVisible) : sorted;
  const parts = visible.map(([name, count]) => `${name} ×${count}`);
  if (sorted.length > visible.length) parts.push(`+${sorted.length - visible.length} more`);
  return `Tools: ${parts.join(", ")} | Total tool calls: ${total}`;
}
