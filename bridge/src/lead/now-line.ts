import { NOW_TEXT_MAX } from "./contracts";

// The text is the agent's own words, for display, and never authorizes anything.

// Spaces never cross a line break, so an empty marker cannot claim the next line.
const NOW_RE = /^(?:[^\S\n]|[>#*_-])*now(?:\*\*|__)?[^\S\n]*:[^\S\n]*(.+)$/gim;
// eslint-disable-next-line no-control-regex
const CONTROLS_RE = /\u001b\[[0-?]*[ -/]*[@-~]|\u001b[@-Z\\-_]|[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069*_`]/g;

function clean(raw: string): string {
  return raw.replace(CONTROLS_RE, (m) => (m === "\t" || m === "\n" || m === "\r" ? " " : "")).replace(/\s+/g, " ").trim();
}

export function nowFromReport(tail: string): string | undefined {
  let last: string | undefined;
  for (const m of tail.replace(/\r\n?/g, "\n").matchAll(NOW_RE)) last = m[1];
  if (last === undefined) return undefined;
  return clean(last) || undefined;
}

/** The report without its closing "Now:" line; one further up is part of what it says. */
export function withoutClosingNow(report: string): string {
  const text = report.trimEnd();
  const start = text.lastIndexOf("\n") + 1;
  return text.slice(start).search(NOW_RE) < 0 ? report : text.slice(0, start);
}

export function nowFromPlan(entries: readonly { text: string; status: string }[]): string | undefined {
  const running = entries.find((e) => e.status === "running");
  return running ? clean(running.text) || undefined : undefined;
}

export function workerNowText(text: string, workerName?: string): string | undefined {
  const body = clean(text);
  if (!body) return undefined;
  const full = workerName ? `${workerName}: ${body}` : body;
  if (full.length <= NOW_TEXT_MAX) return full;
  const room = NOW_TEXT_MAX - 1;
  const head = full.slice(0, room);
  const space = head.lastIndexOf(" ");
  return `${(space > 0 ? head.slice(0, space) : head).trimEnd()}…`;
}
