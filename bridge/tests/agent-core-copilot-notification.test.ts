// Copilot reports a prompt twice when its own terminal notifications are on:
// through our plugin's hook and as an escape sequence. Only a real core shows
// which of the two reaches the app.
import { test, expect, beforeEach, afterEach, spyOn, mock } from "bun:test";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join } from "node:path";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { SessionManager } from "../src/session-manager";

const realAbDir = process.env.ANTGRID_DIR;
const realPath = process.env.PATH;
const dirs: string[] = [];
let core: AgentCore | null = null;

function scratch(): string {
  const dir = mkdtempSync(join(tmpdir(), "antgrid-copilot-notify-"));
  dirs.push(dir);
  return dir;
}

beforeEach(() => {
  process.env.ANTGRID_DIR = scratch();
  const bin = scratch();
  const script = join(bin, "alerts.js");
  const alert = (body: string) => `\\x1b]777;notify;GitHub Copilot;${body}\\x07`;
  writeFileSync(script, `process.stdout.write("${alert("Needs permission: Run a shell command")}${alert("Needs information: Red or blue?")}${alert("Needs path access: read x")}${alert("Needs URL access: y")}${alert("Agent finished: done")}");
// B and W move the state line; the alert after it shows the bridge has read it.
process.stdin.setRawMode?.(true);
process.stdin.on("data", (d) => {
  const state = { B: "blocked:app=copilot:kind=permission", W: "working:app=copilot" }[String(d)];
  if (state) process.stdout.write("\\x1b]7501;state=" + state + "\\x07" + "${alert("Agent finished: ")}".replace("\\x07", state + "\\x07"));
});
setTimeout(() => {}, 20_000);
`);
  const windows = process.platform === "win32";
  const file = join(bin, windows ? "copilot.cmd" : "copilot");
  writeFileSync(file, windows ? `@"${process.execPath}" "${script}"\r\n` : `#!/bin/sh\nexec "${process.execPath}" "${script}"\n`);
  chmodSync(file, 0o755);
  process.env.PATH = `${bin}${delimiter}${realPath}`;
});

afterEach(async () => {
  mock.restore();
  try { await core?.shutdown(); } catch { /* teardown only */ }
  core = null;
  process.env.PATH = realPath;
  if (realAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = realAbDir;
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true, maxRetries: 20, retryDelay: 25 });
});

async function startSession() {
  const folder = scratch();
  writeFileSync(join(folder, "antgrid.yaml"), "name: copilot-notify\nagent:\n  tool: github-copilot\n");
  const replies: string[] = [];
  const turnEnds: string[] = [];
  core = await buildAgentCore({
    folder, mode: "local",
    onUserReply: (id) => replies.push(id),
    onHookTurnEnd: (id) => turnEnds.push(id),
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
  });
  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  core.attachTransport(bus);
  core.onHandshakeComplete();
  const waitFor = async (what: string, pred: () => boolean) => {
    const deadline = Date.now() + 15_000;
    while (!pred()) {
      if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`);
      await Bun.sleep(15);
    }
  };
  const bodies = () => sent.flatMap((m) => m.type === "terminal:notification" ? [m.body] : []);
  const result = (requestId: string) => sent.find((m) => m.type === "session:result" && m.requestId === requestId);
  await waitFor("the core", () => sent.some((m) => m.type === "agent:status"));
  bus.dispatchInbound(createMessage("session:create", { requestId: "c", name: "s", tool: "github-copilot" }), "control", "loopback");
  await waitFor("the session", () => result("c") !== undefined);
  const created = result("c");
  if (created?.type !== "session:result" || !created.session) throw new Error("session not created");
  bus.dispatchInbound(createMessage("session:start", { requestId: "s", sessionId: created.session.id }), "control", "loopback");
  // Written last, so everything before it has been handled.
  await waitFor("the last alert", () => bodies().some((body) => body?.startsWith("Agent finished")));
  const sessionId = created.session.id;
  const port = Number(readFileSync(join(process.env.ANTGRID_DIR!, "api.port"), "utf8").trim());
  const post = async (path: string, body: object) => (await fetch(`http://127.0.0.1:${port}${path}`, {
    method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ terminalId: sessionId, agent: "github-copilot", ...body }),
  })).json();
  const pushes = () => sent.flatMap((m) => m.type === "notification:push" && m.sessionId === sessionId ? [m.notificationType] : []);
  const type = (data: string) => bus.dispatchInbound(createMessage("terminal:input", { terminalId: sessionId, data }), "control", "loopback");
  /** Copilot's own state line, as it writes it with its alerts off too. */
  const reportState = async (key: "B" | "W") => {
    const state = key === "B" ? "blocked" : "working";
    const count = () => bodies().filter((body) => body?.startsWith(`Agent finished: ${state}`)).length;
    const before = count();
    type(key);
    await waitFor(`the ${state} state`, () => count() > before);
  };
  return { bodies, post, pushes, type, waitFor, sessionId, replies, turnEnds, reportState };
}

test("Copilot's own prompt alerts are dropped while our plugin reports prompts", async () => {
  expect((await startSession()).bodies()).toEqual(["Agent finished: done"]);
}, 30_000);

test("Copilot's own prompt alerts pass when our plugin could not be loaded", async () => {
  spyOn(SessionManager.prototype, "terminalObservation").mockReturnValue(undefined);
  expect((await startSession()).bodies()).toEqual([
    "Needs permission: Run a shell command", "Needs information: Red or blue?",
    "Needs path access: read x", "Needs URL access: y", "Agent finished: done",
  ]);
}, 30_000);

test("a prompt answered before its alert arrives raises none, and a later one does", async () => {
  spyOn(SessionManager.prototype, "acceptsHookRun").mockReturnValue(true);
  const { post, pushes, reportState } = await startSession();
  const raisedAt = Date.now() - 1_000;
  await reportState("B");
  await reportState("W");
  expect(await post("/notify", { type: "permission_request", message: "Run command: a", raisedAt })).toEqual({ ok: true, stale: true });
  expect(await post("/notify", { type: "permission_request", message: "Run command: b", raisedAt: Date.now() + 1 })).toEqual({ ok: true });
  // A clock in another unit is not taken for an old prompt.
  expect(await post("/notify", { type: "permission_request", message: "Run command: c", raisedAt: 1 })).toEqual({ ok: true });
  expect(pushes()).toEqual(["permission_request", "permission_request"]);
}, 30_000);

test("answering one of two Copilot prompts leaves the session waiting on the other", async () => {
  spyOn(SessionManager.prototype, "acceptsHookRun").mockReturnValue(true);
  const { post, pushes, type, sessionId, replies, turnEnds, reportState } = await startSession();
  const raisedAt = Date.now() - 1_000;
  await reportState("B");
  replies.length = 0;
  // An arrow key, then the answer to the first. Copilot still says it is blocked.
  type("\x1b[B");
  type("1");
  expect(await post("/notify", { type: "permission_request", message: "Path permission needed: x", raisedAt })).toEqual({ ok: true });
  expect(await post("/notify", { type: "permission_request", message: "Fetch URL: y", raisedAt: raisedAt + 3 })).toEqual({ ok: true });
  expect(pushes()).toEqual(["permission_request", "permission_request"]);
  // The main agent's turn can end while a background agent still asks.
  await post("/handler-event", { event: "turn_end", closesPrompts: true });
  expect({ replies, turnEnds }).toEqual({ replies: [], turnEnds: [sessionId] });
  await reportState("W");
  // Once by the state line. The key that moved the stand-in came while blocked.
  expect(replies).toEqual([sessionId]);
}, 30_000);

test("typing before a Copilot alert arrives does not drop it", async () => {
  spyOn(SessionManager.prototype, "acceptsHookRun").mockReturnValue(true);
  const { post, pushes, type, waitFor, replies } = await startSession();
  const raisedAt = Date.now() - 1_000;
  type("and then");
  await waitFor("the key press", () => replies.length > 0);
  expect(await post("/notify", { type: "permission_request", message: "Run command: a", raisedAt })).toEqual({ ok: true });
  expect(pushes()).toEqual(["permission_request"]);
}, 30_000);

test("the end of a Copilot turn clears a prompt nobody reported as answered", async () => {
  spyOn(SessionManager.prototype, "acceptsHookRun").mockReturnValue(true);
  const { post, sessionId, replies, turnEnds } = await startSession();
  await post("/handler-event", { event: "turn_end" });
  expect({ replies, turnEnds }).toEqual({ replies: [], turnEnds: [sessionId] });
  await post("/handler-event", { event: "turn_end", closesPrompts: true });
  expect({ replies, turnEnds }).toEqual({ replies: [sessionId], turnEnds: [sessionId, sessionId] });
}, 30_000);

test("a scheduled run that stops on a question reads as waiting for the user", async () => {
  spyOn(SessionManager.prototype, "acceptsHookRun").mockReturnValue(true);
  const observed = spyOn(SessionManager.prototype, "observeScheduledSession");
  const { post, sessionId } = await startSession();
  await post("/notify", { type: "question", message: "Information requested" });
  expect(observed.mock.calls.filter(([id, , state]) => id === sessionId && state === "needs-input")).toHaveLength(1);
}, 30_000);
