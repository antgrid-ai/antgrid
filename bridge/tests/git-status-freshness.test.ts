// The Git view moved only on a 10s poll: nothing connected a file changing to
// git status being re-read, so a diff could sit invisible for up to ten
// seconds after the agent finished writing it. Worst on a phone or tablet,
// where the changes list is opened deliberately, right after the agent stops —
// which is exactly when it was most likely to be stale.
//
// Background git runs only for a checkout some client declares on screen
// (`client:view-state`), so every scenario below that models a user looking at
// the checkout declares that lease, and every one that models nobody looking
// leaves it undeclared.
import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { GitScheduler, type GitJobPriority } from "../src/git-scheduler";
import { setLogLevel } from "../src/logger";

setLogLevel("error");

/** A poll period no test here can wait out, for the tests whose claim is that
 *  something OTHER than the poll moved the view. */
const POLL_OUT_OF_REACH_MS = 120_000;

/** How long the scheduler must sit idle before a window may open on it. */
const READS_QUIET_MS = 300;

/** Every background read — edge, watcher event, poll — goes through the
 *  injected scheduler's `refresh`; the startup publish and user verbs read
 *  directly. */
interface ReadLog {
  priorities: GitJobPriority[];
  inFlight: number;
  lastActivityAt: number;
}

let root: string;
let previousAbDir: string | undefined;
let core: AgentCore | null;
let scheduler: GitScheduler | null;

beforeEach(() => {
  previousAbDir = process.env.ANTGRID_DIR;
  root = mkdtempSync(join(tmpdir(), "antgrid-git-fresh-"));
  process.env.ANTGRID_DIR = join(root, "state");
  writeFileSync(join(root, "antgrid.yaml"), "name: git-freshness\n");
});

// `shutdown()` drains in-flight `git` children, which under a loaded machine
// can outlast Bun's 5s default hook budget.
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

async function git(args: string[]): Promise<void> {
  const proc = Bun.spawn(["git", ...args], { cwd: root, stdout: "ignore", stderr: "pipe" });
  const code = await proc.exited;
  if (code !== 0) throw new Error(await new Response(proc.stderr).text());
}

async function gitOut(args: string[]): Promise<string> {
  const proc = Bun.spawn(["git", ...args], { cwd: root, stdout: "pipe", stderr: "pipe" });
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

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

async function waitFor(
  predicate: () => boolean,
  what: string,
  // Well under the 10s poll: passing on the poll's back would prove nothing.
  timeoutMs = 4000,
): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await sleep(20);
  }
  throw new Error(`timed out waiting for ${what}`);
}

async function bootCore(
  gitPollBaseMs?: number,
): Promise<{ bus: MessageBus; sent: AbMessage[]; reads: ReadLog }> {
  const reads: ReadLog = { priorities: [], inFlight: 0, lastActivityAt: Date.now() };
  const sched = new GitScheduler();
  const refresh = sched.refresh.bind(sched);
  sched.refresh = (key, priority, job) => {
    reads.priorities.push(priority);
    reads.inFlight++;
    reads.lastActivityAt = Date.now();
    const done = () => {
      reads.inFlight--;
      reads.lastActivityAt = Date.now();
    };
    const work = refresh(key, priority, job);
    void work.then(done, done);
    return work;
  };
  scheduler = sched;
  core = await buildAgentCore({
    folder: root,
    mode: "local",
    gitScheduler: sched,
    ...(gitPollBaseMs !== undefined ? { gitPollBaseMs } : {}),
    identity: { deviceId: "agent", deviceName: "agent", createdAt: new Date().toISOString() },
  });
  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (message) => sent.push(message) });
  core.attachTransport(bus);
  core.onHandshakeComplete();
  await waitFor(() => sent.some((m) => m.type === "agent:status"), "agent:status");
  return { bus, sent, reads };
}

/** Waits until every background read the scheduler has accepted has run and
 *  published. Hiding a checkout cancels a debounced read that has not yet
 *  reached the scheduler, but one already queued or running there still runs
 *  and still sends, so a window opened before this would catch its frame. */
async function settleReads(reads: ReadLog): Promise<void> {
  await waitFor(
    () => reads.inFlight === 0 && Date.now() - reads.lastActivityAt >= READS_QUIET_MS,
    "background git reads to settle",
    10_000,
  );
}

/** The startup read's publish. The empty `git:status` sent before it is not
 *  enough: on a clean tree the read's own frame is identical, the bus drops
 *  it, and "the first git:status" then says nothing about whether it ran. */
function startupReadLanded(sent: AbMessage[]): boolean {
  return sent.some((m) => m.type === "git:sync-state" && typeof m.head === "string");
}

/** The loopback owner declares which checkout it shows. `null` is the user
 *  navigating away from this project, which ends its lease. */
function declareView(bus: MessageBus, checkoutId: string | null, gitTab: boolean): void {
  bus.dispatchInbound(
    createMessage("client:view-state", { checkoutId, gitTab }),
    "control",
    "loopback",
  );
}

function lastGitStatus(sent: AbMessage[]) {
  const frames = sent.filter((m) => m.type === "git:status");
  const last = frames[frames.length - 1];
  return last && last.type === "git:status" ? last.files : [];
}

function stagedPaths(sent: AbMessage[]): string[] {
  return lastGitStatus(sent).filter((f) => f.staged).map((f) => f.path);
}

function gitStatusPaths(sent: AbMessage[]): string[] {
  return lastGitStatus(sent).map((f) => f.path);
}

/** Whether a `git:sync-state` sent at or after [from] reports HEAD at [sha]. */
function syncStateAt(sent: AbMessage[], from: number, sha: string): boolean {
  return sent.slice(from).some((m) => m.type === "git:sync-state" && m.head === sha);
}

test("a file the agent writes reaches git:status without waiting for the poll", async () => {
  await initRepo();
  const { bus, sent, reads } = await bootCore(POLL_OUT_OF_REACH_MS);
  await waitFor(() => startupReadLanded(sent), "the startup read");
  // The user is on this checkout while its agent works.
  declareView(bus, "main", false);
  // The lease edge may itself read. Once that has landed, with the poll out of
  // reach and no Git tab (so no fetch), nothing in the background is due —
  // which leaves the worktree watcher as the only thing that can move the view.
  await settleReads(reads);
  expect(gitStatusPaths(sent)).not.toContain("written-by-the-agent.ts");
  const mark = reads.priorities.length;

  writeFileSync(join(root, "written-by-the-agent.ts"), "export const x = 1;\n");

  await waitFor(
    () => gitStatusPaths(sent).includes("written-by-the-agent.ts"),
    "the new file in git:status",
    10_000,
  );
  // Named, so a regression that routed the write through an edge instead of
  // the watcher's debounced read could not pass for this one.
  expect(reads.priorities.slice(mark)).toContain("event");
}, 30_000);

test("a tree snapshot request answers with git status too", async () => {
  await initRepo();
  const { bus, sent, reads } = await bootCore();
  await waitFor(() => sent.some((m) => m.type === "git:status"), "the first git:status");

  declareView(bus, "main", true);
  writeFileSync(join(root, "changed-while-away.ts"), "export const y = 2;\n");
  await waitFor(
    () => gitStatusPaths(sent).includes("changed-while-away.ts"),
    "the new file in git:status",
  );
  // The user leaves. Then let every read the write already handed the
  // scheduler land, so what the request does below is the only thing left
  // that could move the status.
  declareView(bus, null, false);
  await settleReads(reads);

  // Staging touches only `.git/`, and with nobody looking nothing re-reads a
  // checkout — so this is a change nothing pushes, and an app that reconnects
  // into it has no way to know what it holds is out of date.
  await git(["add", "changed-while-away.ts"]);
  await sleep(500);
  expect(stagedPaths(sent)).not.toContain("changed-while-away.ts");

  // The app re-lists the root on every reconnect and on a pull-to-refresh —
  // because it doubts what it holds. Answering with the listing alone left the
  // changes list on whatever the replay cache last had.
  bus.dispatchInbound(
    createMessage("file:tree:root:request", {}),
    "control",
    "loopback",
  );

  await waitFor(
    () => sent.some((m) => m.type === "file:tree:children"),
    "the root listing",
  );
  await waitFor(
    () => stagedPaths(sent).includes("changed-while-away.ts"),
    "the staged file in git:status after the root request",
  );
}, 30_000);

test("a commit made outside the app reaches git:sync-state on the next refreshing request", async () => {
  await initRepo();
  // Written before the core boots, so its one startup read already lists it
  // and no lease is needed to get there.
  writeFileSync(join(root, "committed-outside.ts"), "export const c = 1;\n");
  const { bus, sent } = await bootCore(POLL_OUT_OF_REACH_MS);
  await waitFor(
    () => gitStatusPaths(sent).includes("committed-outside.ts"),
    "the untracked file in the startup git:status",
  );

  // As a terminal would: nothing in the app asked for it, and it touches only
  // `.git/`.
  await git(["add", "committed-outside.ts"]);
  await git(["commit", "-m", "from a terminal"]);
  const head = await gitOut(["rev-parse", "HEAD"]);
  await sleep(600);
  // Nobody holds a lease, so nothing in the background may notice — which is
  // what makes the request below the only explanation for what follows.
  expect(syncStateAt(sent, 0, head)).toBe(false);

  const mark = sent.length;
  bus.dispatchInbound(
    createMessage("file:tree:root:request", {}),
    "control",
    "loopback",
  );

  // The original defect: the refresh behind this request re-read the sync
  // state into the cache and sent only `git:status`, so the new HEAD reached
  // neither the app nor the fingerprint every later send compared against —
  // the history and ahead count stayed on the old commit until Refresh.
  await waitFor(() => syncStateAt(sent, mark, head), "git:sync-state at the new HEAD");
  await waitFor(
    () =>
      sent.slice(mark).some((m) => m.type === "git:status")
      && !gitStatusPaths(sent).includes("committed-outside.ts"),
    "a git:status without the committed file",
  );
});

test("with the checkout on screen, a commit made outside reaches git:sync-state with no request", async () => {
  await initRepo();
  const { bus, sent } = await bootCore(POLL_OUT_OF_REACH_MS);
  await waitFor(() => sent.some((m) => m.type === "git:sync-state"), "the startup git:sync-state");
  declareView(bus, "main", false);
  // The git-dir watcher is armed off its own `git rev-parse`, started beside
  // the startup read; this margin keeps the commit below from beating it.
  await sleep(500);

  const mark = sent.length;
  // Empty, so the only thing it changes is the git dir: the worktree watcher
  // sees nothing, and the poll is out of reach — only watching `.git` itself
  // can explain the frame.
  await git(["commit", "--allow-empty", "-m", "from a terminal"]);
  const head = await gitOut(["rev-parse", "HEAD"]);

  await waitFor(() => syncStateAt(sent, mark, head), "git:sync-state at the new HEAD");
});

test("a FAILED discard still refreshes the Git view", async () => {
  writeFileSync(join(root, "tracked.ts"), "export const kept = 1;\n");
  await initRepo();
  const { bus, sent, reads } = await bootCore();
  await waitFor(() => sent.some((m) => m.type === "git:status"), "the first git:status");
  // The user has the Git view up, which is what shows them the staged file
  // they are about to discard.
  declareView(bus, "main", true);

  // Break the discard's LATER invocations while leaving `git status` healthy:
  // drop the blob `tracked.ts` would be restored from. That ordering is the
  // whole point — a discard is several git invocations, and one that fails
  // after the index has already moved leaves the app holding a staged list the
  // tree no longer matches.
  //
  // Deliberately NOT the earlier `status.showUntrackedFiles=bogus` shape.
  // Breaking `git status` breaks the very read this asserts on: the refresh
  // behind the failure returns empty-handed, the re-send is byte-identical to
  // the cached frame and the bus dedups it away, so the only thing that could
  // ever satisfy the assertion was a watcher-driven refresh landing after the
  // config was put back — a 250ms debounce racing a `git config` spawn, which
  // under load lost and left the 10s poll as the only trigger.
  const blob = await gitOut(["rev-parse", "HEAD:tracked.ts"]);
  rmSync(join(root, ".git", "objects", blob.slice(0, 2), blob.slice(2)), { force: true });

  writeFileSync(join(root, "staged.ts"), "export const z = 3;\n");
  await git(["add", "staged.ts"]);
  rmSync(join(root, "tracked.ts"), { force: true });
  await waitFor(() => stagedPaths(sent).includes("staged.ts"), "the staged file");

  // The git-dir watcher sees the reset's index write, so with the lease still
  // held a watcher-driven read could stand in for the handler's own refresh.
  // Releasing it cancels a debounced read not yet handed to the scheduler, but
  // not one the scheduler already holds: a queued read that only starts after
  // the reset would report it exactly as the handler's refresh does. Settling
  // leaves the handler as the only thing that can re-read this checkout.
  declareView(bus, null, false);
  await settleReads(reads);
  const before = sent.filter((m) => m.type === "git:status").length;

  bus.dispatchInbound(
    createMessage("git:discard", {
      projectId: core!.projectId,
      files: ["staged.ts", "tracked.ts"],
      includeStaged: true,
    }),
    "control",
    "loopback",
  );

  await waitFor(
    () => sent.some((m) => m.type === "git:discard-result" && m.success === false),
    "the failed discard result",
  );
  // Content-checked as well as counted, so a stray refresh cannot stand in for
  // the one that carries the reset.
  await waitFor(
    () =>
      sent.filter((m) => m.type === "git:status").length > before &&
      !stagedPaths(sent).includes("staged.ts"),
    "a git:status refresh, behind the failed discard, without the reset file staged",
  );
  expect(gitStatusPaths(sent)).toContain("staged.ts");
}, 30_000);
