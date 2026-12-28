import { afterEach, describe, expect, test } from "bun:test";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error!.code);
const say = async (text: string) => String((await rig.svc.request({ kind: "say", text } as never, LOCAL)).messageId);
const taskState = (id: string) => rig.svc.state().tasks.find((t) => t.id === id)?.state;

async function draft(leadId: string, msg: string, extra: Record<string, unknown> = {}) {
  const made = await rig.call(leadId, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msg],
    goals: [{ title: "Fix", quote: "fix the login bug", userMessageId: msg, proof: { kind: "report" }, expects: "the commit" }],
    ...extra,
  });
  return String((made as any).result.taskId);
}

describe("start_task starts a draft on the user's own words", () => {
  test("a plain draft the message asked for starts without the user pressing Start", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("please fix the login bug");
    const taskId = await draft(id, msg);
    expect(taskState(taskId)).toBe("draft");
    const r = await rig.call(id, "start_task", { taskId, userMessageId: msg, quote: "fix the login bug" });
    expect(code(r)).toBe("ok");
    expect(taskState(taskId)).not.toBe("draft");
    expect(code(await rig.call(id, "start_task", { taskId, userMessageId: msg, quote: "fix the login bug" }))).toBe("TASK_NOT_DRAFT");
  });

  test("words the message does not hold start nothing", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("please fix the login bug");
    const taskId = await draft(id, msg);
    const r = await rig.call(id, "start_task", { taskId, userMessageId: msg, quote: "start everything now" });
    expect(code(r)).toBe("MESSAGE_NOT_ASKING");
    expect(taskState(taskId)).toBe("draft");
  });

  test("a message the task was not made from does not start it", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("please fix the login bug");
    const taskId = await draft(id, msg);
    const other = await say("also tidy the footer");
    const r = await rig.call(id, "start_task", { taskId, userMessageId: other, quote: "tidy the footer" });
    expect(code(r)).toBe("MESSAGE_NOT_ASKING");
    expect(taskState(taskId)).toBe("draft");
  });

  test("a task in the user's own folder starts on the user's words like any other", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("please fix the login bug");
    const taskId = await draft(id, msg, { noBranch: true });
    expect(code(await rig.call(id, "start_task", { taskId, userMessageId: msg, quote: "words they never wrote" }))).toBe("MESSAGE_NOT_ASKING");
    expect(taskState(taskId)).toBe("draft");
    const r = await rig.call(id, "start_task", { taskId, userMessageId: msg, quote: "fix the login bug" });
    expect(r.ok).toBe(true);
    expect(taskState(taskId)).toBe("working");
  });
});
