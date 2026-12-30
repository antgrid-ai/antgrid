// The kept answers of earlier tasks (answers.ts), given to a new task's agent as
// one file in the folder it works in. The Lead's instruction carries what it judged
// relevant; the file is for what it left out.

import { placeHandoffFile, removeHandoff } from "../handoff/handoff-dir";
import { readAnswers } from "./answers";
import { LeadRefusal, type LeadAnswer } from "./contracts";

const FILE = "earlier-answers.md";

function section(a: LeadAnswer): string {
  return [
    `# ${a.goals.map((g) => g.title.replace(/\s+/g, " ")).join("; ")}`,
    ...(a.at !== undefined ? [`Reported ${new Date(a.at).toISOString().slice(0, 10)}.`] : []),
    a.text,
    ...(a.endCut ? ["[The end of this report was too long to keep.]"] : []),
  ].join("\n\n");
}

const answersOf = (abDir: string, projectId: string, taskId: string): readonly LeadAnswer[] =>
  readAnswers(abDir, projectId, taskId)?.answers ?? [];

/** Refused before anything starts, so that a wrong id is put right rather than an agent sent off without what it was meant to have. */
export function assertAnswersKept(abDir: string, projectId: string, taskIds: readonly string[]): void {
  const none = taskIds.filter((id) => answersOf(abDir, projectId, id).length === 0);
  if (none.length > 0) throw new LeadRefusal("UNKNOWN_TASK", `No report is kept for task ${none.join(", ")}. Name only tasks with a goal marked done on a report.`);
}

/** Returns the file's path inside `folder`, or undefined when nothing is kept any more. */
export async function placeEarlierAnswers(
  a: { abDir: string; projectId: string; taskId: string; folder: string },
  earlierTaskIds: readonly string[],
): Promise<string | undefined> {
  const answers = earlierTaskIds.flatMap((id) => answersOf(a.abDir, a.projectId, id));
  if (answers.length === 0) return undefined;
  return placeHandoffFile(a.folder, a.taskId, FILE, `${answers.map(section).join("\n\n")}\n`);
}

/** For the user's own folder: an agent's copy takes the file with it. Never throws. */
export const removeEarlierAnswers = (folder: string, taskId: string): Promise<void> => removeHandoff(undefined, folder, taskId);
