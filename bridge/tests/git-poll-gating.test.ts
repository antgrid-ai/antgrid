// Background git runs only for a checkout some client shows. These tests drive
// clients that predate `client:view-state`: for them a `session:focus` is the
// declaration, so the focused session's checkout is the one that is visible.
import { afterEach, beforeEach, expect, test } from "bun:test";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage, type SessionEntry } from "../src/protocol";
import { CheckoutStore } from "../src/worktrees/checkout-store";
import { GitScheduler, normalizeRepoKey, type GitJobPriority } from "../src/git-scheduler";
import { setLogLevel } from "../src/logger";

setLogLevel("error");

/** Base poll period these tests run the core on. Windows below are written in
 *  base periods. Large enough that one read's git children settle well inside
 *  a tick on Windows, where each `git` costs two processes. */
const BASE_MS = 250;

/** Long enough for an armed poll to have run several times over (the ladder
 *  is one tick, then every three), so silence across it means "not armed"
 *  rather than "not yet due". */
const SILENCE_MS = BASE_MS * 10;

/** For "it arrives" waits, which claim nothing about timing: other suites
 *  spawning git on the same machine can hold a read up for seconds. */
const DELIVERY_MS = 10_000;

interface ReadRequest {
  path: string;
  priority: GitJobPriority;
}

let root: string;
let previousAbDir: string | undefined;
let core: AgentCore | null;
let scheduler: GitScheduler | null;

beforeEach(() => {
  previousAbDir = process.env.ANTGRID_DIR;
  root = mkdtempSync(join(tmpdir(), "antgrid-git-poll-"));
  process.env.ANTGRID_DIR = join(root, "state");
  writeFileSync(join(root, "antgrid.yaml"), "name: git-poll\nagent:\n  tool: claude-code\n");
  writeFileSync(join(root, "tracked.txt"), "one\n");
});

// 30s for the reason `agent-core-checkout-routing.test.ts` gives: `shutdown()`
// drains the in-flight `git` children still holding a checkout as their cwd,
// which is far outside Bun's 5s default hook budget.
afterEach(async () => {
  const dying = core;
  const sched = scheduler;
  const dir = root;
  const restore = previousAbDir;
  core = null;
  scheduler = null;
  if (restore === undefined) delete process.env.ANTGRID_DIR;
  else process.env.ANTGRID_DIR = restore;
  try {
    await dying?.shutdown();
  } finally {
    // Injected, so the core leaves it alone at shutdown.
    sched?.dispose();
    // Windows releases a dead `git` child's handles on the tree a beat after
    // the drain resolves, and rmSync meanwhile fails EBUSY.
    for (let i = 0; i < 20; i++) {
      try {
        rmSync(dir, { recursive: true, force: true });
        break;
      } catch {
        await sleep(50);
      }
    }
  }
}, 30_000);

async function git(args: string[], cwd = root): Promise<void> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "ignore", stderr: "pipe" });
  const code = await proc.exited;
  if (code !== 0) throw new Error(await new Response(proc.stderr).text());
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

async function waitFor(
  sent: AbMessage[],
  predicate: (message: AbMessage) => boolean,
  timeoutMs = 5000,
  from = 0,
): Promise<AbMessage> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const found = sent.slice(from).find(predicate);
    if (found) return found;
    await sleep(10);
  }
  throw new Error("timed out waiting for frame");
}

async function waitUntil(predicate: () => boolean, what: string, timeoutMs = 5000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await sleep(10);
  }
  throw new Error(`timed out waiting for ${what}`);
}

async function initRepo(): Promise<void> {
  await git(["init"]);
  await git(["config", "user.email", "test@antgrid.local"]);
  await git(["config", "user.name", "Antgrid Test"]);
  await git(["add", "."]);
  await git(["commit", "-m", "initial"]);
}

/** Boots a core on an injected scheduler whose every read request is logged.
 *  Every background read — edge, watcher event, poll — goes through
 *  `refresh`; only a user verb or the startup publish reads directly. So an
 *  empty log for a checkout is exactly "no background git for it". */
async function bootCore(): Promise<{ bus: MessageBus; sent: AbMessage[]; reads: ReadRequest[] }> {
  const reads: ReadRequest[] = [];
  const sched = new GitScheduler();
  const refresh = sched.refresh.bind(sched);
  sched.refresh = (key, priority, job) => {
    reads.push({ path: normalizeRepoKey(key), priority });
    return refresh(key, priority, job);
  };
  scheduler = sched;
  core = await buildAgentCore({
    folder: root,
    mode: "local",
    worktreeSessionsSupported: true,
    gitPollBaseMs: BASE_MS,
    gitScheduler: sched,
    identity: { deviceId: "agent", deviceName: "agent", createdAt: new Date().toISOString() },
  });
  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (message) => sent.push(message) });
  core.attachTransport(bus);
  core.onHandshakeComplete();
  await waitFor(sent, (message) => message.type === "agent:status", DELIVERY_MS);
  return { bus, sent, reads };
}

interface Isolated {
  session: SessionEntry;
  checkoutId: string;
  /** Normalized the way the read log records it. */
  key: string;
  path: string;
}

async function createIsolatedSession(
  bus: MessageBus,
  sent: AbMessage[],
  name = "Isolated",
): Promise<Isolated> {
  const requestId = crypto.randomUUID();
  bus.dispatchInbound(createMessage("session:create", {
    requestId, name, isolation: "worktree",
  }), "control", "loopback");
  const result = await waitFor(sent, (message) =>
    message.type === "session:result" && message.requestId === requestId,
  20_000);
  if (result.type !== "session:result" || !result.session) throw new Error("session missing");
  expect(result.ok).toBe(true);
  const session = result.session;
  const checkout = await new CheckoutStore(core!.abDir, core!.projectId).get(session.checkoutId);
  if (!checkout) throw new Error("checkout metadata missing");
  // The runtime's startup publish — its one read without anyone looking.
  // Waiting on it puts every later window after startup.
  await waitFor(sent, (m) => m.type === "git:status" && m.checkoutId === session.checkoutId, 10_000);
  return { session, checkoutId: session.checkoutId, key: normalizeRepoKey(checkout.path), path: checkout.path };
}

function focus(bus: MessageBus, sessionId: string): void {
  bus.dispatchInbound(createMessage("session:focus", { sessionId }), "control", "loopback");
}

function setPaused(bus: MessageBus, paused: boolean): void {
  bus.dispatchInbound(createMessage("client:focus-state", { paused }), "control", "loopback");
}

function readsOf(reads: ReadRequest[], key: string, from = 0, priority?: GitJobPriority): ReadRequest[] {
  return reads.slice(from).filter((r) => r.path === key && (priority === undefined || r.priority === priority));
}

/** Every `git:status` this checkout has pushed since `from`. */
function statusesFor(sent: AbMessage[], checkoutId: string, from: number): AbMessage[] {
  return sent.slice(from).filter((m) => m.type === "git:status" && m.checkoutId === checkoutId);
}

/** A `git:status` from [checkoutId] that reports [path] staged. */
const stagedIn = (m: AbMessage, checkoutId: string, path: string): boolean =>
  m.type === "git:status" && m.checkoutId === checkoutId
  && m.files.some((f) => f.path === path && f.staged);

test(
  "a checkout nobody focuses spends no git, and focusing it delivers what it withheld",
  async () => {
    await initRepo();
    const { bus, sent, reads } = await bootCore();
    const isolated = await createIsolatedSession(bus, sent);

    // A worktree write AND an index-only stage: between them both watchers
    // fire. Neither may buy a read while nothing is visible.
    const mark = sent.length;
    writeFileSync(join(isolated.path, "tracked.txt"), "two\n");
    writeFileSync(join(root, "main-only.txt"), "x\n");
    await git(["add", "tracked.txt"], isolated.path);
    await sleep(SILENCE_MS);

    // Not just this checkout: since boot, nothing at all has gone through the
    // scheduler — main and the isolated checkout were each read once, directly,
    // at startup, and never again.
    expect(reads).toEqual([]);
    expect(statusesFor(sent, isolated.checkoutId, mark)).toEqual([]);
    expect(statusesFor(sent, "main", mark)).toEqual([]);

    // Focus is the legacy client's declaration. The edge read is requested
    // synchronously inside the dispatch, so this is checked before any poll
    // tick could have produced one.
    const beforeFocus = reads.length;
    focus(bus, isolated.session.id);
    expect(readsOf(reads, isolated.key, beforeFocus, "edge").length).toBeGreaterThan(0);

    // What the hidden checkout withheld arrives on that read.
    const staged = await waitFor(sent, (m) =>
      stagedIn(m, isolated.checkoutId, "tracked.txt"),
    DELIVERY_MS, mark);
    expect(staged.type).toBe("git:status");

    // The focus also asks for a read of its own, so the edge above would hold
    // even if focusing changed nothing about visibility. The poll is armed only
    // by the checkout becoming visible.
    await waitUntil(
      () => readsOf(reads, isolated.key, beforeFocus, "poll").length > 0,
      "a poll read once the focus made the checkout visible",
      DELIVERY_MS,
    );
  },
  60_000,
);

test(
  "a legacy focus polls the focused session's checkout and nothing else, and moves with the focus",
  async () => {
    await initRepo();
    const { bus, sent, reads } = await bootCore();
    const a = await createIsolatedSession(bus, sent, "A");
    const b = await createIsolatedSession(bus, sent, "B");
    const mainKey = normalizeRepoKey(root);

    const focusedA = reads.length;
    focus(bus, a.session.id);
    await sleep(SILENCE_MS);
    // The backstop poll is armed for A alone.
    expect(readsOf(reads, a.key, focusedA, "poll").length).toBeGreaterThanOrEqual(2);
    expect(readsOf(reads, b.key, focusedA)).toEqual([]);
    expect(readsOf(reads, mainKey, focusedA)).toEqual([]);

    focus(bus, b.session.id);
    // A read A's poll requested just before the switch may still finish; the
    // window starts after it could have.
    await sleep(BASE_MS * 2);
    const settled = reads.length;
    await sleep(SILENCE_MS);
    expect(readsOf(reads, a.key, settled)).toEqual([]);
    expect(readsOf(reads, b.key, settled, "poll").length).toBeGreaterThanOrEqual(2);
    expect(readsOf(reads, mainKey, settled)).toEqual([]);
  },
  60_000,
);

test(
  "a background/foreground inside one connection stops the poll and restarts it",
  async () => {
    await initRepo();
    const { bus, sent, reads } = await bootCore();
    const isolated = await createIsolatedSession(bus, sent);

    focus(bus, isolated.session.id);
    await waitUntil(
      () => readsOf(reads, isolated.key, 0, "poll").length > 0,
      "a poll read while focused",
      DELIVERY_MS,
    );

    // The ONLY frame a background/foreground inside one live connection
    // sends: `resyncFocus` rides a stream re-establish, so no `session:focus`
    // follows the resume.
    setPaused(bus, true);
    await sleep(BASE_MS * 2);
    const paused = reads.length;
    const mark = sent.length;
    writeFileSync(join(isolated.path, "tracked.txt"), "two\n");
    await git(["add", "tracked.txt"], isolated.path);
    await sleep(SILENCE_MS);
    expect(readsOf(reads, isolated.key, paused)).toEqual([]);
    expect(statusesFor(sent, isolated.checkoutId, mark)).toEqual([]);

    // The resume edge alone must put the focus back: an edge read for what
    // moved while paused, then the poll again.
    const resumed = reads.length;
    setPaused(bus, false);
    expect(readsOf(reads, isolated.key, resumed, "edge").length).toBeGreaterThan(0);
    await waitFor(sent, (m) =>
      stagedIn(m, isolated.checkoutId, "tracked.txt"),
    DELIVERY_MS, mark);
    await waitUntil(
      () => readsOf(reads, isolated.key, resumed, "poll").length > 0,
      "a poll read after resume",
      DELIVERY_MS,
    );
  },
  60_000,
);

test("focusing a session whose checkout is gone refreshes nothing for it", async () => {
  await initRepo();
  const { bus, sent, reads } = await bootCore();
  const isolated = await createIsolatedSession(bus, sent);
  const mainKey = normalizeRepoKey(root);

  const requestId = crypto.randomUUID();
  bus.dispatchInbound(createMessage("session:delete", {
    requestId, sessionId: isolated.session.id,
  }), "control", "loopback");
  const deleted = await waitFor(sent, (m) =>
    m.type === "session:result" && m.requestId === requestId, 20_000,
  );
  expect(deleted).toMatchObject({ type: "session:result", ok: true });

  const mark = sent.length;
  const before = reads.length;
  focus(bus, isolated.session.id);
  // A focused session the manager cannot resolve pins `main`. Asserted so the
  // silence below is about the gone checkout, not a focus that reached nothing.
  expect(readsOf(reads, mainKey, before, "edge").length).toBeGreaterThan(0);
  // That edge is the focus's own request. Main's poll is what says the
  // visibility itself landed on `main` rather than nowhere.
  await waitUntil(
    () => readsOf(reads, mainKey, before, "poll").length > 0,
    "a poll read of main once the focus pinned it",
    DELIVERY_MS,
  );
  await sleep(BASE_MS * 4);
  expect(readsOf(reads, isolated.key, before)).toEqual([]);
  expect(statusesFor(sent, isolated.checkoutId, mark)).toEqual([]);

  // The invariant with teeth on Windows: a `git` child cwd'd inside the
  // checkout is a sharing violation, and the worktree it strands is one no
  // later delete can remove.
  expect(existsSync(isolated.path)).toBe(false);
}, 60_000);
