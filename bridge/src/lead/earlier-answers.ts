// The kept answers of earlier tasks (answers.ts), given to a new task's agent as
// one file in the folder it works in. The Lead's instruction carries what it judged
// relevant; the file is for what it left out.

import { placeHandoffFile, removeHandoff } from "../handoff/handoff-dir";
import { readAnswers } from "./answers";
import { LeadRefusal, type LeadAnswer, type LeadAnswers } from "./contracts";

const FILE = "earlier-answers.md";

function section(a: LeadAnswer): string {
  return [
    `# ${a.goals.map((g) => g.title.replace(/\s+/g, " ")).join("; ")}`,
    ...(a.at !== undefined ? [`Reported ${new Date(a.at).toISOString().slice(0, 10)}.`] : []),
    a.text,
    ...(a.endCut ? ["[The end of this report was too long to keep.]"] : []),
  ].join("\n\n");
}

/** Undefined when the file is there but cannot be read. */
function readKept(abDir: string, projectId: string, taskId: string): LeadAnswers | undefined {
  try {
    return readAnswers(abDir, projectId, taskId) ?? { answers: [] };
  } catch {
    return undefined;
  }
}

/** Refused before anything starts, so that a wrong id is put right rather than an agent sent off without what it was meant to have. */
export function assertAnswersKept(abDir: string, projectId: string, taskIds: readonly string[]): void {
  // A report that cannot be read just now is no wrong id: the start goes on and says what is missing.
  const none = taskIds.filter((id) => readKept(abDir, projectId, id)?.answers.length === 0);
  if (none.length > 0) throw new LeadRefusal("UNKNOWN_TASK", `No report is kept for task ${none.join(", ")}. Name only tasks with a goal marked done on a report.`);
}

/** `file` is the path inside `folder`; `missing` are the tasks whose reports are not in it. */
export async function placeEarlierAnswers(
  a: { abDir: string; projectId: string; taskId: string; folder: string },
  earlierTaskIds: readonly string[],
): Promise<{ file?: string; missing: string[] }> {
  const missing: string[] = [];
  const parts: string[] = [];
  for (const id of earlierTaskIds) {
    const kept = readKept(a.abDir, a.projectId, id);
    if (!kept || kept.answers.length === 0) {
      missing.push(id);
      continue;
    }
    if (kept.olderDropped) parts.push("[Older reports of the task below were too long to keep.]");
    parts.push(...kept.answers.map(section));
  }
  if (parts.length === 0) return { missing };
  return { file: await placeHandoffFile(a.folder, a.taskId, FILE, `${parts.join("\n\n")}\n`), missing };
}

/** For the user's own folder: an agent's copy takes the file with it. Never throws. */
export const removeEarlierAnswers = (folder: string, taskId: string): Promise<void> => removeHandoff(undefined, folder, taskId);
