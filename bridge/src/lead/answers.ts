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

interface Section {
  heading: string;
  body: string;
}

interface Answers {
  dropped: boolean;
  sections: Section[];
}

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

/** `titles` are the task's goal titles: a report can have headings of its own, and only these start a section. */
function parse(text: string, titles: readonly string[]): Answers {
  const known = new Set(titles.map(headingOf));
  const isOurs = (h: string): boolean => known.has(h) || h.split(TITLES).every((t) => known.has(t));
  const lines = text.split("\n");
  const found: { heading: string; lines: string[] }[] = [];
  lines.forEach((line, i) => {
    const heading = line.startsWith("## ") && lines[i + 1] === "" && (i === 0 || lines[i - 1] === "") ? line.slice(3) : undefined;
    if (heading !== undefined && (found.length === 0 || isOurs(heading))) found.push({ heading, lines: [] });
    else found.at(-1)?.lines.push(line);
  });
  return {
    dropped: text.startsWith(ANSWERS_DROPPED),
    sections: found.map((s) => ({ heading: s.heading, body: s.lines.join("\n").replace(/^\n+/, "").trimEnd() })),
  };
}

const render = (a: Answers): string =>
  `${[...(a.dropped ? [ANSWERS_DROPPED] : []), ...a.sections.map((s) => `## ${s.heading}\n\n${s.body}`)].join("\n\n")}\n`;

function cutBytes(text: string, max: number): string {
  const bytes = Buffer.from(text);
  if (bytes.length <= max) return text;
  let end = Math.max(max, 0);
  // Back to the start of a character, so none is cut in half.
  while (end > 0 && (bytes[end]! & 0xc0) === 0x80) end -= 1;
  return bytes.toString("utf8", 0, end).trimEnd();
}

const uncut = (body: string): string => (body.endsWith(CUT_END) ? body.slice(0, -CUT_END.length) : body);

const isSameReport = (body: string, report: string): boolean =>
  body === report || (body.endsWith(CUT_END) && report.startsWith(uncut(body)));

function fit(a: Answers): string {
  const size = (): number => Buffer.byteLength(render(a));
  while (size() >= ANSWER_FILE_MAX_BYTES && a.sections.length > 1) {
    a.sections.shift();
    a.dropped = true;
  }
  if (size() >= ANSWER_FILE_MAX_BYTES) {
    const only = a.sections[0]!;
    const body = uncut(only.body);
    only.body = "";
    only.body = cutBytes(body, ANSWER_FILE_MAX_BYTES - 1 - size() - Buffer.byteLength(CUT_END)) + CUT_END;
  }
  return render(a);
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
  const report = withoutClosingNow(a.report.replace(/\r\n?/g, "\n")).replace(/^(?:[^\S\n]*\n)+/, "").trimEnd();
  if (path === undefined || report.trim() === "") return undefined;
  const title = headingOf(a.title);
  const before = readAnswer(abDir, projectId, taskId);
  const answers = before === undefined ? { dropped: false, sections: [] } : parse(before, a.titles);
  const last = answers.sections.at(-1);
  if (last && isSameReport(last.body, report)) {
    if (!`${TITLES}${last.heading}${TITLES}`.includes(`${TITLES}${title}${TITLES}`)) last.heading += `${TITLES}${title}`;
  } else {
    answers.sections.push({ heading: title, body: report });
  }
  const after = fit(answers);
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
