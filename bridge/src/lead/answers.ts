// The reports that proved a task's goals, one file per task beside the done
// record. Like that record it outlives the task's row in the store and a reset,
// and goes with the project's data folder.

import { readFileSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { atomicWriteFile } from "../discovery";
import { LeadAnswersSchema, type LeadAnswer, type LeadAnswers } from "./contracts";
import { withoutClosingNow } from "./now-line";
import { leadStorePath } from "./store";

/** The app gets the whole file in one frame. */
export const ANSWER_FILE_MAX_BYTES = 256 * 1024;

/** Undefined for an id the bridge never issues, so none can name a path. */
export function answerPath(abDir: string, projectId: string, taskId: string): string | undefined {
  if (!/^[A-Za-z0-9_-]+$/.test(taskId)) return undefined;
  return join(dirname(leadStorePath(abDir, projectId)), "lead-answers", `${taskId}.json`);
}

function readFile(path: string): string | undefined {
  try {
    return readFileSync(path, "utf8");
  } catch (err) {
    // With a file where the folder should be, Windows says ENOENT and POSIX says ENOTDIR.
    const code = (err as NodeJS.ErrnoException).code;
    if (code === "ENOENT" || code === "ENOTDIR") return undefined;
    throw err;
  }
}

function parse(text: string | undefined): LeadAnswers | undefined {
  if (text === undefined) return undefined;
  try {
    return LeadAnswersSchema.safeParse(JSON.parse(text)).data;
  } catch {
    return undefined;
  }
}

/** Undefined when nothing is kept; throws when the file is there and cannot be read. */
export function readAnswers(abDir: string, projectId: string, taskId: string): LeadAnswers | undefined {
  const path = answerPath(abDir, projectId, taskId);
  return path === undefined ? undefined : parse(readFile(path));
}

/** A report as it is kept: whole, without its closing Now line. */
const keptText = (report: string): string =>
  withoutClosingNow(report.replace(/\r\n?/g, "\n")).replace(/^(?:[^\S\n]*\n)+/, "").trimEnd();

/** Whether the kept answers have all of this report. */
export function holdsReport(kept: LeadAnswers, report: string): boolean {
  const text = keptText(report);
  return kept.answers.some((a) => !a.endCut && a.text === text);
}

const bytesOver = (kept: LeadAnswers): number => Buffer.byteLength(JSON.stringify(kept)) - ANSWER_FILE_MAX_BYTES;

/** Drops from the oldest answer on, and cuts the end of the newest one when it is too large alone. */
function fit(kept: LeadAnswers): LeadAnswers {
  let now = kept;
  while (bytesOver(now) > 0 && now.answers.length > 1) now = { answers: now.answers.slice(1), olderDropped: true };
  if (bytesOver(now) <= 0) return now;
  const cut = (text: string): LeadAnswers => ({ ...now, answers: [{ ...now.answers[0]!, text, endCut: true }] });
  const { text } = now.answers[0]!;
  const bytes = Buffer.from(text);
  // JSON never writes a byte in less than one, so this many fewer is always enough. `stream` leaves out half a character.
  const room = Math.max(bytes.length - bytesOver(cut(text)), 0);
  return cut(new TextDecoder("utf-8", { ignoreBOM: true }).decode(bytes.subarray(0, room), { stream: true }).trimEnd());
}

function withAnswer(before: LeadAnswers | undefined, goal: LeadAnswer["goals"][number], text: string, at: number): LeadAnswers {
  if (!before) return fit({ answers: [{ goals: [goal], text, at }] });
  const same = before.answers.find((a) => (a.endCut ? text.startsWith(a.text) : a.text === text));
  if (!same) return fit({ ...before, answers: [...before.answers, { goals: [goal], text, at }] });
  if (same.goals.some((g) => g.id === goal.id)) return before;
  const after = { ...before, answers: before.answers.map((a) => (a === same ? { ...a, goals: [...a.goals, goal] } : a)) };
  // Naming one more goal is not worth dropping an answer for.
  return after.answers.length > 1 && bytesOver(after) > 0 ? before : fit(after);
}

/** Puts the file back as it was, unless something else was added since. Never throws. */
export type UndoAnswer = () => void;

/** Adds the report one goal was proved by. Undefined when it holds nothing to keep; throws when it could not be written. */
export function addAnswer(
  abDir: string,
  projectId: string,
  taskId: string,
  a: { goal: { id: string; title: string }; report: string; at: number },
): UndoAnswer | undefined {
  const path = answerPath(abDir, projectId, taskId);
  const text = keptText(a.report);
  if (path === undefined || text === "") return undefined;
  const before = readFile(path);
  const after = JSON.stringify(withAnswer(parse(before), { id: a.goal.id, title: a.goal.title }, text, a.at));
  const write = (contents: string): void => atomicWriteFile(path, contents, { fileMode: 0o600 });
  write(after);
  return () => {
    try {
      if (readFile(path) !== after) return;
      if (before === undefined) rmSync(path, { force: true });
      else write(before);
    } catch {
      // An extra report in the file costs nothing, and the refusal being reported matters more.
    }
  };
}
