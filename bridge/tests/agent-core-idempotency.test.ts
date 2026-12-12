// A session verb or commit retried with the requestId of an attempt whose
// answer was lost must not run twice: the retry gets the stored success back,
// addressed to the asker alone. Failures are never stored, so a retry of one
// runs again.
import { afterAll, afterEach, beforeEach, expect, mock, spyOn, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus, type Channel } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { SessionManager } from "../src/session-manager";
import { CheckoutRuntimeRegistry } from "../src/worktrees/checkout-runtime-registry";
import { setLogLevel } from "../src/logger";

setLogLevel("error");

let prevAbDir: string | undefined;
let abDir: string;
const folders: string[] = [];
let core: AgentCore | null = null;

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-idempotency-"));
  process.env.ANTGRID_DIR = abDir;
});

async function rmWithRetry(path: string): Promise<void> {
  for (let i = 0; i < 20; i++) {
    try { rmSync(path, { recursive: true, force: true }); return; }
    catch { await new Promise((r) => setTimeout(r, 25)); }
  }
}

afterEach(async () => {
  mock.restore();
  try { await core?.shutdown(); } catch {}
  core = null;
  await new Promise((r) => setTimeout(r, 50));
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  await rmWithRetry(abDir);
}, 30_000);

afterAll(async () => {
  while (folders.length) await rmWithRetry(folders.pop()!);
});

function tempFolder(): string {
  const f = mkdtempSync(join(tmpdir(), "antgrid-idempotency-proj-"));
  writeFileSync(join(f, "antgrid.yaml"), "name: test-idempotency\nagent:\n  tool: claude-code\n");
  folders.push(f);
  return f;
}

async function waitFor(pred: () => boolean, what: string, timeoutMs = 5000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (pred()) return;
    await new Promise((r) => setTimeout(r, 15));
  }
  throw new Error(`timed out waiting for ${what}`);
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** One relay peer's wire, with the project stream's per-peer filter: an
 *  untargeted publish reaches every peer, a targeted one only the peer named. */
function relayWire(peerId: string, received: AbMessage[]) {
  return {
    audience: "relay" as const,
    deliver: (msg: AbMessage, _channel: Channel, _signal?: AbortSignal, targetPeerId?: string) => {
      if (targetPeerId === undefined || targetPeerId === peerId) received.push(msg);
    },
  };
}

type SessionResult = Extract<AbMessage, { type: "session:result" }>;
type CommitResult = Extract<AbMessage, { type: "git:commit-result" }>;

function sessionResults(sent: AbMessage[], requestId: string): SessionResult[] {
  return sent.filter((m): m is SessionResult => m.type === "session:result" && m.requestId === requestId);
}

async function bootCore(folder = tempFolder(), handshake = true) {
  core = await buildAgentCore({
    folder,
    mode: "local",
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
  });
  const bus = new MessageBus();
  const all: AbMessage[] = [];
  const phoneA: AbMessage[] = [];
  const phoneB: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => all.push(m) });
  bus.subscribe(relayWire("phone-a", phoneA));
  bus.subscribe(relayWire("phone-b", phoneB));
  core.attachTransport(bus);
  if (handshake) {
    core.onHandshakeComplete();
    await waitFor(() => all.some((m) => m.type === "agent:status"), "agent:status");
  }
  return { bus, all, phoneA, phoneB };
}

test("a session:create retried with the same requestId creates once and replays to the retrying asker only", async () => {
  const { bus, phoneA, phoneB } = await bootCore();
  const create = spyOn(SessionManager.prototype, "create");

  bus.dispatchInbound(createMessage("session:create", { requestId: "rid-1", name: "once" }), "control", "relay", "phone-a");
  await waitFor(() => sessionResults(phoneA, "rid-1").length === 1, "the first result");
  const first = sessionResults(phoneA, "rid-1")[0]!;
  expect(first.ok).toBe(true);
  // The first answer is a broadcast, as before.
  expect(sessionResults(phoneB, "rid-1")).toHaveLength(1);

  bus.dispatchInbound(createMessage("session:create", { requestId: "rid-1", name: "once" }), "control", "relay", "phone-b");
  await waitFor(() => sessionResults(phoneB, "rid-1").length === 2, "the replayed result");
  expect(create).toHaveBeenCalledTimes(1);
  expect(sessionResults(phoneB, "rid-1")[1]).toEqual(first);
  await sleep(100);
  expect(sessionResults(phoneA, "rid-1")).toHaveLength(1);
});

test("a duplicate that arrives while the first attempt runs is dropped", async () => {
  const { bus, phoneA } = await bootCore();
  const original = SessionManager.prototype.create;
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  const create = spyOn(SessionManager.prototype, "create").mockImplementation(async function (this: SessionManager, ...args: Parameters<SessionManager["create"]>) {
    await gate;
    return original.apply(this, args);
  } as SessionManager["create"]);

  bus.dispatchInbound(createMessage("session:create", { requestId: "rid-2", name: "slow" }), "control", "relay", "phone-a");
  bus.dispatchInbound(createMessage("session:create", { requestId: "rid-2", name: "slow" }), "control", "relay", "phone-a");
  await sleep(50);
  release();
  await waitFor(() => sessionResults(phoneA, "rid-2").length >= 1, "the result");
  await sleep(150);
  expect(create).toHaveBeenCalledTimes(1);
  expect(sessionResults(phoneA, "rid-2")).toHaveLength(1);
  expect(sessionResults(phoneA, "rid-2")[0]!.ok).toBe(true);
});

test("a failed verb is not stored, so its retry runs again", async () => {
  const { bus, phoneA } = await bootCore();
  const original = SessionManager.prototype.create;
  let calls = 0;
  spyOn(SessionManager.prototype, "create").mockImplementation(function (this: SessionManager, ...args: Parameters<SessionManager["create"]>) {
    if (calls++ === 0) throw new Error("transient failure");
    return original.apply(this, args);
  } as SessionManager["create"]);

  bus.dispatchInbound(createMessage("session:create", { requestId: "rid-3" }), "control", "relay", "phone-a");
  await waitFor(() => sessionResults(phoneA, "rid-3").length === 1, "the failure");
  expect(sessionResults(phoneA, "rid-3")[0]).toMatchObject({ ok: false, error: "transient failure" });

  bus.dispatchInbound(createMessage("session:create", { requestId: "rid-3" }), "control", "relay", "phone-a");
  await waitFor(() => sessionResults(phoneA, "rid-3").length === 2, "the retry's result");
  expect(sessionResults(phoneA, "rid-3")[1]!.ok).toBe(true);
  expect(calls).toBe(2);
});

test("an 'agent not ready' reply is not stored", async () => {
  const { bus, phoneA } = await bootCore(tempFolder(), false);
  // The window this reply exists for: the terminal manager is up, the session
  // manager is not yet, because the main checkout is still being prepared.
  const original = CheckoutRuntimeRegistry.prototype.prepare;
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  const prepare = spyOn(CheckoutRuntimeRegistry.prototype, "prepare").mockImplementation(async function (this: unknown, ...args: unknown[]) {
    await gate;
    return (original as (...a: unknown[]) => unknown).apply(this, args);
  } as typeof original);
  core!.onHandshakeComplete();
  await waitFor(() => prepare.mock.calls.length > 0, "the checkout prepare");

  bus.dispatchInbound(createMessage("session:create", { requestId: "rid-4" }), "control", "relay", "phone-a");
  await waitFor(() => sessionResults(phoneA, "rid-4").length === 1, "the not-ready reply");
  expect(sessionResults(phoneA, "rid-4")[0]).toMatchObject({ ok: false, error: "agent not ready" });

  release();
  await prepare.mock.results[0]!.value;
  await sleep(50);
  bus.dispatchInbound(createMessage("session:create", { requestId: "rid-4" }), "control", "relay", "phone-a");
  await waitFor(() => sessionResults(phoneA, "rid-4").length === 2, "the retry's result");
  expect(sessionResults(phoneA, "rid-4")[1]!.ok).toBe(true);
});

test("the shared session arm replays a stored success too", async () => {
  const { bus, phoneA } = await bootCore();
  bus.dispatchInbound(createMessage("session:create", { requestId: "mk", name: "before" }), "control", "relay", "phone-a");
  await waitFor(() => sessionResults(phoneA, "mk").length === 1, "the create");
  const sessionId = sessionResults(phoneA, "mk")[0]!.session!.id;
  const rename = spyOn(SessionManager.prototype, "rename");

  const verb = () => createMessage("session:rename", { requestId: "rn", sessionId, name: "after" });
  bus.dispatchInbound(verb(), "control", "relay", "phone-a");
  await waitFor(() => sessionResults(phoneA, "rn").length === 1, "the rename");
  bus.dispatchInbound(verb(), "control", "relay", "phone-a");
  await waitFor(() => sessionResults(phoneA, "rn").length === 2, "the replayed rename");
  expect(rename).toHaveBeenCalledTimes(1);
  expect(sessionResults(phoneA, "rn")[1]).toEqual(sessionResults(phoneA, "rn")[0]!);
});

async function git(cwd: string, args: string[]): Promise<string> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const [code, out, err] = await Promise.all([proc.exited, new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
  if (code !== 0) throw new Error(err);
  return out.trim();
}

test("a git:commit retried with the same requestId commits once; a failed one runs again", async () => {
  const folder = tempFolder();
  await git(folder, ["init"]);
  await git(folder, ["config", "user.email", "test@antgrid.local"]);
  await git(folder, ["config", "user.name", "Antgrid Test"]);
  await git(folder, ["add", "antgrid.yaml"]);
  await git(folder, ["commit", "-m", "initial"]);
  const { bus, all } = await bootCore(folder);
  const commits = (requestId: string) =>
    all.filter((m): m is CommitResult => m.type === "git:commit-result" && m.requestId === requestId);
  const commit = (requestId: string) => bus.dispatchInbound(
    createMessage("git:commit", { projectId: core!.projectId, checkoutId: "main", message: "from the app", requestId }),
    "control",
    "loopback",
  );

  // Nothing staged: git refuses, and that failure must not be what a retry gets.
  commit("c-1");
  await waitFor(() => commits("c-1").length === 1, "the refused commit");
  expect(commits("c-1")[0]!.success).toBe(false);

  writeFileSync(join(folder, "change.txt"), "x\n");
  await git(folder, ["add", "change.txt"]);
  commit("c-1");
  await waitFor(() => commits("c-1").length === 2, "the retried commit");
  const done = commits("c-1")[1]!;
  expect(done.success).toBe(true);
  expect(done.checkoutId).toBe("main");

  // Without the stored answer this would fail with nothing to commit.
  commit("c-1");
  await waitFor(() => commits("c-1").length === 3, "the replayed commit");
  expect(commits("c-1")[2]).toEqual(done);
  expect(await git(folder, ["rev-list", "--count", "HEAD"])).toBe("2");
});
