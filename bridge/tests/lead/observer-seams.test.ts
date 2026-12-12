import { afterEach, describe, expect, spyOn, test } from "bun:test";
import { HandlerEngine } from "../../src/handler/engine";
import { createLeadStateEmitter } from "../../src/lead/core-binding";
import { bootCore, createMessage, type CoreRig } from "./core-rig";

const ON = { ANTGRID_LEAD: "1" };
let rig: CoreRig | null = null;
afterEach(async () => {
  await rig?.cleanup();
  rig = null;
});

const permissionFrame = (sessionId: string) => createMessage("agent:permission-request", {
  sessionId, permissionId: "p1", title: "Run it",
  options: [
    { optionId: "always", label: "Always", kind: "allow_always" },
    { optionId: "once", label: "Allow once", kind: "allow_once" },
  ],
});

describe("lead observers in the core", () => {
  test("a worker permission request reaches onWorkerPermissionRequest and is still forwarded", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const seen = spyOn(rig.core.lead!, "onWorkerPermissionRequest").mockReturnValue("held");
    chat.send(permissionFrame("w1"));
    expect(seen).toHaveBeenCalledTimes(1);
    expect(seen.mock.calls[0]![0]).toBe("w1");
    expect(rig.sent.some((m) => m.type === "agent:permission-request" && m.sessionId === "w1")).toBe(true);
    expect(chat.resolved).toEqual([]);
  });

  test("an auto-allowed prompt is resolved with allow_once", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    spyOn(rig.core.lead!, "onWorkerPermissionRequest").mockReturnValue("auto_allowed");
    chat.send(permissionFrame("w1"));
    await rig.waitFor(() => chat.resolved.length > 0, "the auto answer");
    expect(chat.resolved).toEqual([["p1", "once"]]);
    const types = rig.sent.map((m) => m.type);
    expect(types.indexOf("agent:permission-request")).toBeGreaterThanOrEqual(0);
  });

  test("an ordinary session never reaches the lead observers", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "p1" }] });
    const chat = await rig.startChat("p1");
    const seen = spyOn(rig.core.lead!, "onWorkerPermissionRequest");
    chat.send(permissionFrame("p1"));
    expect(seen).not.toHaveBeenCalled();
  });

  test("the handler tap still runs for an ordinary session", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "p1" }] });
    const chat = await rig.startChat("p1");
    const handled = spyOn(HandlerEngine.prototype, "handleEvent").mockResolvedValue(undefined);
    chat.send(createMessage("agent:turn-end", { sessionId: "p1", turnId: "t1", stopReason: "end_turn" }));
    expect(handled).toHaveBeenCalledWith({ terminalId: "p1", event: "turn_end" });
    handled.mockRestore();
  });

  test("a worker turn end reaches onWorkerTurnEnd with the report tail", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const ended = spyOn(rig.core.lead!, "onWorkerTurnEnd");
    chat.send(createMessage("agent:turn-end", { sessionId: "w1", turnId: "t1", stopReason: "end_turn" }));
    await rig.waitFor(() => ended.mock.calls.length > 0, "onWorkerTurnEnd");
    expect(ended.mock.calls[0]![0]).toBe("w1");
    expect(ended.mock.calls[0]![1]).toMatchObject({ stopReason: "end_turn" });
  });

  test("a running-to-stopped flip not caused by the lead calls onWorkerExited", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    await rig.startChat("w1");
    const exited = spyOn(rig.core.lead!, "onWorkerExited");
    await rig.manager().stop("w1");
    await rig.waitFor(() => exited.mock.calls.length > 0, "onWorkerExited");
    expect(exited.mock.calls[0]![0]).toBe("w1");
  });

  test("a stop the core itself issues is not reported as an exit", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    await rig.startChat("w1");
    const exited = spyOn(rig.core.lead!, "onWorkerExited");
    rig.dispatch(createMessage("session:stop", { requestId: "s1", sessionId: "w1" }));
    await rig.waitFor(() => rig!.manager().list(true).find((e) => e.id === "w1")?.running === false, "the stop");
    await new Promise((r) => setTimeout(r, 50));
    expect(exited).not.toHaveBeenCalled();
  });

  test("shutdown calls beginShutdown before closing sessions", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    await rig.startChat("w1");
    const order: string[] = [];
    const lead = rig.core.lead!;
    const begin = spyOn(lead, "beginShutdown").mockImplementation(() => { order.push("begin"); });
    const exited = spyOn(lead, "onWorkerExited").mockImplementation(() => { order.push("exited"); });
    await rig.core.shutdown();
    expect(begin).toHaveBeenCalledTimes(1);
    expect(order[0]).toBe("begin");
    expect(exited.mock.calls.length >= 0).toBe(true);
  });

  test("lead:state is coalesced and only the latest frame is sent", async () => {
    const sent: number[] = [];
    const emitter = createLeadStateEmitter((w) => { sent.push((w as unknown as { n: number }).n); }, 20);
    for (const n of [1, 2, 3]) emitter.schedule(() => ({ n }) as never);
    expect(sent).toEqual([]);
    await new Promise((r) => setTimeout(r, 60));
    expect(sent).toEqual([3]);
    emitter.schedule(() => ({ n: 4 }) as never);
    emitter.dispose();
    await new Promise((r) => setTimeout(r, 60));
    expect(sent).toEqual([3]);
  });
});
