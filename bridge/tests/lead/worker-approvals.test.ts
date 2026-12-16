import { describe, expect, test } from "bun:test";
import { LeadRefusal, LeadTaskSchema, type LeadTask, type WorkerPermissionInfo } from "../../src/lead/contracts";
import { answerWorkerPrompt, approvalForPrompt } from "../../src/lead/worker-approvals";

function task(): LeadTask {
  return LeadTaskSchema.parse({
    id: "t1", title: "T", short: "T", slug: "t", areas: [], state: "working", order: 0, createdAt: 1,
    firstMessageId: "m1", goals: [], allowedCommands: [], approvedCommands: [],
    stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
    history: [], safeguards: [],
  });
}

const OPTIONS: WorkerPermissionInfo["options"] = [
  { optionId: "always", label: "Always", kind: "allow_always" },
  { optionId: "once", label: "Once", kind: "allow_once" },
  { optionId: "no", label: "No", kind: "reject" },
];
const req = (over: Partial<WorkerPermissionInfo> = {}): WorkerPermissionInfo => ({
  permissionId: "p1", title: "Run a command", command: "bun test", options: OPTIONS, ...over,
});

describe("worker prompt cards", () => {
  test("allow_always is never selected", () => {
    for (const decision of ["deny", "approve_once"] as const) {
      expect(answerWorkerPrompt(decision, OPTIONS).optionId).not.toBe("always");
    }
    const onlyAlways = [{ optionId: "always", label: "", kind: "allow_always" as const }];
    expect(() => answerWorkerPrompt("approve_once", onlyAlways)).toThrow(LeadRefusal);
    expect(() => answerWorkerPrompt("deny", onlyAlways)).toThrow(LeadRefusal);
  });

  test("a prompt becomes an open worker_prompt approval showing the request as raised", () => {
    const a = approvalForPrompt(task(), "g1", "w1", req({ command: "make lint" }), 5);
    expect(a).toMatchObject({
      kind: "worker_prompt", taskId: "t1", goalId: "g1", workerId: "w1", command: "make lint",
      hard: false, state: "open", createdAt: 5,
      permission: { permissionId: "p1", allowOnceOptionId: "once", rejectOptionId: "no" },
    });
  });

  test("the Lead's own request is a taskless lead_prompt", () => {
    const a = approvalForPrompt(null, undefined, "L1", req({ command: "git log" }), 5, "lead_prompt");
    expect(a).toMatchObject({
      kind: "lead_prompt", taskId: null, workerId: "L1", command: "git log", state: "open",
      permission: { permissionId: "p1", allowOnceOptionId: "once", rejectOptionId: "no" },
    });
    expect(a.goalId).toBeUndefined();
  });

  test("a prompt with no allow_once option carries no answer ids", () => {
    const a = approvalForPrompt(null, undefined, "L1", req({ options: [{ optionId: "no", label: "No", kind: "reject" }] }), 5, "lead_prompt");
    expect(a.permission).toBeUndefined();
  });

  test("a destructive-looking command is not judged", () => {
    const a = approvalForPrompt(task(), "g1", "w1", req({ command: "mkfs.ext4 /dev/sda1" }), 5);
    expect(a.hard).toBe(false);
    expect(a.risk).toBeUndefined();
  });

  test("a prompt without a command shows its title", () => {
    const a = approvalForPrompt(task(), undefined, "w1", req({ command: undefined, title: "Edit src/a.ts" }), 5);
    expect(a.command).toBe("Edit src/a.ts");
    expect(a.goalId).toBeUndefined();
  });

  test("approve_once and deny choose their own option", () => {
    expect(answerWorkerPrompt("approve_once", OPTIONS)).toEqual({ optionId: "once" });
    expect(answerWorkerPrompt("deny", OPTIONS)).toEqual({ optionId: "no" });
  });
});
