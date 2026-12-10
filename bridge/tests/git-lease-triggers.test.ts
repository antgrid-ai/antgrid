// What makes a visible checkout read besides its watchers and poll — an agent's
// turn ending, a terminal exiting, a fetch landing for its repository — and
// what the core asks the host's GitScheduler to fetch. Background git is
// observed through an injected scheduler: its `refresh` is wrapped to log every
// edge, event and poll read, its `requestFetch` to log what the core asks for,
// and its `runFetch` is a fake, so no fetch ever reaches a network or writes
// `FETCH_HEAD` (which the git-dir watcher would report on its own).
import { afterEach, beforeEach, expect, spyOn, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { tmpdir } from "node:os";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { CheckoutStore } from "../src/worktrees/checkout-store";
import {
  GitScheduler,
  normalizeRepoKey,
  type FetchRequest,
  type GitJobPriority,
  type GitSchedulerOptions,
} from "../src/git-scheduler";
import { GitDirWatcher } from "../src/git-dir-watcher";
import type { FetchRunOptions, FetchRunResult } from "../src/git-fetch";
import { StructuredAgentManager } from "../src/structured/structured-manager";
import { setLogLevel } from "../src/logger";

setLogLevel("error");

/** Base poll period for tests that want the poll live. */
const BASE_MS = 250;

/** Poll period for tests where the poll must never be what delivers: a read
 *  then has to come from the trigger under test, and the lease edge's age test
 *  always reads the last read as fresh. */
const NO_POLL_MS = 120_000;

/** Lets in-flight reads and their watcher echoes finish before a window. */
const SETTLE_MS = 600;

/** For "it arrives" waits, which claim nothing about timing: other suites
 *  spawning git on the same machine can hold a read up for seconds. */
const DELIVERY_MS = 10_000;

type Client = { source: "loopback" } | { source: "relay"; peerId: string };
const LOOPBACK: Client = { source: "loopback" };
const phone = (peerId: string): Client => ({ source: "relay", peerId });

const FETCH_OK: FetchRunResult = { ok: true, exitCode: 0, killed: null, stderr: "", failureKind: null };

interface ReadRequest {
  key: string;
  priority: GitJobPriority;
}

let root: string;
let repo: string;
let stateDir: string;
let previousAbDir: string | undefined;
let core: AgentCore | null;
let scheduler: GitScheduler | null;
const restores: Array<() => void> = [];

beforeEach(() => {
  previousAbDir = process.env.ANTGRID_DIR;
  root = mkdtempSync(join(tmpdir(), "antgrid-lease-triggers-"));
  // State lives beside the repository, not in it: its writes would otherwise
  // be worktree changes of the checkout under test.
  repo = join(root, "repo");
  stateDir = join(root, "state");
  mkdirSync(repo);
  process.env.ANTGRID_DIR = stateDir;
  writeFileSync(join(repo, "antgrid.yaml"), "name: lease-triggers\nagent:\n  tool: claude-code\n");
  writeFileSync(join(repo, "tracked.txt"), "one\n");
});

// `shutdown()` drains in-flight `git` children, far outside Bun's 5s default
// hook budget on Windows.
afterEach(async () => {
  const dying = core;
  const sched = scheduler;
  const dir = root;
  core = null;
  scheduler = null;
  while (restores.length) restores.pop()!();
  if (previousAbDir === undefined) delete process.env.ANTGRID_DIR;
  else process.env.ANTGRID_DIR = previousAbDir;
  try {
    await dying?.shutdown();
  } finally {
    // Injected, so the core leaves it alone at shutdown.
    sched?.dispose();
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

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

async function git(args: string[], cwd = repo): Promise<void> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "ignore", stderr: "pipe" });
  const code = await proc.exited;
  if (code !== 0) throw new Error(`git ${args.join(" ")}: ${await new Response(proc.stderr).text()}`);
}

async function gitOut(args: string[], cwd = repo): Promise<string> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const out = await new Response(proc.stdout).text();
  if ((await proc.exited) !== 0) throw new Error(await new Response(proc.stderr).text());
  return out.trim();
}

async function initRepo(): Promise<void> {
  await git(["init"]);
  await git(["config", "user.email", "test@antgrid.local"]);
  await git(["config", "user.name", "Antgrid Test"]);
  await git(["add", "."]);
  await git(["commit", "-m", "initial"]);
}

/** Puts main on `trunk`, tracking a local bare `origin`. */
async function initTrackedRepo(): Promise<void> {
  const origin = join(root, "origin.git");
  mkdirSync(origin);
  await git(["init", "--bare"], origin);
  await initRepo();
  await git(["branch", "-M", "trunk"]);
  await git(["remote", "add", "origin", origin]);
  await git(["push", "-u", "origin", "trunk"]);
}

/** The repository's common dir, resolved the way git reports it. */
async function commonDirOf(cwd = repo): Promise<string> {
  return resolve(cwd, await gitOut(["rev-parse", "--git-common-dir"], cwd));
}

async function waitUntil(predicate: () => boolean, what: string, timeoutMs = DELIVERY_MS): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await sleep(10);
  }
  throw new Error(`timed out waiting for ${what}`);
}

interface Booted {
  bus: MessageBus;
  sent: AbMessage[];
  reads: ReadRequest[];
  /** Every fetch the core asked the scheduler for, due or not. */
  fetchRequests: FetchRequest[];
  /** Every fetch the scheduler actually ran. */
  fetchRuns: FetchRunOptions[];
  sched: GitScheduler;
  mainKey: string;
}

async function bootCore(opts: {
  pollMs?: number;
  fetchMs?: number;
  /** The fake fetch; answers success at once unless given. */
  runFetch?: (o: FetchRunOptions) => Promise<FetchRunResult>;
  /** Frames the app sends before the core has started its runtimes. */
  beforeHandshake?: (bus: MessageBus) => void;
} = {}): Promise<Booted> {
  const reads: ReadRequest[] = [];
  const fetchRequests: FetchRequest[] = [];
  const fetchRuns: FetchRunOptions[] = [];
  const schedOpts: GitSchedulerOptions = {
    runFetch: async (o) => {
      fetchRuns.push(o);
      return opts.runFetch ? opts.runFetch(o) : FETCH_OK;
    },
  };
  if (opts.fetchMs !== undefined) schedOpts.fetchIntervalMs = opts.fetchMs;
  const sched = new GitScheduler(schedOpts);
  const refresh = sched.refresh.bind(sched);
  sched.refresh = (key, priority, job) => {
    reads.push({ key: normalizeRepoKey(key), priority });
    return refresh(key, priority, job);
  };
  const requestFetch = sched.requestFetch.bind(sched);
  sched.requestFetch = (req, o) => {
    fetchRequests.push(req);
    return requestFetch(req, o);
  };
  scheduler = sched;
  core = await buildAgentCore({
    folder: repo,
    mode: "local",
    worktreeSessionsSupported: true,
    gitPollBaseMs: opts.pollMs ?? BASE_MS,
    ...(opts.fetchMs !== undefined ? { gitFetchPeriodMs: opts.fetchMs } : {}),
    gitScheduler: sched,
    identity: { deviceId: "agent", deviceName: "agent", createdAt: new Date().toISOString() },
  });
  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (message) => sent.push(message) });
  core.attachTransport(bus);
  opts.beforeHandshake?.(bus);
  core.onHandshakeComplete();
  // The startup publish; waiting on its sync half (sent last) puts every
  // later window after it.
  const head = await gitOut(["rev-parse", "HEAD"]);
  await waitUntil(
    () => sent.some((m) => m.type === "git:sync-state" && m.checkoutId === "main" && m.head === head),
    "the startup git:sync-state",
  );
  return { bus, sent, reads, fetchRequests, fetchRuns, sched, mainKey: normalizeRepoKey(repo) };
}

function send(bus: MessageBus, msg: AbMessage, client: Client = LOOPBACK): void {
  bus.dispatchInbound(msg, "control", client.source, client.source === "relay" ? client.peerId : undefined);
}

function lease(bus: MessageBus, checkoutId: string | null, gitTab = false, client: Client = LOOPBACK): void {
  send(bus, createMessage("client:view-state", { checkoutId, gitTab }), client);
}

function readsOf(reads: ReadRequest[], key: string, from = 0, priority?: GitJobPriority): ReadRequest[] {
  return reads.slice(from).filter((r) => r.key === key && (priority === undefined || r.priority === priority));
}

function lastSync(sent: AbMessage[], checkoutId: string) {
  for (let i = sent.length - 1; i >= 0; i--) {
    const m = sent[i]!;
    if (m.type === "git:sync-state" && m.checkoutId === checkoutId) return m;
  }
  return undefined;
}

/** Waits out in-flight reads, then fails if [key] is read inside a quiet
 *  window — so a read after the trigger that follows is the trigger's. */
async function expectQuiet(reads: ReadRequest[], key: string): Promise<void> {
  await sleep(SETTLE_MS);
  const mark = reads.length;
  await sleep(SETTLE_MS);
  expect(readsOf(reads, key, mark)).toEqual([]);
}

interface Isolated {
  sessionId: string;
  checkoutId: string;
  key: string;
  path: string;
}

async function createIsolatedSession(
  bus: MessageBus,
  sent: AbMessage[],
  mode: "terminal" | "chat" = "terminal",
): Promise<Isolated> {
  const requestId = crypto.randomUUID();
  send(bus, createMessage("session:create", { requestId, name: "Isolated", isolation: "worktree", mode }));
  await waitUntil(
    () => sent.some((m) => m.type === "session:result" && m.requestId === requestId),
    "the session:create result",
    20_000,
  );
  const result = sent.find((m) => m.type === "session:result" && m.requestId === requestId);
  if (result?.type !== "session:result" || !result.ok || !result.session) {
    throw new Error(`session:create failed: ${JSON.stringify(result)}`);
  }
  const checkoutId = result.session.checkoutId;
  const checkout = await new CheckoutStore(core!.abDir, core!.projectId).get(checkoutId);
  if (!checkout) throw new Error("checkout metadata missing");
  await waitUntil(
    () => sent.some((m) => m.type === "git:sync-state" && m.checkoutId === checkoutId),
    "the isolated checkout's startup git:sync-state",
  );
  return { sessionId: result.session.id, checkoutId, key: normalizeRepoKey(checkout.path), path: checkout.path };
}

test("a chat turn end, a hook turn_interrupted and a terminal exit each read the isolated checkout they belong to", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore({ pollMs: NO_POLL_MS });
  const iso = await createIsolatedSession(bus, sent, "chat");

  // Admits a real run on the chat slot without a provider backend, and hands
  // over the manager whose outbound funnel the core taps for turn frames.
  let runId: string | undefined;
  let manager: StructuredAgentManager | undefined;
  const start = spyOn(StructuredAgentManager.prototype, "startChat").mockImplementation(
    async function (this: StructuredAgentManager, options) {
      runId = options.runId;
      manager = this;
      return "ready";
    } as StructuredAgentManager["startChat"],
  );
  restores.push(() => start.mockRestore());
  send(bus, createMessage("session:start", { requestId: crypto.randomUUID(), sessionId: iso.sessionId }));
  await waitUntil(() => runId !== undefined && manager !== undefined, "the chat run to start");

  // Main is never leased, so a trigger routed to main instead of the session's
  // own checkout would only mark main dirty and read nothing here.
  lease(bus, iso.checkoutId);
  await expectQuiet(reads, iso.key);

  // Chat mode reports a turn through the driver's frames, not a hook. A
  // cancelled turn too: the agent may have committed before it was stopped.
  let mark = reads.length;
  (manager as unknown as { send: (m: AbMessage) => void }).send(createMessage("agent:turn-end", {
    sessionId: iso.sessionId, turnId: "turn-1", stopReason: "cancelled",
  }));
  await waitUntil(() => readsOf(reads, iso.key, mark, "event").length > 0, "a read after the chat turn end");
  expect(readsOf(reads, mainKey, mark)).toEqual([]);

  // The same terminal-mode hooks post for a chat spawn; the git read is
  // settled ahead of the guard that drops them for the Handler.
  await expectQuiet(reads, iso.key);
  const port = Number(readFileSync(join(stateDir, "api.port"), "utf8").trim());
  mark = reads.length;
  const res = await fetch(`http://127.0.0.1:${port}/handler-event`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ terminalId: iso.sessionId, runId, agent: "claude", event: "turn_interrupted" }),
  });
  expect(await res.json()).toEqual({ ok: true });
  await waitUntil(() => readsOf(reads, iso.key, mark, "event").length > 0, "a read after turn_interrupted");
  expect(readsOf(reads, mainKey, mark)).toEqual([]);

  // An ad-hoc terminal in a non-main checkout runs under a namespaced id that
  // only the owner row can map back to its checkout.
  await expectQuiet(reads, iso.key);
  mark = reads.length;
  const terminalId = "exits-at-once";
  send(bus, createMessage("terminal:start", {
    terminalId, command: process.execPath, args: ["-e", "0"], checkoutId: iso.checkoutId,
  }));
  await waitUntil(
    () => sent.some((m) => m.type === "terminal:exited" && m.terminalId === terminalId),
    "the ad-hoc terminal to exit",
  );
  await waitUntil(() => readsOf(reads, iso.key, mark, "event").length > 0, "a read after the terminal exited");
  expect(readsOf(reads, mainKey, mark)).toEqual([]);
}, 60_000);

test("a fetch for one checkout of a repository reads every other visible checkout of it", async () => {
  await initTrackedRepo();
  const { bus, sent, reads, fetchRuns } = await bootCore({ pollMs: NO_POLL_MS });
  const iso = await createIsolatedSession(bus, sent);
  const commonDir = await commonDirOf();

  // The isolated checkout is on an untracked branch, so it never fetches
  // itself; only main's fetch, fanned out per repository, can read it.
  lease(bus, iso.checkoutId);
  await expectQuiet(reads, iso.key);

  const mark = reads.length;
  lease(bus, "main", true, phone("phone-a"));
  await waitUntil(() => fetchRuns.length > 0, "main's background fetch");
  await waitUntil(() => readsOf(reads, iso.key, mark, "event").length > 0, "a read of the isolated checkout after the fetch");
  // The fake fetch moved nothing in the git dir, so no watcher can be what
  // read it.
  expect(existsSync(join(commonDir, "FETCH_HEAD"))).toBe(false);
}, 60_000);

test("an untracked isolated branch never asks for a fetch, even with its Git tab up", async () => {
  await initTrackedRepo();
  const FETCH_MS = 400;
  const { bus, sent, reads, fetchRequests, fetchRuns } = await bootCore({ fetchMs: FETCH_MS });
  const iso = await createIsolatedSession(bus, sent);
  expect(lastSync(sent, iso.checkoutId)?.hasUpstream).toBe(false);

  const mark = reads.length;
  lease(bus, iso.checkoutId, true);
  await waitUntil(() => readsOf(reads, iso.key, mark).length > 0, "a read of the leased checkout");
  // Several fetch periods: the lease edge and the periodic tick both ask.
  await sleep(FETCH_MS * 5);
  expect(fetchRequests).toEqual([]);
  expect(fetchRuns).toEqual([]);

  // Control: in the same repository a tracked branch does fetch.
  lease(bus, "main", true, phone("phone-a"));
  await waitUntil(() => fetchRuns.length > 0, "main's background fetch");
  expect(fetchRuns.every((r) => !r.branches.includes(lastSync(sent, iso.checkoutId)!.branch!))).toBe(true);
}, 60_000);

test("main and a tracked isolated checkout fetch from the main checkout, batched into one invocation", async () => {
  await initTrackedRepo();
  let releaseBlocker!: () => void;
  const blocker = new Promise<void>((r) => { releaseBlocker = r; });
  const { bus, sent, fetchRequests, fetchRuns, sched } = await bootCore({
    // Holds the repository busy, so the core's requests queue up behind it the
    // way they do behind a slow real fetch.
    runFetch: async (o) => {
      if (o.branches.includes("blocker")) await blocker;
      return FETCH_OK;
    },
  });
  const iso = await createIsolatedSession(bus, sent);
  const commonDir = await commonDirOf();
  const isoBranch = await gitOut(["rev-parse", "--abbrev-ref", "HEAD"], iso.path);
  await git(["push", "-u", "origin", "HEAD"], iso.path);

  // Shown without its Git tab first, so the branch is known to be tracked by
  // the time the tab comes up: the fetch is decided on the last read.
  lease(bus, iso.checkoutId, false, phone("phone-a"));
  await waitUntil(() => lastSync(sent, iso.checkoutId)?.hasUpstream === true, "the isolated branch's upstream");

  void sched.requestFetch(
    { repoKey: commonDir, commonDir, cwd: commonDir, remote: "origin", branch: "blocker" },
    { force: true },
  );
  await waitUntil(() => fetchRuns.length === 1, "the blocking fetch to start");

  lease(bus, "main", true);
  lease(bus, iso.checkoutId, true, phone("phone-a"));
  const asked = (branch: string) => fetchRequests.find((r) => r.branch === branch);
  await waitUntil(() => !!asked("trunk") && !!asked(isoBranch), "both checkouts' fetch requests");

  for (const branch of ["trunk", isoBranch]) {
    const req = asked(branch)!;
    // A fetch cwd'd inside a worktree blocks its `git worktree remove` on
    // Windows for as long as the fetch runs; the main checkout is also where a
    // relative remote URL resolves from, which the common dir is not.
    expect(normalizeRepoKey(req.cwd)).toBe(normalizeRepoKey(repo));
    expect(normalizeRepoKey(req.cwd)).not.toBe(iso.key);
    expect(normalizeRepoKey(req.repoKey)).toBe(normalizeRepoKey(commonDir));
    expect(req.remote).toBe("origin");
  }

  releaseBlocker();
  await waitUntil(() => fetchRuns.length >= 2, "the queued fetch");
  await sleep(SETTLE_MS);
  expect(fetchRuns.length).toBe(2);
  const batched = fetchRuns[1]!;
  expect([...batched.branches].sort()).toEqual(["trunk", isoBranch].sort());
  expect(normalizeRepoKey(batched.cwd)).toBe(normalizeRepoKey(repo));
}, 60_000);

test("a Git tab leased before the first read fetches once that read lands", async () => {
  await initTrackedRepo();
  // No periodic tick inside the test, so the fetch can only come from the
  // read that finally says the branch is tracked.
  const { fetchRuns } = await bootCore({
    pollMs: NO_POLL_MS,
    fetchMs: NO_POLL_MS,
    // The app declares its lease on every (re)establish, which can land before
    // the core has read anything.
    beforeHandshake: (bus) => lease(bus, "main", true),
  });
  await waitUntil(() => fetchRuns.length > 0, "the fetch the first read was holding");
  expect(fetchRuns[0]!.branches).toEqual(["trunk"]);
  expect(normalizeRepoKey(fetchRuns[0]!.cwd)).toBe(normalizeRepoKey(repo));
}, 60_000);

test("a deleted isolated checkout leaves no git-dir watcher or fetch listener behind", async () => {
  // A leaked watcher or listener would still request no read — every read
  // path returns early for a disposed runtime — so the read log alone cannot
  // see the leak; the watcher and the listener are asserted directly.
  const watchersStarted: GitDirWatcher[] = [];
  const watchersStopped = new Set<GitDirWatcher>();
  const proto = GitDirWatcher.prototype;
  const origStart = proto.start;
  const origStop = proto.stop;
  proto.start = function (this: GitDirWatcher) {
    watchersStarted.push(this);
    return origStart.call(this);
  };
  proto.stop = function (this: GitDirWatcher) {
    watchersStopped.add(this);
    return origStop.call(this);
  };
  restores.push(() => {
    proto.start = origStart;
    proto.stop = origStop;
  });
  const gitDirOf = (w: GitDirWatcher) => normalizeRepoKey((w as unknown as { dirs: { gitDir: string } }).dirs.gitDir);

  await initRepo();
  const { bus, sent, reads, sched, mainKey } = await bootCore({ pollMs: NO_POLL_MS });
  const commonDir = await commonDirOf();
  const listeners: { disposed: boolean }[] = [];
  const onFetched = sched.onFetched.bind(sched);
  sched.onFetched = (repoKey, cb) => {
    const entry = { disposed: false };
    if (normalizeRepoKey(repoKey) === normalizeRepoKey(commonDir)) listeners.push(entry);
    const stop = onFetched(repoKey, cb);
    return () => {
      entry.disposed = true;
      stop();
    };
  };
  // Main subscribed while booting, before the wrapper; only what comes after
  // it is logged.
  const iso = await createIsolatedSession(bus, sent);
  const isoGitDir = normalizeRepoKey(resolve(iso.path, await gitOut(["rev-parse", "--git-dir"], iso.path)));
  await waitUntil(() => listeners.length === 1, "the isolated checkout's fetch listener");
  await waitUntil(() => watchersStarted.some((w) => gitDirOf(w) === isoGitDir), "the isolated checkout's git-dir watcher");
  const isoWatcher = watchersStarted.find((w) => gitDirOf(w) === isoGitDir)!;

  const fetched = () => sched.requestFetch(
    { repoKey: commonDir, commonDir, cwd: commonDir, remote: "origin", branch: "trunk" },
    { force: true },
  );

  lease(bus, iso.checkoutId);
  lease(bus, "main", false, phone("phone-a"));
  await expectQuiet(reads, iso.key);

  // Control: while it exists, a fetch for its repository reads it.
  let mark = reads.length;
  await fetched();
  await waitUntil(() => readsOf(reads, iso.key, mark, "event").length > 0, "the isolated checkout's read after a fetch");

  const deleteId = crypto.randomUUID();
  send(bus, createMessage("session:delete", {
    requestId: deleteId, sessionId: iso.sessionId, force: true, removeCheckout: true,
  }));
  await waitUntil(
    () => sent.some((m) => m.type === "session:result" && m.requestId === deleteId),
    "the session:delete result",
    20_000,
  );
  const deleted = sent.find((m) => m.type === "session:result" && m.requestId === deleteId);
  expect(deleted?.type === "session:result" && deleted.ok).toBe(true);
  await waitUntil(() => !existsSync(iso.path), "the isolated worktree to be removed", 20_000);

  expect(listeners[0]!.disposed).toBe(true);
  expect(watchersStopped.has(isoWatcher)).toBe(true);

  // Main still hears the fetch, so it was delivered; the deleted checkout is
  // not read.
  await sleep(SETTLE_MS);
  mark = reads.length;
  await fetched();
  await waitUntil(() => readsOf(reads, mainKey, mark, "event").length > 0, "main's read after a fetch");
  await sleep(SETTLE_MS);
  expect(readsOf(reads, iso.key, mark)).toEqual([]);
}, 60_000);

// The fetch is decided on the read the lease's own edge requests, not on the
// cached sync state from before the checkout was hidden.
test("a Git tab lease on a checkout that switched branch while hidden fetches the new branch", async () => {
  await initTrackedRepo();
  await git(["checkout", "-b", "feature"]);
  await git(["push", "-u", "origin", "feature"]);
  await git(["checkout", "trunk"]);
  // No periodic tick inside the test: only the lease edge may fetch.
  const { bus, sent, fetchRuns } = await bootCore({ pollMs: NO_POLL_MS, fetchMs: NO_POLL_MS });
  await sleep(SETTLE_MS);
  await git(["checkout", "feature"]);
  await sleep(SETTLE_MS);

  lease(bus, "main", true);
  await waitUntil(() => lastSync(sent, "main")?.branch === "feature", "the edge read of the new branch");
  await waitUntil(() => fetchRuns.some((r) => r.branches.includes("feature")), "a fetch of the new branch", 5000);
}, 60_000);
