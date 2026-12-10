// The rig the git-freshness suites drive a real agent core over a real
// repository with. Background git is observed through an injected
// GitScheduler: every edge, event and poll read goes through its `refresh`,
// which is wrapped to log the read; only the startup publish, a resync and a
// user verb read directly, so an empty log for a checkout is exactly "no
// background git for it". `requestFetch` and `runFetch` are wrapped the same
// way, so a suite can see what the core asked to fetch and what actually ran.
import { afterEach, beforeEach } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { buildAgentCore, type AgentCore } from "../../src/agent-core";
import { MessageBus } from "../../src/message-bus";
import { createMessage, type AbMessage, type SessionEntry } from "../../src/protocol";
import { CheckoutStore } from "../../src/worktrees/checkout-store";
import {
  GitScheduler,
  type FetchRequest,
  type GitJobPriority,
  type GitSchedulerOptions,
} from "../../src/git-scheduler";
import { repositoryKey } from "../../src/worktrees/checkout-owner";
import { runFetch, type FetchRunOptions, type FetchRunResult } from "../../src/git-fetch";

/** Base poll period for tests that want the poll live. Large enough that one
 *  read's git children settle well inside a tick on Windows, where each `git`
 *  costs two processes. */
export const BASE_MS = 250;

/** Long enough for an armed poll to have run several times over (the ladder
 *  is one tick, then every three), so silence across it means "not armed"
 *  rather than "not yet due". */
export const SILENCE_MS = BASE_MS * 10;

/** Poll period for tests where the poll must never be what delivers: a read
 *  then has to come from the trigger under test, and the lease edge's age test
 *  always reads the last read as fresh. */
export const NO_POLL_MS = 120_000;

/** Lets in-flight reads and their watcher echoes finish before a window. */
export const SETTLE_MS = 600;

/** For "it arrives" waits, which claim nothing about timing: other suites
 *  spawning git on the same machine can hold a read up for seconds. */
export const DELIVERY_MS = 10_000;

export type Client = { source: "loopback" } | { source: "relay"; peerId: string };
export const LOOPBACK: Client = { source: "loopback" };
export const phone = (peerId: string): Client => ({ source: "relay", peerId });

/** A background read the core handed the scheduler. [key] is normalized with
 *  `repositoryKey`, so it compares equal to `mainKey` and `Isolated.key`. */
export interface ReadRequest {
  key: string;
  priority: GitJobPriority;
}

export interface ReadTiming {
  requestedAt: number;
  /** When the job behind the request settled; undefined while it runs. */
  doneAt?: number;
}

export const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

export function send(bus: MessageBus, msg: AbMessage, client: Client = LOOPBACK): void {
  bus.dispatchInbound(msg, "control", client.source, client.source === "relay" ? client.peerId : undefined);
}

/** Declares which checkout [client] shows. `null` is the user navigating away
 *  from this project, which ends the client's lease. */
export function lease(bus: MessageBus, checkoutId: string | null, gitTab = false, client: Client = LOOPBACK): void {
  send(bus, createMessage("client:view-state", { checkoutId, gitTab }), client);
}

export function setPaused(bus: MessageBus, paused: boolean, client: Client = LOOPBACK): void {
  send(bus, createMessage("client:focus-state", { paused }), client);
}

export function readsOf(reads: ReadRequest[], key: string, from = 0, priority?: GitJobPriority): ReadRequest[] {
  return reads.slice(from).filter((r) => r.key === key && (priority === undefined || r.priority === priority));
}

export function lastSync(sent: AbMessage[], checkoutId: string) {
  for (let i = sent.length - 1; i >= 0; i--) {
    const m = sent[i]!;
    if (m.type === "git:sync-state" && m.checkoutId === checkoutId) return m;
  }
  return undefined;
}

export interface BootOptions {
  /** The core's base poll period; the core's own default when absent. */
  pollMs?: number;
  /** The scheduler's fetch period; the scheduler's own default when absent. */
  fetchMs?: number;
  /** The core's legacy-lease grace; the core's own default when absent. */
  legacyGraceMs?: number;
  /** What a fetch the scheduler runs does; a real `git fetch` when absent. */
  runFetch?: (o: FetchRunOptions) => Promise<FetchRunResult>;
  /** Frames the app sends before the core has started its runtimes. */
  beforeHandshake?: (bus: MessageBus) => void;
  /** What boot waits for. `git:sync-state` is main's startup publish at the
   *  repository's HEAD — its sync half, sent last, so every later window comes
   *  after it — and needs a committed repository; `agent:status` does not. */
  startupFrame?: "git:sync-state" | "agent:status";
}

export interface Booted {
  bus: MessageBus;
  sent: AbMessage[];
  reads: ReadRequest[];
  /** Index-aligned with [reads]. Kept apart so [reads] stays comparable with
   *  `toEqual`. */
  readTimings: ReadTiming[];
  /** Logged reads whose job has not settled yet. */
  readsInFlight: () => number;
  /** When a logged read was last requested or settled; boot time before any. */
  lastReadActivityAt: () => number;
  /** Every fetch the core asked the scheduler for, due or not. */
  fetchRequests: FetchRequest[];
  /** Every fetch the scheduler actually ran. */
  fetchRuns: FetchRunOptions[];
  /** `git fetch` children running right now. The scheduler counts a fetch as
   *  run before it starts, so its stats alone cannot say when it is idle. */
  fetchesInFlight: () => number;
  sched: GitScheduler;
  /** The main checkout's key, normalized the way the read log records it. */
  mainKey: string;
}

export interface Isolated {
  session: SessionEntry;
  sessionId: string;
  checkoutId: string;
  /** Normalized the way the read log records it. */
  key: string;
  path: string;
}

export interface GitCoreHarnessOptions {
  tempPrefix: string;
  /** `repo-beside-state` keeps the core's state out of the repository, where
   *  its writes would otherwise be worktree changes of the checkout under
   *  test; `state-inside-repo` makes the temp dir itself the repository. */
  layout: "repo-beside-state" | "state-inside-repo";
  /** Files written into the repository before each test. */
  seed: Record<string, string>;
  /** `waitUntil`'s timeout when a call gives none. */
  waitMs: number;
  /** Defaults for every `bootCore` in the file; a call's options win. */
  boot?: BootOptions;
}

/** Registers the per-test temp repository and core teardown, and answers the
 *  helpers bound to them. Call once, at the top level of a test file. */
export function gitCoreHarness(options: GitCoreHarnessOptions) {
  let root = "";
  let repo = "";
  let stateDir = "";
  let previousAbDir: string | undefined;
  let core: AgentCore | null = null;
  let scheduler: GitScheduler | null = null;
  const teardowns: Array<() => void> = [];

  beforeEach(() => {
    previousAbDir = process.env.ANTGRID_DIR;
    root = mkdtempSync(join(tmpdir(), options.tempPrefix));
    stateDir = join(root, "state");
    if (options.layout === "repo-beside-state") {
      repo = join(root, "repo");
      mkdirSync(repo);
    } else {
      repo = root;
    }
    process.env.ANTGRID_DIR = stateDir;
    for (const [name, content] of Object.entries(options.seed)) writeFileSync(join(repo, name), content);
  });

  // `shutdown()` drains in-flight `git` children, far outside Bun's 5s default
  // hook budget on Windows.
  afterEach(async () => {
    const dying = core;
    const sched = scheduler;
    const dir = root;
    core = null;
    scheduler = null;
    while (teardowns.length) teardowns.pop()!();
    if (previousAbDir === undefined) delete process.env.ANTGRID_DIR;
    else process.env.ANTGRID_DIR = previousAbDir;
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

  async function initRepo(cwd = repo): Promise<void> {
    await git(["init"], cwd);
    await git(["config", "user.email", "test@antgrid.local"], cwd);
    await git(["config", "user.name", "Antgrid Test"], cwd);
    await git(["add", "."], cwd);
    await git(["commit", "-m", "initial"], cwd);
  }

  /** Puts main on `trunk`, tracking a local bare `origin` it is in sync with. */
  async function initTrackedRepo(): Promise<void> {
    const origin = join(root, "origin.git");
    mkdirSync(origin);
    await git(["init", "--bare"], origin);
    await initRepo();
    await git(["branch", "-M", "trunk"]);
    await git(["remote", "add", "origin", origin]);
    await git(["push", "-u", "origin", "trunk"]);
  }

  /** Commits [name] from outside the core and answers the new HEAD. */
  async function commitOutside(name: string, cwd = repo): Promise<string> {
    writeFileSync(join(cwd, name), `${name} ${crypto.randomUUID()}\n`);
    await git(["add", name], cwd);
    await git(["commit", "-m", name], cwd);
    return gitOut(["rev-parse", "HEAD"], cwd);
  }

  async function waitUntil(predicate: () => boolean, what: string, timeoutMs = options.waitMs): Promise<void> {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      if (predicate()) return;
      await sleep(10);
    }
    throw new Error(`timed out waiting for ${what}`);
  }

  async function bootCore(opts: BootOptions = {}): Promise<Booted> {
    const o: BootOptions = { ...options.boot, ...opts };
    const reads: ReadRequest[] = [];
    const readTimings: ReadTiming[] = [];
    let readsRunning = 0;
    let lastReadActivityAt = Date.now();
    const fetchRequests: FetchRequest[] = [];
    const fetchRuns: FetchRunOptions[] = [];
    let fetchesRunning = 0;
    const fetcher = o.runFetch ?? runFetch;
    const schedOpts: GitSchedulerOptions = {
      runFetch: async (fetchOpts) => {
        fetchRuns.push(fetchOpts);
        fetchesRunning++;
        try {
          return await fetcher(fetchOpts);
        } finally {
          fetchesRunning--;
        }
      },
    };
    if (o.fetchMs !== undefined) schedOpts.fetchIntervalMs = o.fetchMs;
    const sched = new GitScheduler(schedOpts);
    const refresh = sched.refresh.bind(sched);
    sched.refresh = (key, priority, job) => {
      reads.push({ key: repositoryKey(key), priority });
      const timing: ReadTiming = { requestedAt: Date.now() };
      readTimings.push(timing);
      readsRunning++;
      lastReadActivityAt = timing.requestedAt;
      const work = refresh(key, priority, job);
      const settled = () => {
        timing.doneAt = Date.now();
        readsRunning--;
        lastReadActivityAt = timing.doneAt;
      };
      void work.then(settled, settled);
      return work;
    };
    const requestFetch = sched.requestFetch.bind(sched);
    sched.requestFetch = (req, fetchOpts) => {
      fetchRequests.push(req);
      return requestFetch(req, fetchOpts);
    };
    scheduler = sched;
    const booted = await buildAgentCore({
      folder: repo,
      mode: "local",
      worktreeSessionsSupported: true,
      ...(o.pollMs !== undefined ? { gitPollBaseMs: o.pollMs } : {}),
      ...(o.legacyGraceMs !== undefined ? { legacyLeaseGraceMs: o.legacyGraceMs } : {}),
      gitScheduler: sched,
      identity: { deviceId: "agent", deviceName: "agent", createdAt: new Date().toISOString() },
    });
    core = booted;
    const bus = new MessageBus();
    const sent: AbMessage[] = [];
    bus.subscribe({ deliver: (message) => sent.push(message) });
    booted.attachTransport(bus);
    o.beforeHandshake?.(bus);
    booted.onHandshakeComplete();
    if (o.startupFrame === "agent:status") {
      await waitUntil(() => sent.some((m) => m.type === "agent:status"), "agent:status", DELIVERY_MS);
    } else {
      const head = await gitOut(["rev-parse", "HEAD"]);
      await waitUntil(
        () => sent.some((m) => m.type === "git:sync-state" && m.checkoutId === "main" && m.head === head),
        "the startup git:sync-state",
        DELIVERY_MS,
      );
    }
    return {
      bus,
      sent,
      reads,
      readTimings,
      readsInFlight: () => readsRunning,
      lastReadActivityAt: () => lastReadActivityAt,
      fetchRequests,
      fetchRuns,
      fetchesInFlight: () => fetchesRunning,
      sched,
      mainKey: repositoryKey(repo),
    };
  }

  async function createIsolatedSession(
    bus: MessageBus,
    sent: AbMessage[],
    opts: {
      name?: string;
      mode?: "terminal" | "chat";
      /** Which half of the new runtime's startup publish to wait on. */
      startupFrame?: "git:sync-state" | "git:status";
    } = {},
  ): Promise<Isolated> {
    const requestId = crypto.randomUUID();
    send(bus, createMessage("session:create", {
      requestId,
      name: opts.name ?? "Isolated",
      isolation: "worktree",
      ...(opts.mode !== undefined ? { mode: opts.mode } : {}),
    }));
    await waitUntil(
      () => sent.some((m) => m.type === "session:result" && m.requestId === requestId),
      "the session:create result",
      20_000,
    );
    const result = sent.find((m) => m.type === "session:result" && m.requestId === requestId);
    if (result?.type !== "session:result" || !result.ok || !result.session) {
      throw new Error(`session:create failed: ${JSON.stringify(result)}`);
    }
    const session = result.session;
    const checkoutId = session.checkoutId;
    const checkout = await new CheckoutStore(harness.core.abDir, harness.core.projectId).get(checkoutId);
    if (!checkout) throw new Error("checkout metadata missing");
    // The runtime's startup publish — its one read without anyone looking.
    // Waiting on it puts every later window after startup.
    const frame = opts.startupFrame ?? "git:sync-state";
    await waitUntil(
      () => sent.some((m) =>
        (m.type === "git:sync-state" || m.type === "git:status") && m.type === frame && m.checkoutId === checkoutId,
      ),
      `the isolated checkout's startup ${frame}`,
      DELIVERY_MS,
    );
    return { session, sessionId: session.id, checkoutId, key: repositoryKey(checkout.path), path: checkout.path };
  }

  const harness = {
    get root(): string {
      return root;
    },
    get repo(): string {
      return repo;
    },
    get stateDir(): string {
      return stateDir;
    },
    /** Where `initTrackedRepo` puts the bare remote. */
    get origin(): string {
      return join(root, "origin.git");
    },
    get core(): AgentCore {
      if (!core) throw new Error("no core booted in this test");
      return core;
    },
    /** Runs at teardown, last registered first, before the core shuts down. */
    onTeardown(fn: () => void): void {
      teardowns.push(fn);
    },
    git,
    gitOut,
    initRepo,
    initTrackedRepo,
    commitOutside,
    waitUntil,
    bootCore,
    createIsolatedSession,
  };
  return harness;
}
