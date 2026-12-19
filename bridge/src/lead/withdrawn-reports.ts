// A queued report of an agent question that has since been withdrawn would reach
// the Lead as a question it must still answer, with nothing left to answer it on.

import type { QueuedLine } from "../session-bus/delivery-queue";
import { leadLineNeedsYouIds, type LeadQueuedLine } from "./outbox";

// Every fenced block a report line carries ends on its own closing fence: bodies
// have fence-like lines defused when they are rendered, so this cannot match one.
const CLOSE = /^----- END [A-Z]+ -----$/;
const QUESTION_HEAD = 'Antgrid question from task "';

/** The rendered blocks of a report line, or null when the text is not a run of
 *  fenced blocks separated by blank lines, as the outbox merges them. */
function blocksOf(text: string): string[] | null {
  const blocks: string[] = [];
  let current: string[] = [];
  for (const line of text.split("\n")) {
    if (current.length === 0 && blocks.length > 0 && line === "") continue;
    current.push(line);
    if (CLOSE.test(line)) {
      blocks.push(current.join("\n"));
      current = [];
    }
  }
  return current.length === 0 ? blocks : null;
}

const asksOneOf = (block: string, ids: readonly string[]): boolean => {
  const head = block.slice(0, block.indexOf("\n") === -1 ? block.length : block.indexOf("\n"));
  return head.startsWith(QUESTION_HEAD) && ids.some((id) => head.includes(`(question ${id})`));
};

/** The line without the reports of the given questions: the same line when it
 *  carries none, undefined when nothing else is left in it. A line that cannot
 *  be split is dropped whole rather than delivered with a dead question in it. */
export function withoutQuestionReports(line: QueuedLine, ids: readonly string[]): QueuedLine | undefined {
  const named = leadLineNeedsYouIds(line);
  const mentions = ids.filter((id) => named.includes(id) || line.text.includes(id));
  if (line.kind !== "lead-report" || mentions.length === 0) return line;
  const blocks = blocksOf(line.text);
  if (blocks === null) return undefined;
  const kept = blocks.filter((b) => !asksOneOf(b, mentions));
  if (kept.length === 0) return undefined;
  const needsYouIds = named.filter((id) => !mentions.includes(id));
  const { needsYouIds: _n, ...rest } = line as LeadQueuedLine;
  return { ...rest, text: kept.join("\n\n"), ...(needsYouIds.length > 0 ? { needsYouIds } : {}) } as LeadQueuedLine;
}
