import { COMMAND_MAX, LeadRefusal, type LeadApproval, type LeadTask, type WorkerPermissionInfo } from "./contracts";

// A prompt reaches the user exactly as the vendor raised it: the bridge
// neither answers it nor judges it, so the card carries no risk reading. The
// Lead's own request belongs to no task, hence the nullable one.
export function approvalForPrompt(
  task: LeadTask | null,
  goalId: string | undefined,
  sessionId: string,
  req: WorkerPermissionInfo,
  now: number,
  kind: "worker_prompt" | "lead_prompt" = "worker_prompt",
): LeadApproval {
  const shown = (req.command ?? req.title).trim() || "(no command)";
  const allowOnce = req.options.find((o) => o.kind === "allow_once");
  const reject = req.options.find((o) => o.kind === "reject");
  return {
    id: crypto.randomUUID(),
    taskId: task?.id ?? null,
    ...(goalId !== undefined ? { goalId } : {}),
    kind,
    command: shown.slice(0, COMMAND_MAX),
    hard: false,
    workerId: sessionId,
    ...(allowOnce && reject
      ? { permission: { permissionId: req.permissionId, allowOnceOptionId: allowOnce.optionId, rejectOptionId: reject.optionId } }
      : {}),
    createdAt: now,
    state: "open",
  };
}

export function answerWorkerPrompt(
  decision: "deny" | "approve_once",
  options: WorkerPermissionInfo["options"],
): { optionId: string } {
  // Never `allow_always`: that rule would live in the agent's own settings and outlive the task.
  const wanted = decision === "deny" ? "reject" : "allow_once";
  const option = options.find((o) => o.kind === wanted);
  if (!option) throw new LeadRefusal("INTERNAL", `The prompt has no ${wanted} option to answer with.`);
  return { optionId: option.optionId };
}
