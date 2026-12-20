import type { NotificationType } from "./protocol";
import type { ProgramStatus } from "./notification-scanner";

/** What an OSC 7501 report means to the work reduction. */
export type ProgramStatusSignal =
  | { kind: "turn-start" }
  /** The turn is over and the user should hear it (or needs to act). */
  | { kind: "notify"; notificationType: NotificationType; message: string }
  /** At the prompt: close a turn still open, quietly. */
  | { kind: "turn-end" }
  /** A block cleared; resume the turn only if something was pending. */
  | { kind: "answered" };

export function programStatusSignal(status: ProgramStatus): ProgramStatusSignal {
  switch (status.state) {
    case "working": return { kind: "turn-start" };
    case "done": return { kind: "notify", notificationType: "task_complete", message: status.msg ?? "Task complete" };
    case "idle": return { kind: "turn-end" };
    case "error": return { kind: "notify", notificationType: "error", message: status.msg ?? "Agent reported an error" };
    case "clear": return { kind: "answered" };
    case "blocked":
      if (status.kind === "question") return { kind: "notify", notificationType: "question", message: status.msg ?? "Agent has a question" };
      if (status.kind === "auth") return { kind: "notify", notificationType: "awaiting_input", message: status.msg ?? "Sign-in required" };
      return { kind: "notify", notificationType: "permission_request", message: status.msg ?? "Agent needs approval" };
  }
}
