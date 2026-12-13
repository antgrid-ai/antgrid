import { afterAll, afterEach, expect, test } from "bun:test";
import { __setRootForTest } from "../../src/logger";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

const lines: string[] = [];
const capture = { write: (s: string): boolean => (lines.push(s), true) };
let rig: Rig;
afterEach(() => rig?.cleanup());
afterAll(() => __setRootForTest(process.stdout));

const SECRET = "GHJKLMNPQRSTVWXYZGHJKLMNPQRSTVWXYZ";
const WINDOW = 8;

test("nothing the user or the lead said reaches a log line, at any level", async () => {
  lines.length = 0;
  __setRootForTest(capture, "trace");
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: `fix the login bug ${SECRET}` } as never, LOCAL);
  const msgId = String(said.messageId);
  await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" } }],
    allowedCommands: [], plan: [{ goal: 0, text: "Fix it" }],
  });
  await rig.call(id, "bind_message", { userMessageId: msgId, taskId: "nope" });
  const all = lines.join("\n");
  expect(all).toContain('"component":"lead"');
  for (let i = 0; i + WINDOW <= SECRET.length; i++) {
    expect(all).not.toContain(SECRET.slice(i, i + WINDOW));
  }
});

function logged(msg: string): Record<string, unknown>[] {
  return lines
    .flatMap((chunk) => chunk.split("\n"))
    .filter((l) => l.startsWith("{"))
    .map((l) => JSON.parse(l) as Record<string, unknown>)
    .filter((o) => o.msg === msg);
}

test("every tool line carries tool, ok, ms and lockWaitMs, and a refusal adds its code", async () => {
  lines.length = 0;
  __setRootForTest(capture, "trace");
  rig = makeRig();
  const id = await openLeadRow(rig);
  await rig.call(id, "get_state", {});
  await rig.call(id, "bind_message", { userMessageId: "nope", taskId: "nope" });
  await rig.call(id, "no_such_tool", {});
  await rig.svc.tool({ terminalId: id, secret: "wrong" }, "get_state", {});

  const tools = logged("lead_tool");
  expect(tools.map((o) => o.tool)).toEqual(["get_state", "bind_message", "no_such_tool", "get_state"]);
  for (const o of tools) {
    expect(o.component).toBe("lead");
    expect(typeof o.tool).toBe("string");
    expect(typeof o.ok).toBe("boolean");
    expect(typeof o.ms).toBe("number");
    expect(typeof o.lockWaitMs).toBe("number");
    if (o.ok === true) expect(o).not.toHaveProperty("code");
    else expect(typeof o.code).toBe("string");
  }
  expect(tools.map((o) => o.ok)).toEqual([true, false, false, false]);
  expect(tools[3]!.code).toBe("NOT_THE_LEAD");
});

test("every request line carries action, ok, ms and lockWaitMs, and a refusal adds its code", async () => {
  lines.length = 0;
  __setRootForTest(capture, "trace");
  rig = makeRig();
  await openLeadRow(rig);
  await rig.svc.request({ kind: "say", text: "hello" } as never, LOCAL);
  await rig.svc.request({ kind: "open", tool: "claude-code" } as never, LOCAL).catch(() => undefined);

  const requests = logged("lead_request");
  expect(requests.map((o) => o.action)).toEqual(["open", "say", "open"]);
  for (const o of requests) {
    expect(o.component).toBe("lead");
    expect(typeof o.ok).toBe("boolean");
    expect(typeof o.ms).toBe("number");
    expect(typeof o.lockWaitMs).toBe("number");
    if (o.ok === true) expect(o).not.toHaveProperty("code");
  }
  expect(requests[2]).toMatchObject({ ok: false, code: "LEAD_ALREADY_OPEN" });
});
