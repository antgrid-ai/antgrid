// `client:view-state` is how an app says which checkout it shows and whether
// its Git tab is up. Background git — the poll, watcher-driven reads, fetch —
// exists only for a leased checkout; everything else only marks itself dirty
// and is read once when a lease next lands on it. These tests drive a real core
// over a real repository, and observe background git through an injected
// scheduler: every edge, event and poll read goes through its `refresh`, and
// only the startup publish and user verbs read directly.
import { expect, test } from "bun:test";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { setLogLevel } from "../src/logger";
import {
  BASE_MS,
  type Booted,
  type Client,
  LOOPBACK,
  NO_POLL_MS,
  SETTLE_MS,
  SILENCE_MS,
  gitCoreHarness,
  lastSync,
  lease,
  phone,
  readsOf,
  send,
  setPaused,
  sleep,
} from "./support/git-core-harness";

setLogLevel("error");

const h = gitCoreHarness({
  tempPrefix: "antgrid-view-lease-",
  layout: "repo-beside-state",
  seed: { "antgrid.yaml": "name: view-lease\nagent:\n  tool: claude-code\n", "tracked.txt": "one\n" },
  waitMs: 5000,
  boot: {
    pollMs: BASE_MS,
    // Off unless a test is about it: a phone that has not leased YET would
    // otherwise turn legacy partway through a long test and show main.
    legacyGraceMs: 600_000,
  },
});
const { git, initRepo, initTrackedRepo, commitOutside, waitUntil, bootCore, createIsolatedSession } = h;

/** Waits until every logged read has settled and none has been requested for
 *  [quietMs], so a window opened after it starts from a still checkout. */
async function readsIdle(b: Booted, quietMs = SETTLE_MS): Promise<void> {
  let seen = b.reads.length;
  let since = Date.now();
  await waitUntil(() => {
    if (b.reads.length !== seen || b.readTimings.some((t) => t.doneAt === undefined)) {
      seen = b.reads.length;
      since = Date.now();
      return false;
    }
    return Date.now() - since >= quietMs;
  }, "background reads to go quiet", 15_000);
}

/** Waits until no fetch has run or started for [quietMs]. */
async function fetchesIdle(b: Booted, quietMs: number): Promise<void> {
  let seen = b.sched.stats.fetchesRun;
  let since = Date.now();
  await waitUntil(() => {
    if (b.fetchesInFlight() > 0 || b.sched.stats.fetchesRun !== seen) {
      seen = b.sched.stats.fetchesRun;
      since = Date.now();
      return false;
    }
    return Date.now() - since >= quietMs;
  }, "background fetches to go quiet", 15_000);
}

async function postHook(event: string): Promise<void> {
  const port = Number(readFileSync(join(h.stateDir, "api.port"), "utf8").trim());
  const res = await fetch(`http://127.0.0.1:${port}/handler-event`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    // An unknown slot belongs to main (terminalOwner's fallback).
    body: JSON.stringify({ terminalId: "t1", agent: "claude", event }),
  });
  expect(res.status).toBe(200);
}

/** A client that predates `client:view-state`. A session the manager cannot
 *  resolve stands for main. */
function legacyFocusMain(bus: MessageBus, client: Client = LOOPBACK): void {
  send(bus, createMessage("session:focus", { sessionId: "no-such-session" }), client);
}

/** Whether a `git:status` from [checkoutId] since [from] lists a path that
 *  starts with [prefix]. A prefix because an untracked directory is reported
 *  as the directory, not its files. */
function statusLists(sent: AbMessage[], checkoutId: string, prefix: string, from = 0): boolean {
  return sent.slice(from).some((m) =>
    m.type === "git:status" && m.checkoutId === checkoutId && m.files.some((f) => f.path.startsWith(prefix)),
  );
}

function syncHeads(sent: AbMessage[], checkoutId: string, from = 0): (string | null | undefined)[] {
  return sent.slice(from).flatMap((m) =>
    m.type === "git:sync-state" && m.checkoutId === checkoutId ? [m.head] : [],
  );
}

/** Fails if [prefix] reaches [checkoutId]'s `git:status` within [ms]. */
async function expectWithheld(sent: AbMessage[], checkoutId: string, prefix: string, from: number, ms = SILENCE_MS) {
  await sleep(ms);
  expect(statusLists(sent, checkoutId, prefix, from)).toBe(false);
}

test("a checkout nobody shows is read once at startup, then spends no git", async () => {
  await initRepo();
  const { sent, reads, mainKey } = await bootCore();
  // The startup read is direct, never queued as background work.
  expect(readsOf(reads, mainKey)).toEqual([]);

  // Moves the worktree, the index and HEAD: every watcher fires, and a read
  // would change both frames. None may happen while nothing is visible.
  const mark = sent.length;
  const head = await commitOutside("outside.txt");
  await sleep(SILENCE_MS);
  expect(syncHeads(sent, "main", mark)).not.toContain(head);
  expect(sent.slice(mark).filter((m) => m.type === "git:status" && m.checkoutId === "main")).toEqual([]);
  expect(reads).toEqual([]);
}, 60_000);

test("a lease on a checkout that moved while hidden reads it once, at once", async () => {
  await initRepo();
  // The poll and the edge's age test are both out of reach, so only the dirty
  // mark can make the lease edge read.
  const { bus, sent, reads, mainKey } = await bootCore({ pollMs: NO_POLL_MS });
  // The worktree watcher marks the checkout dirty as it arms (a file written
  // before the watch existed is seen by nothing else), so the first lease
  // reads. It also gives startGitTracking time to start watching the git dir.
  lease(bus, "main");
  await waitUntil(() => readsOf(reads, mainKey, 0, "edge").length > 0, "the first lease's edge read");
  await sleep(SETTLE_MS);
  lease(bus, null);
  await sleep(SETTLE_MS);

  // Control: a lease on a checkout that was just read and has not moved buys
  // nothing — so a read on the last lease below is the dirty mark's doing.
  let readMark = reads.length;
  lease(bus, "main");
  await sleep(SETTLE_MS);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);
  lease(bus, null);

  // An existing file, so the checkout's root directory keeps its mtime: a
  // root that moved unreported would buy the edge a second, tree-revalidation
  // read, and this asserts the edge alone.
  const mark = sent.length;
  const head = await commitOutside("tracked.txt");
  await sleep(SETTLE_MS);
  expect(syncHeads(sent, "main", mark)).not.toContain(head);

  readMark = reads.length;
  lease(bus, "main");
  await waitUntil(() => syncHeads(sent, "main", mark).includes(head), "the hidden commit's head", 3000);
  await sleep(SETTLE_MS);
  expect(readsOf(reads, mainKey, readMark)).toEqual([{ key: mainKey, priority: "edge" }]);
}, 60_000);

test("moving a lease between main and an isolated checkout moves the background git with it", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore();
  const isolated = await createIsolatedSession(bus, sent);

  lease(bus, "main");
  await sleep(SETTLE_MS);

  // Both checkouts move. Only the leased one may be read.
  let mark = sent.length;
  let readMark = reads.length;
  writeFileSync(join(isolated.path, "isolated-change.txt"), "x\n");
  await git(["add", "isolated-change.txt"], isolated.path);
  writeFileSync(join(h.repo, "main-live.txt"), "x\n");
  await waitUntil(() => statusLists(sent, "main", "main-live.txt", mark), "main's change while leased");
  await expectWithheld(sent, isolated.checkoutId, "isolated-change.txt", mark);
  expect(readsOf(reads, isolated.key, readMark)).toEqual([]);
  expect(readsOf(reads, mainKey, readMark).length).toBeGreaterThan(0);

  readMark = reads.length;
  lease(bus, isolated.checkoutId);
  // Nothing read this checkout until now, so only the edge can deliver this.
  await waitUntil(
    () => statusLists(sent, isolated.checkoutId, "isolated-change.txt", mark),
    "the isolated checkout's change after the lease moved to it",
    3000,
  );
  expect(readsOf(reads, isolated.key, readMark, "edge").length).toBeGreaterThan(0);

  await sleep(SETTLE_MS);
  mark = sent.length;
  readMark = reads.length;
  writeFileSync(join(h.repo, "main-hidden.txt"), "x\n");
  await expectWithheld(sent, "main", "main-hidden.txt", mark);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);

  lease(bus, "main");
  await waitUntil(() => statusLists(sent, "main", "main-hidden.txt", mark), "main's change after the lease came back", 3000);
}, 90_000);

test("a paused client's lease shows nothing, and resuming restores it", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore();
  lease(bus, "main");
  await sleep(SETTLE_MS);

  setPaused(bus, true);
  // A read already queued when the pause landed may still finish.
  await sleep(SETTLE_MS);
  const mark = sent.length;
  const readMark = reads.length;
  writeFileSync(join(h.repo, "while-paused.txt"), "x\n");
  await expectWithheld(sent, "main", "while-paused.txt", mark);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);

  // No new lease: the app sends only this frame on a foreground inside one
  // live connection, so the lease on record must count again by itself.
  setPaused(bus, false);
  await waitUntil(() => statusLists(sent, "main", "while-paused.txt", mark), "the change made while paused", 3000);

  // A lease that changes while its client is paused is recorded but shows
  // nothing until the resume, which then applies the NEW lease. Each edge read
  // is requested inside the dispatch, so it is checked synchronously.
  lease(bus, null);
  await sleep(SETTLE_MS);
  setPaused(bus, true);
  // Owes main a read, so a lease that counted would request one at once.
  writeFileSync(join(h.repo, "lease-while-paused.txt"), "x\n");
  await sleep(SETTLE_MS);
  const pausedMark = reads.length;
  lease(bus, "main");
  expect(readsOf(reads, mainKey, pausedMark)).toEqual([]);
  await sleep(SETTLE_MS);
  expect(readsOf(reads, mainKey, pausedMark)).toEqual([]);
  setPaused(bus, false);
  expect(readsOf(reads, mainKey, pausedMark, "edge").length).toBeGreaterThan(0);
}, 60_000);

test("a departed client's lease no longer keeps its checkout visible", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore();
  const leasedMark = reads.length;
  lease(bus, "main", false, phone("phone-a"));
  // The phone's lease is taken at all, so the silence below is its departure.
  await waitUntil(() => readsOf(reads, mainKey, leasedMark, "poll").length > 0, "a poll read under phone-a's lease");
  await sleep(SETTLE_MS);

  h.core.noteClientGone("phone-a");
  await sleep(SETTLE_MS);
  const mark = sent.length;
  const readMark = reads.length;
  writeFileSync(join(h.repo, "after-phone-a.txt"), "x\n");
  await expectWithheld(sent, "main", "after-phone-a.txt", mark);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);
}, 60_000);

test("the relay sweep drops every relay device's lease and keeps the desktop's", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore();
  const leasedMark = reads.length;
  lease(bus, "main", false, phone("phone-a"));
  lease(bus, "main", false, phone("phone-b"));
  await waitUntil(() => readsOf(reads, mainKey, leasedMark, "poll").length > 0, "a poll read under the phones' leases");
  await sleep(SETTLE_MS);

  // The anonymous "relay" key is what the transport reports when the whole
  // socket went; it stands for every device that was on it.
  h.core.noteClientGone("relay");
  await sleep(SETTLE_MS);
  let mark = sent.length;
  let readMark = reads.length;
  writeFileSync(join(h.repo, "after-sweep.txt"), "x\n");
  await expectWithheld(sent, "main", "after-sweep.txt", mark);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);

  // The desktop is not on the relay socket, so a sweep must leave it be.
  lease(bus, "main");
  await waitUntil(() => statusLists(sent, "main", "after-sweep.txt", mark), "the change once the desktop leased", 3000);
  h.core.noteClientGone("relay");
  await sleep(SETTLE_MS);
  mark = sent.length;
  readMark = reads.length;
  writeFileSync(join(h.repo, "desktop-still-looking.txt"), "x\n");
  await waitUntil(
    () => statusLists(sent, "main", "desktop-still-looking.txt", mark),
    "a change on the desktop's checkout after a second sweep",
    3000,
  );
  expect(readsOf(reads, mainKey, readMark).length).toBeGreaterThan(0);
}, 60_000);

test("a client without a lease is seen through its focus until it declares one", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore();

  legacyFocusMain(bus);
  let mark = sent.length;
  writeFileSync(join(h.repo, "legacy-focus.txt"), "x\n");
  await waitUntil(() => statusLists(sent, "main", "legacy-focus.txt", mark), "the change on the focused checkout", 3000);

  // Its first lease replaces what its focus implied, and a later focus no
  // longer implies anything.
  lease(bus, null);
  legacyFocusMain(bus);
  await sleep(SETTLE_MS);
  mark = sent.length;
  const readMark = reads.length;
  writeFileSync(join(h.repo, "after-lease.txt"), "x\n");
  await expectWithheld(sent, "main", "after-lease.txt", mark);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);
}, 60_000);

test("a malformed client:view-state is ignored", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore();
  // parseMessageFast skips the schema, so these arrive at the core as-is.
  const malformed = (fields: Record<string, unknown>) =>
    ({ ...createMessage("client:view-state", { checkoutId: null, gitTab: false }), ...fields }) as unknown as AbMessage;
  const bad = [
    malformed({ checkoutId: 42, gitTab: true }),
    malformed({ checkoutId: undefined, gitTab: true }),
    malformed({ checkoutId: "x".repeat(257), gitTab: true }),
    malformed({ checkoutId: "main", gitTab: undefined }),
    malformed({ checkoutId: "main", gitTab: "true" }),
  ];

  // Each of the last two would show main if it were taken.
  const stranger = phone("phone-a");
  for (const msg of bad) expect(() => send(bus, msg, stranger)).not.toThrow();
  await sleep(SETTLE_MS);
  let mark = sent.length;
  const readMark = reads.length;
  writeFileSync(join(h.repo, "not-shown.txt"), "x\n");
  await expectWithheld(sent, "main", "not-shown.txt", mark);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);

  // The same phone's well-formed lease IS taken, so the silence above was the
  // validation's doing, not relay frames being dropped wholesale.
  lease(bus, "main", false, stranger);
  await waitUntil(() => statusLists(sent, "main", "not-shown.txt", mark), "the change once the phone leased main", 3000);
  lease(bus, null, false, stranger);

  // Nor may one replace a good lease already on record. Every frame above
  // names something other than main, or nothing, so a taken one would hide it.
  lease(bus, "main");
  for (const msg of bad) expect(() => send(bus, msg)).not.toThrow();
  await sleep(SETTLE_MS);
  mark = sent.length;
  writeFileSync(join(h.repo, "still-shown.txt"), "x\n");
  await waitUntil(() => statusLists(sent, "main", "still-shown.txt", mark), "a change after the malformed frames", 3000);

  // 256 characters is still a checkout id: it replaces the lease on main and so
  // hides it. Only a hidden checkout gets an edge read when leased again; the
  // write makes sure that edge has something owed to it.
  lease(bus, "y".repeat(256));
  writeFileSync(join(h.repo, "behind-long-id.txt"), "x\n");
  await sleep(SETTLE_MS);
  const edgeMark = reads.length;
  lease(bus, "main");
  expect(readsOf(reads, mainKey, edgeMark, "edge").length).toBe(1);
}, 60_000);

test("an agent's turn end reads a visible checkout and only marks a hidden one", async () => {
  // `.vscode/` and `.idea/` are in the worktree watcher's default ignores but
  // not in this repository's .gitignore: git status reports what lands in
  // them, and no watcher does. Made empty up front (git does not see an empty
  // directory) so a later write inside one leaves the checkout root's mtime
  // alone — a root that moved unreported is itself a read trigger, the tree
  // revalidation on the visibility edge.
  mkdirSync(join(h.repo, ".vscode"));
  mkdirSync(join(h.repo, ".idea"));
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore({ pollMs: NO_POLL_MS });

  // With the poll out of reach and both watchers blind, only the turn end can
  // deliver these.
  lease(bus, "main");
  await sleep(SETTLE_MS);
  let mark = sent.length;
  writeFileSync(join(h.repo, ".vscode", "blind.txt"), "x\n");
  await sleep(SETTLE_MS);
  expect(statusLists(sent, "main", ".vscode", mark)).toBe(false);
  await postHook("turn_end");
  await waitUntil(() => statusLists(sent, "main", ".vscode", mark), "the blind change after turn_end", 3000);

  lease(bus, null);
  await sleep(SETTLE_MS);
  // Control: nothing marked it dirty, and it was just read, so a lease edge
  // here reads nothing — a read on the final lease is the turn end's doing.
  let readMark = reads.length;
  lease(bus, "main");
  await sleep(SETTLE_MS);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);
  lease(bus, null);
  await sleep(SETTLE_MS);

  mark = sent.length;
  readMark = reads.length;
  writeFileSync(join(h.repo, ".idea", "blind.txt"), "x\n");
  await postHook("turn_failed");
  await expectWithheld(sent, "main", ".idea", mark, SETTLE_MS * 2);
  expect(readsOf(reads, mainKey, readMark)).toEqual([]);

  lease(bus, "main");
  await waitUntil(() => statusLists(sent, "main", ".idea", mark), "the blind change on the lease edge", 3000);
  expect(readsOf(reads, mainKey, readMark, "edge").length).toBeGreaterThan(0);
}, 60_000);

test("a Git tab on any client's screen fetches; a lease without it or a legacy focus never does", async () => {
  const other = join(h.root, "other");
  await initTrackedRepo();
  await git(["clone", "--branch", "trunk", h.origin, other], h.root);
  await git(["config", "user.email", "other@antgrid.local"], other);
  await git(["config", "user.name", "Other Clone"], other);

  const FETCH_MS = 400;
  const booted = await bootCore({ fetchMs: FETCH_MS });
  const { bus, sent, reads, sched, mainKey } = booted;
  await sleep(SETTLE_MS);

  // Someone else pushes. Only a fetch can make this checkout see it.
  await commitOutside("pushed-1.txt", other);
  await git(["push", "origin", "trunk"], other);

  // Three clients show main, none with a Git tab: a legacy app through its
  // focus, and two leases. phone-b leases first so that it is iterated first
  // once it does take the Git tab, ahead of the loopback's lease without it.
  const tabPhone = phone("phone-b");
  const legacyPhone = phone("phone-c");
  const readMark = reads.length;
  lease(bus, "main", false, tabPhone);
  lease(bus, "main", false);
  legacyFocusMain(bus, legacyPhone);
  // Main is visible, so the silence below is about the Git tab alone.
  await waitUntil(() => readsOf(reads, mainKey, readMark, "poll").length > 0, "a poll read on visible main");
  await sleep(FETCH_MS * 5);
  expect(sched.stats.fetchesRun).toBe(0);
  expect(lastSync(sent, "main")?.behind).toBe(0);

  lease(bus, "main", true, tabPhone);
  await waitUntil(() => lastSync(sent, "main")?.behind === 1, "behind=1 from the edge fetch", 10_000);
  expect(sched.stats.fetchesRun).toBeGreaterThan(0);

  // The loopback restating its tab-less lease after phone-b's does not turn
  // the fetch off: the Git tab is OR'd across clients, not last-writer-wins.
  // A second push lands only through the periodic fetch: no verb, no new
  // lease that wants it.
  lease(bus, "main", false);
  await commitOutside("pushed-2.txt", other);
  await git(["push", "origin", "trunk"], other);
  await waitUntil(() => lastSync(sent, "main")?.behind === 2, "behind=2 from the periodic fetch", 10_000);

  // Dropping the last Git tab stops the fetch, though the checkout stays
  // visible. A fetch already running when it dropped may still finish, and its
  // read after it; the window opens once both have.
  lease(bus, "main", false, tabPhone);
  await fetchesIdle(booted, FETCH_MS * 3);
  await readsIdle(booted, 0);
  const fetched = sched.stats.fetchesRun;
  const behind = lastSync(sent, "main")?.behind;
  expect(behind).toBe(2);
  await commitOutside("pushed-3.txt", other);
  await git(["push", "origin", "trunk"], other);
  await sleep(FETCH_MS * 5);
  expect(sched.stats.fetchesRun).toBe(fetched);
  expect(lastSync(sent, "main")?.behind).toBe(behind);
}, 90_000);

test("visibility is the union of every unpaused client's lease and every legacy focus", async () => {
  await initRepo();
  const { bus, sent, reads, mainKey } = await bootCore();
  const isolated = await createIsolatedSession(bus, sent);
  const desk = LOOPBACK;
  const tablet = phone("phone-b");
  const legacy = phone("phone-l");
  // The poll is armed only while a checkout is visible, so a poll read after
  // [from] is what "still visible" looks like.
  const polled = (key: string, from: number, what: string) =>
    waitUntil(() => readsOf(reads, key, from, "poll").length > 0, what);

  // Two clients, two checkouts: both are shown at once.
  let mark = reads.length;
  lease(bus, "main", false, desk);
  lease(bus, isolated.checkoutId, false, tablet);
  await polled(mainKey, mark, "main polled under the desktop's lease");
  await polled(isolated.key, mark, "the isolated checkout polled under the tablet's lease");

  // One client letting go of main does not hide it from another that holds it.
  lease(bus, "main", false, tablet);
  lease(bus, null, false, desk);
  mark = reads.length;
  await polled(mainKey, mark, "main polled after the desktop's null lease");

  // Nor does one client pausing.
  lease(bus, "main", false, desk);
  setPaused(bus, true, tablet);
  mark = reads.length;
  await polled(mainKey, mark, "main polled after the tablet paused");

  // A legacy client's focus counts beside leases: main is now shown by the
  // focus alone (the tablet is paused, the desktop has moved on).
  lease(bus, isolated.checkoutId, false, desk);
  legacyFocusMain(bus, legacy);
  await sleep(SETTLE_MS);
  mark = reads.length;
  await polled(mainKey, mark, "main polled under the legacy focus alone");
  await polled(isolated.key, mark, "the isolated checkout polled under the desktop's lease");
}, 90_000);

test("a clean checkout reads on the lease edge only once its last read is older than the poll period", async () => {
  await initRepo();
  // Doubles as the age threshold. Long enough that a visible spell below
  // never reaches a poll tick, and that the controls fit inside it.
  const AGE_MS = 3000;
  const booted = await bootCore({ pollMs: AGE_MS });
  const { bus, reads, readTimings, mainKey } = booted;
  const bootedAt = Date.now();
  // The worktree watcher marks the checkout dirty as it arms, so the first
  // edge reads; that read is what leaves it clean.
  lease(bus, "main");
  await waitUntil(() => readsOf(reads, mainKey, 0, "edge").length > 0, "the first lease's edge read");
  await readsIdle(booted);
  lease(bus, null);

  // Every read applies its result between its request and its settling, so
  // these bound the checkout's last read from both sides.
  const lastRequested = () => Math.max(bootedAt, ...readTimings.map((t) => t.requestedAt));
  const lastSettled = () => Math.max(bootedAt, ...readTimings.map((t) => t.doneAt ?? Infinity));
  const expectNoEdgeRead = () => {
    expect(Date.now() - lastRequested()).toBeLessThan(AGE_MS);
    const mark = reads.length;
    lease(bus, "main");
    expect(readsOf(reads, mainKey, mark)).toEqual([]);
    lease(bus, null);
  };

  // Clean and just read: the edge reads nothing, early and late in the window.
  expectNoEdgeRead();
  await sleep(lastRequested() + AGE_MS - 700 - Date.now());
  expectNoEdgeRead();

  // Nothing moved since; only the read's age has crossed the threshold.
  await sleep(lastSettled() + AGE_MS + 100 - Date.now());
  const mark = reads.length;
  lease(bus, "main");
  expect(readsOf(reads, mainKey, mark)).toEqual([{ key: mainKey, priority: "edge" }]);
}, 60_000);

test("hiding a checkout cancels its armed debounced read and owes it to the next edge", async () => {
  await initRepo();
  // The poll and the edge's age test are both out of reach.
  const booted = await bootCore({ pollMs: NO_POLL_MS });
  const { bus, reads, mainKey } = booted;
  lease(bus, "main");
  await waitUntil(() => readsOf(reads, mainKey, 0, "edge").length > 0, "the first lease's edge read");
  await readsIdle(booted);

  // Control: clean and just read, so a hide/show cycle reads nothing — a read
  // on the final lease is owed to the cancelled one.
  let mark = reads.length;
  lease(bus, null);
  lease(bus, "main");
  expect(readsOf(reads, mainKey, mark)).toEqual([]);

  // A turn end on a visible checkout arms the debounce before its POST is
  // answered, which is what lets the hide below land inside the window.
  const armedAt = Date.now();
  await postHook("turn_end");
  lease(bus, null);
  expect(Date.now() - armedAt).toBeLessThan(200);
  mark = reads.length;
  await sleep(SETTLE_MS);
  expect(readsOf(reads, mainKey, mark)).toEqual([]);

  lease(bus, "main");
  expect(readsOf(reads, mainKey, mark)).toEqual([{ key: mainKey, priority: "edge" }]);
}, 60_000);

test("the relay sweep forgets a phone's pause and every legacy focus", async () => {
  await initRepo();
  const { bus, reads, mainKey } = await bootCore();
  const paused = phone("phone-a");
  const focused = phone("phone-b");
  legacyFocusMain(bus, paused);
  legacyFocusMain(bus, focused);
  setPaused(bus, true, paused);
  expect(h.core.clientFocusPaused("phone-a")).toBe(true);
  // phone-a is the only client that declared anything about pausing.
  expect(h.core.connState.appFocusPaused).toBe(true);
  // phone-b's focus shows main.
  const mark = reads.length;
  await waitUntil(() => readsOf(reads, mainKey, mark, "poll").length > 0, "a poll read under phone-b's focus");

  h.core.noteClientGone("relay");
  // A paused phone that left must not hold the core paused.
  expect(h.core.clientFocusPaused("phone-a")).toBeUndefined();
  expect(h.core.connState.appFocusPaused).toBe(false);
  // Owes main a read, so either edge below would request one.
  writeFileSync(join(h.repo, "after-sweep.txt"), "x\n");
  await sleep(SETTLE_MS);

  // Nor may phone-a's parked focus come back: a resume from it after the
  // sweep restores nothing. An edge read would be requested inside the
  // dispatch.
  let edgeMark = reads.length;
  setPaused(bus, false, paused);
  expect(readsOf(reads, mainKey, edgeMark)).toEqual([]);

  // And phone-b's focus went too: main is hidden, so a lease now is an edge.
  edgeMark = reads.length;
  lease(bus, "main");
  expect(readsOf(reads, mainKey, edgeMark, "edge").length).toBe(1);
}, 60_000);

test("a relay client that never leases is read as an older app showing main, once its grace runs out", async () => {
  await initRepo();
  const GRACE_MS = 400;
  const { bus, reads, mainKey } = await bootCore({ legacyGraceMs: GRACE_MS });
  const old = phone("phone-old");

  // Attached, focused on nothing: inside the grace it shows nothing.
  setPaused(bus, false, old);
  setPaused(bus, false, LOOPBACK);
  let mark = reads.length;
  await sleep(GRACE_MS / 2);
  expect(readsOf(reads, mainKey, mark, "poll")).toEqual([]);

  // Past it, main is that client's screen.
  await waitUntil(() => readsOf(reads, mainKey, mark, "poll").length > 0, "main polled for the legacy phone");

  // A lease at any point supersedes the guess.
  lease(bus, null, false, old);
  await sleep(SETTLE_MS);
  mark = reads.length;
  await sleep(SILENCE_MS);
  expect(readsOf(reads, mainKey, mark, "poll")).toEqual([]);
}, 60_000);

test("neither the desktop nor a phone that leases inside the grace is ever read as legacy", async () => {
  await initRepo();
  const GRACE_MS = 400;
  const { bus, reads, mainKey } = await bootCore({ legacyGraceMs: GRACE_MS });
  // Loopback ships with this bridge, so its silence is not age.
  setPaused(bus, false, LOOPBACK);
  const quick = phone("phone-new");
  setPaused(bus, false, quick);
  lease(bus, null, false, quick);
  const mark = reads.length;
  await sleep(GRACE_MS + SILENCE_MS);
  expect(readsOf(reads, mainKey, mark, "poll")).toEqual([]);
}, 60_000);
