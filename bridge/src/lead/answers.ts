// What a task in the user's own folder found, one Markdown file per task beside
// the done record. Like that record it outlives the task's row in the store and a
// reset, and goes with the project's data folder.

import { readFileSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { atomicWriteFile } from "../discovery";
import { withoutClosingNow } from "./now-line";
import { leadStorePath } from "./store";

/** The app gets the whole file in one frame. */
export const ANSWER_FILE_MAX_BYTES = 256 * 1024;
export const ANSWERS_DROPPED = "Older answers were left out because this file was full.";
export const ANSWER_CUT = "The rest of this answer was too long to keep.";

const CUT_END = `\n\n${ANSWER_CUT}`;
const TITLES = " · ";

/** Undefined for an id the bridge never issues, so none can name a path. */
export function answerPath(abDir: string, projectId: string, taskId: string): string | undefined {
  if (!/^[A-Za-z0-9_-]+$/.test(taskId)) return undefined;
  return join(dirname(leadStorePath(abDir, projectId)), "lead-answers", `${taskId}.md`);
}

/** Undefined when nothing is kept; throws when the file is there and cannot be read. */
export function readAnswer(abDir: string, projectId: string, taskId: string): string | undefined {
  const path = answerPath(abDir, projectId, taskId);
  if (path === undefined) return undefined;
  try {
    return readFileSync(path, "utf8") || undefined;
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    throw err;
  }
}

const headingOf = (title: string): string => title.replace(/\s+/g, " ").trim();

/** A report as it is kept: whole, without its closing Now line. */
const kept = (report: string): string =>
  withoutClosingNow(report.replace(/\r\n?/g, "\n")).replace(/^(?:[^\S\n]*\n)+/, "").trimEnd();

/** Whether a kept answer has all of this report. */
export const holdsReport = (answer: string, report: string): boolean => answer.includes(kept(report));

const isOurs = (heading: string, titles: ReadonlySet<string>): boolean =>
  titles.has(heading) || heading.split(TITLES).every((t) => titles.has(t));

/** Where sections start. A report can have headings of its own, so after the first only the task's goal titles count. */
function sectionStarts(text: string, titles: ReadonlySet<string>): number[] {
  return [...text.matchAll(/^## (.*)\n\n/gm)]
    .filter((m, i) => i === 0 || (isOurs(m[1]!, titles) && text.startsWith("\n\n", m.index - 2)))
    .map((m) => m.index);
}

/** The section that already holds this report. A report may use the goal titles as its own
 *  headings, which look like more sections, so the whole report is matched as it stands. */
function sectionWith(text: string, report: string, starts: readonly number[]): { start: number; cut: boolean } | undefined {
  // Only a file with one section is ever cut.
  if (text.endsWith(`${CUT_END}\n`)) {
    const start = starts[0]!;
    return report.startsWith(text.slice(text.indexOf("\n", start) + 2, -CUT_END.length - 1)) ? { start, cut: true } : undefined;
  }
  for (const start of starts) {
    const body = text.indexOf("\n", start) + 2;
    const end = body + report.length;
    if (text.startsWith(report, body) && (end === text.length - 1 || starts.includes(end + 2))) return { start, cut: false };
  }
  return undefined;
}

const isFull = (text: string): boolean => Buffer.byteLength(text) >= ANSWER_FILE_MAX_BYTES;

function cutBytes(text: string, max: number): string {
  const bytes = Buffer.from(text);
  if (bytes.length <= max) return text;
  let end = Math.max(max, 0);
  // Back to the start of a character, so none is cut in half.
  while (end > 0 && (bytes[end]! & 0xc0) === 0x80) end -= 1;
  return bytes.toString("utf8", 0, end).trimEnd();
}

function cutEnd(text: string): string {
  const whole = text.endsWith(`${CUT_END}\n`) ? text.slice(0, -CUT_END.length - 1) : text.trimEnd();
  return `${cutBytes(whole, ANSWER_FILE_MAX_BYTES - 2 - Buffer.byteLength(CUT_END))}${CUT_END}\n`;
}

/** Drops from the oldest section on, never past the start of the newest one. */
function dropOldest(text: string, newest: number, starts: readonly number[]): string {
  if (!isFull(text)) return text;
  let kept = text;
  for (const at of starts.slice(1).filter((s) => s <= newest)) {
    kept = `${ANSWERS_DROPPED}\n\n${text.slice(at)}`;
    if (!isFull(kept)) return kept;
  }
  return cutEnd(kept);
}

/** The file with one more report in it. */
function withAnswer(before: string | undefined, title: string, report: string, titles: ReadonlySet<string>): string {
  const section = `## ${title}\n\n${report}\n`;
  if (before === undefined) return dropOldest(section, 0, [0]);
  const starts = sectionStarts(before, titles);
  const same = sectionWith(before, report, starts);
  if (!same) {
    const text = `${before}\n${section}`;
    return dropOldest(text, before.length + 1, sectionStarts(text, titles));
  }
  const headingEnd = before.indexOf("\n", same.start);
  const heading = before.slice(same.start + "## ".length, headingEnd);
  if (`${TITLES}${heading}${TITLES}`.includes(`${TITLES}${title}${TITLES}`)) return before;
  const text = `${before.slice(0, headingEnd)}${TITLES}${title}${before.slice(headingEnd)}`;
  if (!isFull(text)) return text;
  // A title is not worth dropping an answer for.
  return same.cut ? cutEnd(text) : before;
}

/** Puts the file back as it was, unless something else was added since. Never throws. */
export type UndoAnswer = () => void;

/** Adds one goal's report. Undefined when the report holds nothing to keep; throws when it could not be written. */
export function addAnswer(
  abDir: string,
  projectId: string,
  taskId: string,
  a: { title: string; report: string; titles: readonly string[] },
): UndoAnswer | undefined {
  const path = answerPath(abDir, projectId, taskId);
  const report = kept(a.report);
  if (path === undefined || report === "") return undefined;
  const before = readAnswer(abDir, projectId, taskId);
  const after = withAnswer(before, headingOf(a.title), report, new Set(a.titles.map(headingOf)));
  const write = (text: string): void => atomicWriteFile(path, text, { fileMode: 0o600 });
  write(after);
  return () => {
    try {
      if (readAnswer(abDir, projectId, taskId) !== after) return;
      if (before === undefined) rmSync(path, { force: true });
      else write(before);
    } catch {
      // An extra report in the file costs nothing, and the refusal being reported matters more.
    }
  };
}
