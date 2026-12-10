// What makes a visible checkout read besides its watchers and poll — an agent's
// turn ending, a terminal exiting, a fetch landing for its repository — and
// what the core asks the host's GitScheduler to fetch. Background git is
// observed through an injected scheduler: its `refresh` is wrapped to log every
// edge, event and poll read, its `requestFetch` to log what the core asks for,
// and its `runFetch` is a fake, so no fetch ever reaches a network or writes
// `FETCH_HEAD` (which the git-dir watcher would report on its own).
import { expect, spyOn, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { createMessage, type AbMessage } from "../src/protocol";
import { repositoryKey } from "../src/worktrees/checkout-owner";
import { GitDirWatcher } from "../src/git-dir-watcher";
import type { FetchRunResult } from "../src/git-fetch";
import { StructuredAgentManager } from "../src/structured/structured-manager";
import { setLogLevel } from "../src/logger";
import {
  BASE_MS,
  DELIVERY_MS,
  NO_POLL_MS,
  type ReadRequest,
  SETTLE_MS,
  gitCoreHarness,
  lastSync,
  lease,
  phone,
  readsOf,
  send,
  sleep,
} from "./support/git-core-harness";

setLogLevel("error");

const FETCH_OK: FetchRunResult = { ok: true, exitCode: 0, killed: null, stderr: "", failureKind: null };

const h = gitCoreHarness({
  tempPrefix: "antgrid-lease-triggers-",
  layout: "repo-beside-state",
  seed: { "antgrid.yaml": "name: lease-triggers\nagent:\n  tool: claude-code\n", "tracked.txt": "one\n" },
  waitMs: DELIVERY_MS,
  boot: { pollMs: BASE_MS, runFetch: async () => FETCH_OK },
});
const { git, gitOut, initRepo, initTrackedRepo, waitUntil, bootCore, createIsolatedSession } = h;

/** The repository's common dir, resolved the way git reports it. */
async function commonDirOf(cwd = h.repo): Promise<string> {
  return resolve(cwd, await gitOut(["rev-parse", "--git-common-dir"], cwd));
}

/** Waits out in-flight reads, then fails if [key] is read inside a quiet
 *  window — so a read after the trigger that follows is the trigger's. */
async function expectQuiet(reads: ReadRequest[], key: string): Promise<void> {
  await sleep(SETTLE_MS);
  const mark = reads.length;
  await sleep(SETTLE_MS);
  expect(readsOf(reads, key, mark)).toEqual([]);
}

test("a chat turn end, a hook turn_interrupted and a terminal exit each read the isolated checkout they belong to", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore({ pollMs: NO_POLL_MS });
  const iso = await createIsolatedSession(bus, sent, { mode: "chat" });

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
  h.onTeardown(() => start.mockRestore());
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
  const port = Number(readFileSync(join(h.stateDir, "api.port"), "utf8").trim());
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
    { commonDir, cwd: commonDir, remote: "origin", branch: "blocker" },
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
    expect(repositoryKey(req.cwd)).toBe(repositoryKey(h.repo));
    expect(repositoryKey(req.cwd)).not.toBe(iso.key);
    expect(repositoryKey(req.commonDir)).toBe(repositoryKey(commonDir));
    expect(req.remote).toBe("origin");
  }

  releaseBlocker();
  await waitUntil(() => fetchRuns.length >= 2, "the queued fetch");
  await sleep(SETTLE_MS);
  expect(fetchRuns.length).toBe(2);
  const batched = fetchRuns[1]!;
  expect([...batched.branches].sort()).toEqual(["trunk", isoBranch].sort());
  expect(repositoryKey(batched.cwd)).toBe(repositoryKey(h.repo));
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
  expect(repositoryKey(fetchRuns[0]!.cwd)).toBe(repositoryKey(h.repo));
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
  h.onTeardown(() => {
    proto.start = origStart;
    proto.stop = origStop;
  });
  const gitDirOf = (w: GitDirWatcher) => repositoryKey((w as unknown as { dirs: { gitDir: string } }).dirs.gitDir);

  await initRepo();
  const { bus, sent, reads, sched, mainKey } = await bootCore({ pollMs: NO_POLL_MS });
  const commonDir = await commonDirOf();
  const listeners: { disposed: boolean }[] = [];
  const onFetched = sched.onFetched.bind(sched);
  sched.onFetched = (repoKey, cb) => {
    const entry = { disposed: false };
    if (repositoryKey(repoKey) === repositoryKey(commonDir)) listeners.push(entry);
    const stop = onFetched(repoKey, cb);
    return () => {
      entry.disposed = true;
      stop();
    };
  };
  // Main subscribed while booting, before the wrapper; only what comes after
  // it is logged.
  const iso = await createIsolatedSession(bus, sent);
  const isoGitDir = repositoryKey(resolve(iso.path, await gitOut(["rev-parse", "--git-dir"], iso.path)));
  await waitUntil(() => listeners.length === 1, "the isolated checkout's fetch listener");
  await waitUntil(() => watchersStarted.some((w) => gitDirOf(w) === isoGitDir), "the isolated checkout's git-dir watcher");
  const isoWatcher = watchersStarted.find((w) => gitDirOf(w) === isoGitDir)!;

  const fetched = () => sched.requestFetch(
    { commonDir, cwd: commonDir, remote: "origin", branch: "trunk" },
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
