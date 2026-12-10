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
import { expect, test } from "bun:test";
import { rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { createMessage, type AbMessage } from "../src/protocol";
import { setLogLevel } from "../src/logger";
import { type Booted, NO_POLL_MS, gitCoreHarness, lease, sleep } from "./support/git-core-harness";

setLogLevel("error");

/** How long the scheduler must sit idle before a window may open on it. */
const READS_QUIET_MS = 300;

const h = gitCoreHarness({
  tempPrefix: "antgrid-git-fresh-",
  layout: "state-inside-repo",
  seed: { "antgrid.yaml": "name: git-freshness\n" },
  // Well under the 10s poll: passing on the poll's back would prove nothing.
  waitMs: 4000,
  boot: { startupFrame: "agent:status" },
});
const { git, gitOut, initRepo, waitUntil, bootCore } = h;

/** Waits until every background read the scheduler has accepted has run and
 *  published. Hiding a checkout cancels a debounced read that has not yet
 *  reached the scheduler, but one already queued or running there still runs
 *  and still sends, so a window opened before this would catch its frame. */
async function settleReads(b: Booted): Promise<void> {
  await waitUntil(
    () => b.readsInFlight() === 0 && Date.now() - b.lastReadActivityAt() >= READS_QUIET_MS,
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
  const booted = await bootCore({ pollMs: NO_POLL_MS });
  const { bus, sent, reads } = booted;
  await waitUntil(() => startupReadLanded(sent), "the startup read");
  // The user is on this checkout while its agent works.
  lease(bus, "main", false);
  // The lease edge may itself read. Once that has landed, with the poll out of
  // reach and no Git tab (so no fetch), nothing in the background is due —
  // which leaves the worktree watcher as the only thing that can move the view.
  await settleReads(booted);
  expect(gitStatusPaths(sent)).not.toContain("written-by-the-agent.ts");
  const mark = reads.length;

  writeFileSync(join(h.repo, "written-by-the-agent.ts"), "export const x = 1;\n");

  await waitUntil(
    () => gitStatusPaths(sent).includes("written-by-the-agent.ts"),
    "the new file in git:status",
    10_000,
  );
  // Named, so a regression that routed the write through an edge instead of
  // the watcher's debounced read could not pass for this one.
  expect(reads.slice(mark).map((r) => r.priority)).toContain("event");
}, 30_000);

test("a tree snapshot request answers with git status too", async () => {
  await initRepo();
  const booted = await bootCore();
  const { bus, sent } = booted;
  await waitUntil(() => sent.some((m) => m.type === "git:status"), "the first git:status");

  lease(bus, "main", true);
  writeFileSync(join(h.repo, "changed-while-away.ts"), "export const y = 2;\n");
  await waitUntil(
    () => gitStatusPaths(sent).includes("changed-while-away.ts"),
    "the new file in git:status",
  );
  // The user leaves. Then let every read the write already handed the
  // scheduler land, so what the request does below is the only thing left
  // that could move the status.
  lease(bus, null, false);
  await settleReads(booted);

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

  await waitUntil(
    () => sent.some((m) => m.type === "file:tree:children"),
    "the root listing",
  );
  await waitUntil(
    () => stagedPaths(sent).includes("changed-while-away.ts"),
    "the staged file in git:status after the root request",
  );
}, 30_000);

test("a commit made outside the app reaches git:sync-state on the next refreshing request", async () => {
  await initRepo();
  // Written before the core boots, so its one startup read already lists it
  // and no lease is needed to get there.
  writeFileSync(join(h.repo, "committed-outside.ts"), "export const c = 1;\n");
  const { bus, sent } = await bootCore({ pollMs: NO_POLL_MS });
  await waitUntil(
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
  await waitUntil(() => syncStateAt(sent, mark, head), "git:sync-state at the new HEAD");
  await waitUntil(
    () =>
      sent.slice(mark).some((m) => m.type === "git:status")
      && !gitStatusPaths(sent).includes("committed-outside.ts"),
    "a git:status without the committed file",
  );
});

test("with the checkout on screen, a commit made outside reaches git:sync-state with no request", async () => {
  await initRepo();
  const { bus, sent } = await bootCore({ pollMs: NO_POLL_MS });
  await waitUntil(() => sent.some((m) => m.type === "git:sync-state"), "the startup git:sync-state");
  lease(bus, "main", false);
  // The git-dir watcher is armed off its own `git rev-parse`, started beside
  // the startup read; this margin keeps the commit below from beating it.
  await sleep(500);

  const mark = sent.length;
  // Empty, so the only thing it changes is the git dir: the worktree watcher
  // sees nothing, and the poll is out of reach — only watching `.git` itself
  // can explain the frame.
  await git(["commit", "--allow-empty", "-m", "from a terminal"]);
  const head = await gitOut(["rev-parse", "HEAD"]);

  await waitUntil(() => syncStateAt(sent, mark, head), "git:sync-state at the new HEAD");
});

test("a FAILED discard still refreshes the Git view", async () => {
  writeFileSync(join(h.repo, "tracked.ts"), "export const kept = 1;\n");
  await initRepo();
  const booted = await bootCore();
  const { bus, sent } = booted;
  await waitUntil(() => sent.some((m) => m.type === "git:status"), "the first git:status");
  // The user has the Git view up, which is what shows them the staged file
  // they are about to discard.
  lease(bus, "main", true);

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
  rmSync(join(h.repo, ".git", "objects", blob.slice(0, 2), blob.slice(2)), { force: true });

  writeFileSync(join(h.repo, "staged.ts"), "export const z = 3;\n");
  await git(["add", "staged.ts"]);
  rmSync(join(h.repo, "tracked.ts"), { force: true });
  await waitUntil(() => stagedPaths(sent).includes("staged.ts"), "the staged file");

  // The git-dir watcher sees the reset's index write, so with the lease still
  // held a watcher-driven read could stand in for the handler's own refresh.
  // Releasing it cancels a debounced read not yet handed to the scheduler, but
  // not one the scheduler already holds: a queued read that only starts after
  // the reset would report it exactly as the handler's refresh does. Settling
  // leaves the handler as the only thing that can re-read this checkout.
  lease(bus, null, false);
  await settleReads(booted);
  const before = sent.filter((m) => m.type === "git:status").length;

  bus.dispatchInbound(
    createMessage("git:discard", {
      projectId: h.core.projectId,
      files: ["staged.ts", "tracked.ts"],
      includeStaged: true,
    }),
    "control",
    "loopback",
  );

  await waitUntil(
    () => sent.some((m) => m.type === "git:discard-result" && m.success === false),
    "the failed discard result",
  );
  // Content-checked as well as counted, so a stray refresh cannot stand in for
  // the one that carries the reset.
  await waitUntil(
    () =>
      sent.filter((m) => m.type === "git:status").length > before &&
      !stagedPaths(sent).includes("staged.ts"),
    "a git:status refresh, behind the failed discard, without the reset file staged",
  );
  expect(gitStatusPaths(sent)).toContain("staged.ts");
}, 30_000);
