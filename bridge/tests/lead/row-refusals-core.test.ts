import { afterEach, describe, expect, spyOn, test } from "bun:test";
import { HandlerEngine } from "../../src/handler/engine";
import { LeadRefusal } from "../../src/lead/contracts";
import type { AbMessage } from "../../src/protocol";
import { bootCore, createMessage, type CoreRig } from "./core-rig";

const ON = { ANTGRID_LEAD: "1" };
let rig: CoreRig | null = null;
afterEach(async () => {
  await rig?.cleanup();
  rig = null;
});

const errorsFor = (sent: AbMessage[], sessionId: string) =>
  sent.filter((m) => m.type === "agent:error" && m.sessionId === sessionId) as Array<Extract<AbMessage, { type: "agent:error" }>>;
const codeOf = (m: Extract<AbMessage, { type: "agent:error" }>) => (m.error.raw as { code?: string } | undefined)?.code;

describe("rows the lead owns, through a real core", () => {
  test("user prompt to a worker is allowed and notifies the lead", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    await rig.startChat("w1");
    const notified = spyOn(rig.core.lead!, "onUserPromptToWorker");
    rig.dispatch(createMessage("agent:prompt", { sessionId: "w1", requestId: "q1", text: "hello" }));
    expect(notified).toHaveBeenCalledWith("w1", "hello");
    expect(errorsFor(rig.sent, "w1")).toHaveLength(0);
  });

  test("a phone prompt to a worker is refused with LEAD_REMOTE_PROMPT", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }], remote: true });
    const notified = spyOn(rig.core.lead!, "onUserPromptToWorker");
    rig.dispatch(createMessage("agent:prompt", { sessionId: "w1", requestId: "q1", text: "hello" }), "relay", "phone1");
    const errors = errorsFor(rig.sent, "w1");
    expect(errors.map(codeOf)).toEqual(["LEAD_REMOTE_PROMPT"]);
    expect(notified).not.toHaveBeenCalled();
  });

  test("session:create with role in the frame creates an ordinary row", async () => {
    rig = await bootCore({ env: ON });
    rig.dispatch({ ...createMessage("session:create", { requestId: "c1", name: "plain" }), role: "lead", leadTaskId: "t1" } as AbMessage);
    await rig.waitFor(() => rig!.sent.some((m) => m.type === "session:result" && m.requestId === "c1"), "the create reply");
    const reply = rig.sent.find((m) => m.type === "session:result" && m.requestId === "c1");
    expect(reply).toMatchObject({ ok: true });
    const session = (reply as { session?: { role?: string; leadTaskId?: string } }).session;
    expect(session?.role).toBeUndefined();
    expect(session?.leadTaskId).toBeUndefined();
  });

  test("agent:prompt to the lead row answers LEAD_USE_SAY", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "l1", role: "lead" }] });
    rig.dispatch(createMessage("agent:prompt", { sessionId: "l1", requestId: "q1", text: "hi" }));
    expect(errorsFor(rig.sent, "l1").map(codeOf)).toEqual(["LEAD_USE_SAY"]);
  });

  test("a session verb on the lead row answers a session:result with its code", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "l1", role: "lead" }] });
    rig.dispatch(createMessage("session:stop", { requestId: "s1", sessionId: "l1" }));
    const reply = rig.sent.find((m) => m.type === "session:result" && m.requestId === "s1");
    expect(reply).toMatchObject({ ok: false, errorCode: "LEAD_ROW_LOCKED" });
  });

  test("a direct allow_always resolve on a worker is refused", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    spyOn(rig.core.lead!, "onWorkerPermissionRequest").mockReturnValue("held");
    chat.send(createMessage("agent:permission-request", {
      sessionId: "w1", permissionId: "p1", title: "Run it",
      options: [
        { optionId: "once", label: "Allow once", kind: "allow_once" },
        { optionId: "always", label: "Always", kind: "allow_always" },
      ],
    }));
    rig.dispatch(createMessage("agent:permission-resolve", { sessionId: "w1", permissionId: "p1", optionId: "always" }));
    expect(errorsFor(rig.sent, "w1").map(codeOf)).toEqual(["LEAD_WORKER_GATED"]);
    expect(chat.resolved).toEqual([]);
    rig.dispatch(createMessage("agent:permission-resolve", { sessionId: "w1", permissionId: "p1", optionId: "once" }));
    expect(chat.resolved).toEqual([["p1", "once"]]);
  });

  test("bus wake of a lead-owned row returns false", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }, { id: "p1" }] });
    expect(rig.core.startSession("w1")).toBe(false);
    expect(rig.core.startSession("p1")).toBe(true);
  });

  test("startSessionForBus on a lead row is SESSION_NOT_BUS_ELIGIBLE", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "l1", role: "lead" }, { id: "w1", leadTaskId: "t1" }] });
    expect(await rig.core.startSessionForBus("l1")).toEqual({ ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" });
    expect(await rig.core.startSessionForBus("w1")).toEqual({ ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" });
  });

  test("stopSessionForBus on a lead row or a worker is SESSION_NOT_BUS_ELIGIBLE and stops nothing", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "l1", role: "lead" }, { id: "w1", leadTaskId: "t1" }, { id: "p1" }] });
    await rig.startChat("w1");
    expect(await rig.core.stopSessionForBus("l1")).toEqual({ ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" });
    expect(await rig.core.stopSessionForBus("w1")).toEqual({ ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" });
    expect(rig.manager().get("w1")!.running).toBe(true);
    expect(await rig.core.stopSessionForBus("p1")).toEqual({ ok: true });
  });

  test("a worker with no recorded profile cannot be started or restarted, with the lead on", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1", unrecorded: true }] });
    expect(() => rig!.manager().start("w1")).toThrow(LeadRefusal);
    expect(rig.chats.has("w1")).toBe(false);
  });

  test("a worker with no recorded profile cannot be started with the lead off", async () => {
    rig = await bootCore({ env: {}, rows: [{ id: "w1", leadTaskId: "t1", unrecorded: true }] });
    expect(() => rig!.manager().start("w1")).toThrow(LeadRefusal);
    expect(rig.chats.has("w1")).toBe(false);
  });

  test("deleting a lead-made worker whose task is not closed is refused", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    expect(() => rig!.core.deleteSession("w1")).toThrow(LeadRefusal);
  });

  test("lead:request from a stale client generation is dropped", async () => {
    rig = await bootCore({ env: ON });
    let release!: () => void;
    const gate = new Promise<void>((r) => { release = r; });
    spyOn(rig.core.lead!, "request").mockImplementation(async () => { await gate; return { done: true }; });
    rig.dispatch(createMessage("lead:request", { requestId: "r1", action: { kind: "open", tool: "claude-code" } } as never));
    rig.core.noteClientGone("loopback");
    release();
    await new Promise((r) => setTimeout(r, 50));
    expect(rig.sent.some((m) => m.type === "lead:result")).toBe(false);
  });

  test("lead:request with a bad action answers INVALID_ARGUMENT", async () => {
    rig = await bootCore({ env: ON });
    rig.dispatch(createMessage("lead:request", { requestId: "r1", action: { kind: "no_such_action" } } as never));
    await rig.waitFor(() => rig!.sent.some((m) => m.type === "lead:result"), "a lead:result");
    expect(rig.sent.find((m) => m.type === "lead:result")).toMatchObject({
      requestId: "r1", ok: false, error: { code: "INVALID_ARGUMENT" },
    });
  });

  test("a refusal's detail reaches lead:result", async () => {
    rig = await bootCore({ env: ON });
    spyOn(rig.core.lead!, "request").mockRejectedValue(new LeadRefusal("ALREADY_ANSWERED", "done", { state: "allowed" }));
    rig.dispatch(createMessage("lead:request", { requestId: "r1", action: { kind: "open", tool: "claude-code" } } as never));
    await rig.waitFor(() => rig!.sent.some((m) => m.type === "lead:result"), "a lead:result");
    expect(rig.sent.find((m) => m.type === "lead:result")).toMatchObject({
      ok: false, error: { code: "ALREADY_ANSWERED", detail: { state: "allowed" } },
    });
  });

  test("a repeated requestId runs the action once", async () => {
    rig = await bootCore({ env: ON });
    const request = spyOn(rig.core.lead!, "request").mockResolvedValue({ opened: true });
    const frame = createMessage("lead:request", { requestId: "r1", action: { kind: "open", tool: "claude-code" } } as never);
    rig.dispatch(frame);
    rig.dispatch(frame);
    await rig.waitFor(() => rig!.sent.filter((m) => m.type === "lead:result").length === 2, "two replies");
    expect(request).toHaveBeenCalledTimes(1);
  });

  test("handler:configure arming a lead row or a lead-made worker is refused and nothing is armed", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "l1", role: "lead" }, { id: "w1", leadTaskId: "t1" }, { id: "p1" }] });
    const arm = spyOn(HandlerEngine.prototype, "arm");
    const disarm = spyOn(HandlerEngine.prototype, "disarm");
    for (const terminalId of ["l1", "w1"]) {
      rig.dispatch(createMessage("handler:configure", { terminalId, armed: true, goal: "do it" } as never));
    }
    expect(arm).not.toHaveBeenCalled();
    expect(disarm).not.toHaveBeenCalled();
    rig.dispatch(createMessage("handler:configure", { terminalId: "p1", armed: true, goal: "do it" } as never));
    expect(arm).toHaveBeenCalledTimes(1);
    arm.mockRestore();
    disarm.mockRestore();
  });

  test("handler:instruct naming a lead-made worker is refused", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }, { id: "p1" }] });
    const instruct = spyOn(HandlerEngine.prototype, "instruct").mockImplementation(() => null);
    rig.dispatch(createMessage("handler:instruct", { terminalId: "w1", text: "go" } as never));
    expect(instruct).not.toHaveBeenCalled();
    rig.dispatch(createMessage("handler:instruct", { terminalId: "p1", text: "go" } as never));
    expect(instruct).toHaveBeenCalledTimes(1);
    instruct.mockRestore();
  });
});
