// A user verb is the one git read a checkout gets whether or not anyone shows
// it: the app that sent it is waiting on the outcome, and the result frame
// alone does not move its Git view. So every verb must publish the checkout's
// whole fresh picture — `git:status` and `git:sync-state` read after the verb
// ran — straight away, with no lease, no focus and the backstop poll out of
// reach. Each test first moves the checkout from outside while it is hidden
// (nothing reads it then), so a frame carrying that move can only be the
// verb's own read. A sync-state identical to the last one sent is dropped by
// the bus, so an outside change is also what guarantees there is a new frame
// to see. The last two tests cover the other half: a visible checkout whose
// HEAD moves under it, with no verb at all, must still re-send its branch.
import { expect, test } from "bun:test";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { createMessage, type AbMessage } from "../src/protocol";
import { setLogLevel } from "../src/logger";
import {
  type Booted,
  DELIVERY_MS,
  NO_POLL_MS,
  SETTLE_MS,
  gitCoreHarness,
  lease,
  readsOf,
  send,
  sleep,
} from "./support/git-core-harness";

setLogLevel("error");

const h = gitCoreHarness({
  tempPrefix: "antgrid-verbs-publish-",
  layout: "repo-beside-state",
  seed: { "antgrid.yaml": "name: verbs-publish\nagent:\n  tool: claude-code\n", "tracked.txt": "one\n" },
  waitMs: DELIVERY_MS,
  // Nothing here may be delivered by the poll.
  boot: { pollMs: NO_POLL_MS },
});
const { git, gitOut, initTrackedRepo, waitUntil } = h;

/** Commits [name] alone from outside the core and answers the new HEAD.
 *  Pathspec'd, so whatever else is staged stays staged. */
async function commitOutside(name: string, cwd = h.repo): Promise<string> {
  writeFileSync(join(cwd, name), `${name} ${crypto.randomUUID()}\n`);
  await git(["add", name], cwd);
  await git(["commit", "-m", name, "--", name], cwd);
  return gitOut(["rev-parse", "HEAD"], cwd);
}

/** Boots past the startup publish — the one read a hidden checkout gets on its
 *  own — then lets the watchers arm, so every later window comes after it. */
async function bootCore(): Promise<Booted> {
  const b = await h.bootCore();
  await sleep(SETTLE_MS);
  return b;
}

type SyncState = Extract<AbMessage, { type: "git:sync-state" }>;
type GitStatus = Extract<AbMessage, { type: "git:status" }>;
type AgentStatus = Extract<AbMessage, { type: "agent:status" }>;

function syncStates(sent: AbMessage[], from: number): SyncState[] {
  return sent.slice(from).filter((m): m is SyncState => m.type === "git:sync-state" && m.checkoutId === "main");
}

function gitStatuses(sent: AbMessage[], from: number): GitStatus[] {
  return sent.slice(from).filter((m): m is GitStatus => m.type === "git:status" && m.checkoutId === "main");
}

function agentStatuses(sent: AbMessage[], from: number): AgentStatus[] {
  return sent.slice(from).filter((m): m is AgentStatus => m.type === "agent:status" && m.checkoutId === "main");
}

/** A prefix because an untracked directory is reported as the directory. */
const lists = (m: GitStatus, prefix: string) => m.files.some((f) => f.path.startsWith(prefix));

/** Moves the hidden checkout's worktree and asserts nothing reported it: the
 *  frame that later lists [name] is then the verb's read and nothing else's. */
async function writeWithheld(b: Booted, name: string): Promise<void> {
  const mark = b.sent.length;
  writeFileSync(join(h.repo, name), "x\n");
  await sleep(SETTLE_MS);
  expect(gitStatuses(b.sent, mark).some((m) => lists(m, name))).toBe(false);
}

/** Waits for a fresh `git:status` listing [untracked] and a fresh
 *  `git:sync-state` matching [sync], both sent since [mark], and asserts the
 *  scheduler never saw a read for the checkout — the verb read it directly. */
async function expectPublished(
  b: Booted,
  mark: number,
  readMark: number,
  untracked: string,
  sync: Partial<SyncState>,
  what: string,
): Promise<{ status: GitStatus; sync: SyncState }> {
  await waitUntil(() => gitStatuses(b.sent, mark).some((m) => lists(m, untracked)), `${what}: git:status`);
  await waitUntil(
    () => syncStates(b.sent, mark).some((m) => Object.entries(sync).every(([k, v]) => (m as any)[k] === v)),
    `${what}: git:sync-state ${JSON.stringify(sync)}`,
  );
  expect(readsOf(b.reads, b.mainKey, readMark)).toEqual([]);
  return {
    status: gitStatuses(b.sent, mark).findLast((m) => lists(m, untracked))!,
    sync: syncStates(b.sent, mark).at(-1)!,
  };
}

function verb<T extends AbMessage["type"]>(b: Booted, type: T, fields: Record<string, unknown>): number {
  const mark = b.sent.length;
  send(b.bus, createMessage(type as any, { projectId: h.core.projectId, checkoutId: "main", ...fields } as any));
  return mark;
}

test("git:stage, git:unstage and git:commit each publish the checkout's fresh picture while hidden", async () => {
  await initTrackedRepo();
  const b = await bootCore();

  // Stage: HEAD moved from outside too, so only a read after the stage can
  // carry both the staged file and the new head.
  writeFileSync(join(h.repo, "to-stage.txt"), "x\n");
  let head = await commitOutside("outside-1.txt");
  await writeWithheld(b, "pending-stage.txt");
  let readMark = b.reads.length;
  let mark = verb(b, "git:stage", { files: ["to-stage.txt"] });
  await waitUntil(
    () => b.sent.slice(mark).some((m) => m.type === "git:stage-result" && m.success),
    "the stage result",
  );
  let got = await expectPublished(b, mark, readMark, "pending-stage.txt", { head, ahead: 1, branch: "trunk" }, "stage");
  await waitUntil(
    () => gitStatuses(b.sent, mark).some((m) => m.files.some((f) => f.path === "to-stage.txt" && f.staged)),
    "to-stage.txt reported staged",
  );

  // Unstage.
  head = await commitOutside("outside-2.txt");
  await writeWithheld(b, "pending-unstage.txt");
  readMark = b.reads.length;
  mark = verb(b, "git:unstage", { files: ["to-stage.txt"] });
  got = await expectPublished(b, mark, readMark, "pending-unstage.txt", { head, ahead: 2 }, "unstage");
  expect(got.status.files.some((f) => f.path === "to-stage.txt" && f.staged)).toBe(false);
  expect(got.status.files.some((f) => f.path === "to-stage.txt")).toBe(true);

  // Commit: the verb moves HEAD itself, and the counts with it.
  await git(["add", "to-stage.txt"]);
  await writeWithheld(b, "pending-commit.txt");
  readMark = b.reads.length;
  const requestId = crypto.randomUUID();
  mark = verb(b, "git:commit", { message: "from the app", requestId });
  await waitUntil(
    () => b.sent.slice(mark).some((m) => m.type === "git:commit-result" && m.requestId === requestId),
    "the commit result",
  );
  const result = b.sent.slice(mark).find((m) => m.type === "git:commit-result" && m.requestId === requestId);
  expect(result).toMatchObject({ success: true });
  head = await gitOut(["rev-parse", "HEAD"]);
  got = await expectPublished(b, mark, readMark, "pending-commit.txt", { head, ahead: 3, behind: 0 }, "commit");
  expect(got.status.files.some((f) => f.path === "to-stage.txt")).toBe(false);
  // The chip's counts ride agent:status, and they moved too.
  await waitUntil(
    () => agentStatuses(b.sent, mark).some((m) => m.git?.branch === "trunk" && m.git.ahead === 3),
    "agent:status with ahead=3",
  );
}, 60_000);

test("git:checkout publishes the new branch in agent:status and git:sync-state while hidden", async () => {
  await initTrackedRepo();
  // A branch whose tip differs from trunk's, so the head must move too.
  await git(["switch", "-c", "feature"]);
  const featureHead = await commitOutside("feature-only.txt");
  await git(["switch", "trunk"]);
  const b = await bootCore();

  await writeWithheld(b, "pending-checkout.txt");
  const readMark = b.reads.length;
  const mark = verb(b, "git:checkout", { branch: "feature" });
  await waitUntil(
    () => b.sent.slice(mark).some((m) => m.type === "git:checkout-result"),
    "the checkout result",
  );
  expect(b.sent.slice(mark).find((m) => m.type === "git:checkout-result")).toMatchObject({ success: true, branch: "feature" });
  await expectPublished(
    b, mark, readMark, "pending-checkout.txt",
    { branch: "feature", head: featureHead, hasUpstream: false, ahead: 0 },
    "checkout",
  );
  await waitUntil(
    () => agentStatuses(b.sent, mark).some((m) => m.git?.branch === "feature"),
    "agent:status naming feature",
  );
}, 60_000);

test("git:sync push zeroes ahead and pull moves the head, both published while hidden", async () => {
  await initTrackedRepo();
  const other = join(h.root, "other");
  await git(["clone", "--branch", "trunk", h.origin, other], h.root);
  await git(["config", "user.email", "other@antgrid.local"], other);
  await git(["config", "user.name", "Other Clone"], other);
  const b = await bootCore();

  // Push. Unread while hidden, the cache still says ahead=0, which is also
  // the answer after the push — so the head is what proves a fresh read.
  let head = await commitOutside("to-push.txt");
  await writeWithheld(b, "pending-push.txt");
  let readMark = b.reads.length;
  let mark = verb(b, "git:sync", { op: "push" });
  await waitUntil(
    () => b.sent.slice(mark).some((m) => m.type === "git:sync-result" && m.op === "push"),
    "the push result",
  );
  expect(b.sent.slice(mark).find((m) => m.type === "git:sync-result")).toMatchObject({ success: true, branch: "trunk" });
  expect(await gitOut(["rev-parse", "trunk"], h.origin)).toBe(head);
  await expectPublished(b, mark, readMark, "pending-push.txt", { head, ahead: 0, behind: 0, hasUpstream: true }, "push");

  // Make the push's ahead=0 something a read had to earn: one more outside
  // commit, read through a sync-status, shows ahead=1 first.
  head = await commitOutside("to-push-2.txt");
  mark = verb(b, "git:sync-status", {});
  await waitUntil(() => syncStates(b.sent, mark).some((m) => m.head === head && m.ahead === 1), "ahead=1 before the second push");
  readMark = b.reads.length;
  await writeWithheld(b, "pending-push-2.txt");
  mark = verb(b, "git:sync", { op: "push" });
  await expectPublished(b, mark, readMark, "pending-push-2.txt", { head, ahead: 0 }, "second push");

  // Pull: someone else pushes; the pull fast-forwards onto it.
  await git(["pull", "--ff-only"], other);
  const pushed = await commitOutside("from-other.txt", other);
  await git(["push", "origin", "trunk"], other);
  await writeWithheld(b, "pending-pull.txt");
  readMark = b.reads.length;
  mark = verb(b, "git:sync", { op: "pull" });
  await waitUntil(
    () => b.sent.slice(mark).some((m) => m.type === "git:sync-result" && m.op === "pull"),
    "the pull result",
  );
  expect(b.sent.slice(mark).find((m) => m.type === "git:sync-result")).toMatchObject({ success: true });
  await expectPublished(b, mark, readMark, "pending-pull.txt", { head: pushed, ahead: 0, behind: 0 }, "pull");
}, 60_000);

test("git:sync-status publishes a fresh picture, and answers again even when nothing moved", async () => {
  await initTrackedRepo();
  const b = await bootCore();

  const head = await commitOutside("outside.txt");
  await writeWithheld(b, "pending-sync-status.txt");
  const readMark = b.reads.length;
  let mark = verb(b, "git:sync-status", {});
  await expectPublished(b, mark, readMark, "pending-sync-status.txt", { head, ahead: 1, hasUpstream: true }, "sync-status");

  // It is the app's hydrator, re-sent on every (re)establish: an unchanged
  // answer must still reach the asker past the bus dedup.
  await sleep(SETTLE_MS);
  mark = verb(b, "git:sync-status", {});
  await waitUntil(() => syncStates(b.sent, mark).some((m) => m.head === head && m.ahead === 1), "the repeated sync-status answer");
}, 60_000);

test("a reconnect's resync publishes what moved while the checkout was hidden", async () => {
  await initTrackedRepo();
  const b = await bootCore();

  const head = await commitOutside("outside.txt");
  await writeWithheld(b, "pending-resync.txt");
  const readMark = b.reads.length;
  const mark = b.sent.length;
  // A second handshake on a core whose services are up is a reconnect: it
  // runs `resyncState`, not a fresh setup.
  h.core.onHandshakeComplete();
  await expectPublished(b, mark, readMark, "pending-resync.txt", { head, ahead: 1 }, "resync");
  // And the replay of what was cached goes out first, forced past the dedup,
  // so a client that has nothing gets something before the read lands.
  const first = syncStates(b.sent, mark)[0]!;
  expect(first.head).not.toBe(head);
}, 60_000);

test("a branch switch made outside a visible checkout reaches agent:status through a background read", async () => {
  await initTrackedRepo();
  // Same tip as trunk: the switch rewrites only `.git/HEAD`, so no worktree
  // watcher fires and the poll is out of reach — the git dir is all that saw it.
  await git(["branch", "other"]);
  const b = await bootCore();
  lease(b.bus, "main");
  await sleep(SETTLE_MS * 2);

  const readMark = b.reads.length;
  const mark = b.sent.length;
  await git(["switch", "other"]);
  await waitUntil(() => agentStatuses(b.sent, mark).some((m) => m.git?.branch === "other"), "agent:status naming other");
  await waitUntil(() => syncStates(b.sent, mark).some((m) => m.branch === "other"), "git:sync-state naming other");
  expect(readsOf(b.reads, b.mainKey, readMark).length).toBeGreaterThan(0);
}, 60_000);

test("a detached HEAD reports its sha, a null sync branch and the literal HEAD in agent:status", async () => {
  await initTrackedRepo();
  const b = await bootCore();
  lease(b.bus, "main");
  await sleep(SETTLE_MS * 2);

  const head = await gitOut(["rev-parse", "HEAD"]);
  const mark = b.sent.length;
  await git(["checkout", "--detach"]);
  await waitUntil(() => syncStates(b.sent, mark).some((m) => m.head === head && m.branch === null), "a detached git:sync-state");
  const sync = syncStates(b.sent, mark).findLast((m) => m.branch === null)!;
  expect(sync).toMatchObject({ head, branch: null, hasUpstream: false, hasRemote: true });
  // `rev-parse --abbrev-ref HEAD` answers "HEAD" there, and agent:status has
  // always carried that — the app reads it as "detached".
  await waitUntil(() => agentStatuses(b.sent, mark).some((m) => m.git?.branch === "HEAD"), "agent:status with branch HEAD");
}, 60_000);
