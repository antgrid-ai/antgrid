import { authorizeInstruction, createAuthorization, type InstructionAuthorization } from "../safety/authorization";
import { authorizes, type LeadTask, type UserMessage } from "./contracts";

/** Rebuilt from the stored messages on every gate call and never persisted, so
 *  rebinding a message to another task revokes its lifts on the next call.
 *  Only text the user typed from a blank field may authorize anything. */
export function taskAuthorization(
  task: LeadTask,
  messages: readonly UserMessage[],
  projectPath: string,
): InstructionAuthorization {
  const auth = createAuthorization();
  for (const m of messages
    .filter((m) => m.taskId === task.id && authorizes(m))
    .sort((a, b) => a.at - b.at)) {
    authorizeInstruction(auth, m.text, projectPath);
  }
  return auth;
}
