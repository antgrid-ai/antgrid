import { REPORT_HEAD_CHARS, REPORT_TAIL_CHARS } from "./contracts";

// read_agent_history caps each turn below this report's own budget, so it cannot
// show the cut middle either. The agent can, and so can get_state once
// mark_goal_done has kept the report of a task without a branch.
const markerLine = (left: number): string =>
  `[... ${left} characters left out of the middle of this report; ask the agent if you need them ...]`;

// The marker is for the Lead's eyes only: it is stripped before a report is
// searched for a citation, so no one can cite it as proof. Keep in step with markerLine.
const MARKER_RE = /^\[\.\.\. \d+ characters left out of the middle of this report; ask the agent if you need them \.\.\.\]$/gm;

/** Keeps the start of a worker's final message, where it leads with its claim and
 *  the commit, and its end, where the "Not verified", "Not done" and "Now" lines
 *  are read from. Cuts fall on line boundaries; one line longer than its share is
 *  cut by characters. */
export function clipReport(text: string): string {
  if (text.length <= REPORT_HEAD_CHARS + REPORT_TAIL_CHARS) return text;
  const lines = text.split("\n");
  let head = "";
  let i = 0;
  while (i < lines.length && head.length + lines[i]!.length + 1 <= REPORT_HEAD_CHARS) head += `${lines[i++]}\n`;
  if (head === "") head = `${text.slice(0, REPORT_HEAD_CHARS)}\n`;
  let tail = "";
  let j = lines.length;
  while (j > i && tail.length + lines[j - 1]!.length + 1 <= REPORT_TAIL_CHARS) tail = `${lines[--j]}\n${tail}`;
  if (tail === "") tail = text.slice(-REPORT_TAIL_CHARS);
  tail = tail.replace(/\n$/, "");
  const left = text.length - head.length - tail.length;
  return `${head}${markerLine(Math.max(left, 0))}\n${tail}`;
}

/** A report as a citation is searched in it: the marker line is not the worker's
 *  text, and what stood in its place is unknown, so it becomes an elision. */
export function reportForCitation(report: string): string {
  return report.replace(MARKER_RE, "...");
}
