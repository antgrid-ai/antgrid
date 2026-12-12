// Background git runs only for a checkout some client shows. These tests drive
// clients that predate `client:view-state`: for them a `session:focus` is the
// declaration, so the focused session's checkout is the one that is visible.
import { expect, test } from "bun:test";
import { existsSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { repositoryKey } from "../src/worktrees/checkout-owner";
import { setLogLevel } from "../src/logger";
import {
  BASE_MS,
  DELIVERY_MS,
  SILENCE_MS,
  gitCoreHarness,
  readsOf,
  setPaused,
  sleep,
} from "./support/git-core-harness";

setLogLevel("error");

const h = gitCoreHarness({
  tempPrefix: "antgrid-git-poll-",
  layout: "state-inside-repo",
  seed: { "antgrid.yaml": "name: git-poll\nagent:\n  tool: claude-code\n", "tracked.txt": "one\n" },
  waitMs: 5000,
  boot: { pollMs: BASE_MS, startupFrame: "agent:status" },
});
const { git, initRepo, waitUntil, bootCore } = h;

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

/** The runtime's startup `git:status` is the one read it gets without anyone
 *  looking; waiting on it puts every later window after startup. */
function createIsolatedSession(bus: MessageBus, sent: AbMessage[], name?: string) {
  return h.createIsolatedSession(bus, sent, { name, startupFrame: "git:status" });
}

function focus(bus: MessageBus, sessionId: string): void {
  bus.dispatchInbound(createMessage("session:focus", { sessionId }), "control", "loopback");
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
    writeFileSync(join(h.repo, "main-only.txt"), "x\n");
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
    const mainKey = repositoryKey(h.repo);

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
  const mainKey = repositoryKey(h.repo);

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
