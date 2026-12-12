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
