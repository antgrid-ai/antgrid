import { afterEach, describe, expect, spyOn, test } from "bun:test";
import { LeadRefusal } from "../../src/lead/contracts";
import type { AbMessage } from "../../src/protocol";
import { bootCore, createMessage, type CoreRig } from "./core-rig";
import { goal, store } from "./wire-fixtures";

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
    rig.dispatch(createMessage("agent:prompt", { sessionId: "w1", requestId: "q1", text: "hello", commandId: "review" } as never));
    expect(notified).toHaveBeenCalledWith("w1", "hello", "review");
    expect(errorsFor(rig.sent, "w1")).toHaveLength(0);
  });

  test("a phone prompt to a worker reaches the agent and notifies the lead", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }], remote: true });
    const chat = await rig.startChat("w1");
    const notified = spyOn(rig.core.lead!, "onUserPromptToWorker");
    rig.dispatch(createMessage("agent:prompt", { sessionId: "w1", requestId: "q1", text: "hello", commandId: "review" } as never), "relay", "phone1");
    expect(notified).toHaveBeenCalledWith("w1", "hello", "review");
    await rig.waitFor(() => chat.prompts.length === 1, "the prompt to reach the agent");
    expect(errorsFor(rig.sent, "w1")).toHaveLength(0);
  });

  test("a phone prompt is dropped while remote access is off", async () => {
    let remoteAccess = true;
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }], remote: true, remoteAccessEnabled: () => remoteAccess });
    const chat = await rig.startChat("w1");
    const notified = spyOn(rig.core.lead!, "onUserPromptToWorker");
    // A core that never faced the relay answers to no switch.
    rig.core.setPeerSessionProvider((peerId) => ({ peerId, peerPubkey: "pub-app" }));
    remoteAccess = false;
    rig.dispatch(createMessage("agent:prompt", { sessionId: "w1", requestId: "q1", text: "hello" }), "relay", "phone1");
    await new Promise((r) => setTimeout(r, 50));
    expect(notified).not.toHaveBeenCalled();
    expect(chat.prompts).toEqual([]);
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

  test("a session handed over to the lead refuses what the lead owns, and nothing once a phone took it back", async () => {
    rig = await bootCore({
      env: ON, remote: true,
      rows: [{ id: "l1", role: "lead" }, { id: "u1", leadTaskId: "t1", leadHandedOver: true, agentSessionId: "c1" }],
      seedStore: (s) => {
        s.lead = { ...store().lead!, sessionId: "l1" };
        s.tasks[0]!.goals = [goal({ state: "active" }) as never];
      },
    });
    await rig.core.lead!.start();
    rig.core.setPeerSessionProvider((peerId) => ({ peerId, peerPubkey: "pub-app" }));
    const { dispatch, sent, waitFor } = rig;
    const answered = async (requestId: string, message: AbMessage): Promise<Extract<AbMessage, { type: "session:result" }>> => {
      dispatch(message);
      const find = () => sent.find((m) => m.type === "session:result" && m.requestId === requestId);
      await waitFor(() => find() !== undefined, requestId);
      return find() as Extract<AbMessage, { type: "session:result" }>;
    };
    const verbs = (n: string): Array<[string, AbMessage]> => [
      ["set-mode", createMessage("session:set-mode", { requestId: `set-mode${n}`, sessionId: "u1", mode: "chat" })],
      ["start", createMessage("session:start", { requestId: `start${n}`, sessionId: "u1" })],
      ["fork", createMessage("session:fork", { requestId: `fork${n}`, sourceSessionId: "u1", workspace: "current" })],
      ["delete", createMessage("session:delete", { requestId: `delete${n}`, sessionId: "u1" })],
    ];
    for (const [verb, message] of verbs("1")) expect((await answered(`${verb}1`, message)).errorCode).toBe("LEAD_WORKER_GATED");
    expect(rig.manager().get("u1")).toMatchObject({ running: true, leadTaskId: "t1" });

    dispatch(createMessage("lead:request", { requestId: "back", action: { kind: "take_back", sessionId: "u1" } }), "relay", "phone1");
    await waitFor(() => sent.some((m) => m.type === "lead:result" && m.requestId === "back"), "the session to come back");
    expect(sent.find((m) => m.type === "lead:result" && m.requestId === "back")).toMatchObject({ ok: true, result: { restarted: true } });
    for (const [verb, message] of verbs("2")) expect((await answered(`${verb}2`, message)).errorCode).not.toBe("LEAD_WORKER_GATED");
    expect(rig.manager().get("u1")).toBeUndefined();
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
});
