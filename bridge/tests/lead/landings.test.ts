import { afterEach, describe, expect, test } from "bun:test";
import { existsSync } from "node:fs";
import { join } from "node:path";
import { cutLanding, proposeLanding, recoverLandings, settleLanding, dropEmptyProposedLanding, landingMembers } from "../../src/lead/commands/landings";
import type { LeadStoreState } from "../../src/lead/contracts";
import { LOCAL, git, makeRig, openLeadRow, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const state = () => rig.svc.state();

async function branchTask(id: string, name: string, over: Record<string, unknown> = {}) {
  const said = await rig.svc.request({ kind: "say", text: `please fix the login bug on a new branch ${name}` } as never, LOCAL);
  const msgId = String(said.messageId);
  const r = await rig.call(id, "create_task", {
    title: `Fix ${name}`, short: name, areas: [name], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" } }],
    allowedCommands: [], newBranch: { name }, ...over,
  });
  return { r, msgId, taskId: r.ok ? String((r.result as { taskId: string }).taskId) : "" };
}

describe("a new branch", () => {
  test("a draft proposes the branch without touching git", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { r, taskId } = await branchTask(id, "feat-login");
    expect(r.ok).toBe(true);
    const t = state().tasks.find((x) => x.id === taskId)!;
    const l = state().landings.find((x) => x.id === t.base!.landingId)!;
    expect(l).toMatchObject({ branch: "feat-login", state: "proposed" });
    expect(git(rig.repo, "branch", "--list", "feat-login")).toBe("");
  });

  test("starting cuts the branch at the default base, leaving HEAD and the folder alone", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await branchTask(id, "feat-login");
    const head = git(rig.repo, "rev-parse", "HEAD");
    const headRef = git(rig.repo, "symbolic-ref", "HEAD");
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    expect(git(rig.repo, "rev-parse", "refs/heads/feat-login")).toBe(head);
    expect(git(rig.repo, "symbolic-ref", "HEAD")).toBe(headRef);
    expect(git(rig.repo, "status", "--porcelain")).toBe("");
    const l = state().landings[0]!;
    expect(l).toMatchObject({ state: "open", cutSha: head });
    expect(l.cutAt).toBeDefined();
    await until(() => rig.injected.some((x) => x.text.includes("feat-login")), "branch_cut event");
  });

  test("a branch that already exists is refused when the task is created", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    git(rig.repo, "branch", "taken");
    const { r } = await branchTask(id, "taken");
    expect(r).toMatchObject({ ok: false, error: { code: "BRANCH_EXISTS" } });
  });

  test("a branch planted after the draft was made leaves the task a draft", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await branchTask(id, "feat-late");
    git(rig.repo, "branch", "feat-late", "HEAD");
    writeNewCommitOn(rig.repo, "feat-late");
    await expect(rig.svc.request({ kind: "start_task", taskId } as never, LOCAL)).rejects.toMatchObject({ code: "BRANCH_EXISTS" });
    expect(state().tasks.find((t) => t.id === taskId)!.state).toBe("draft");
  });

  test("a name that clashes by path prefix with an existing branch is refused", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    git(rig.repo, "branch", "feat");
    const { r } = await branchTask(id, "feat/login");
    expect(r).toMatchObject({ ok: false, error: { code: "BRANCH_EXISTS" } });
  });

  test("starting twice cuts once", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await branchTask(id, "feat-twice");
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const cutAt = state().landings[0]!.cutAt;
    await rig.svc.request({ kind: "set_concurrency", concurrency: 2 } as never, LOCAL);
    expect(state().landings[0]!.cutAt).toBe(cutAt);
  });

  test("two tasks on one new branch share a single landing", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const a = await branchTask(id, "feat-shared");
    const b = await branchTask(id, "feat-shared");
    expect(b.r.ok).toBe(true);
    expect(state().landings).toHaveLength(1);
    expect(landingMembers(state(), state().landings[0]!.id).map((t) => t.id).sort()).toEqual([a.taskId, b.taskId].sort());
  });

  test("an invalid name is refused", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    for (const name of ["bad name", "-dash", "a..b", "antgrid/x", "lead"]) {
      const { r } = await branchTask(id, name);
      expect(r).toMatchObject({ ok: false, error: { code: "BRANCH_NAME_INVALID" } });
    }
  });

  test("discarding the only draft on a proposed branch removes the proposal", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await branchTask(id, "feat-gone");
    await rig.svc.request({ kind: "discard_draft", taskId } as never, LOCAL);
    expect(state().landings).toHaveLength(0);
  });
});

function writeNewCommitOn(repo: string, branch: string) {
  const { writeFileSync } = require("node:fs") as typeof import("node:fs");
  const dir = join(repo, ".wt-other");
  git(repo, "worktree", "add", "-q", dir, branch);
  writeFileSync(join(dir, "z.txt"), "z\n");
  git(dir, "add", ".");
  git(dir, "-c", "user.email=t@e.com", "-c", "user.name=t", "commit", "-q", "-m", "other");
  git(repo, "worktree", "remove", "--force", dir);
  expect(existsSync(dir)).toBe(false);
}

describe("settling a landing", () => {
  function snap(): { d: LeadStoreState; landingId: string; ids: string[] } {
    const d = structuredClone(state()) as LeadStoreState;
    const landingId = d.landings[0]!.id;
    return { d, landingId, ids: d.tasks.filter((t) => t.base?.landingId === landingId).map((t) => t.id) };
  }

  async function open2() {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await branchTask(id, "feat-settle");
    await branchTask(id, "feat-settle");
    const first = state().tasks[0]!;
    await rig.svc.request({ kind: "start_task", taskId: first.id } as never, LOCAL);
    expect(state().landings[0]!.state).toBe("open");
  }

  test("ready needs every member finished and one merged; reopening goes back to open", async () => {
    await open2();
    const { d, landingId, ids } = snap();
    const [a, b] = ids.map((i) => d.tasks.find((t) => t.id === i)!);
    a!.state = "done";
    a!.integration = { base: "feat-settle", mergedSha: "abc" } as never;
    expect(settleLanding(d, landingId, 10)).toEqual({});
    b!.state = "cancelled";
    expect(settleLanding(d, landingId, 11)).toEqual({ ready: "feat-settle" });
    expect(d.landings[0]).toMatchObject({ state: "ready", readyAt: 11 });
    expect(settleLanding(d, landingId, 12)).toEqual({});
    b!.state = "working";
    settleLanding(d, landingId, 13);
    expect(d.landings[0]!.state).toBe("open");
    expect(d.landings[0]!.readyAt).toBeUndefined();
  });

  test("a branch nobody merged into is never ready", async () => {
    await open2();
    const { d, landingId, ids } = snap();
    for (const i of ids) d.tasks.find((t) => t.id === i)!.state = "cancelled";
    expect(settleLanding(d, landingId, 10)).toEqual({});
    expect(d.landings[0]!.state).toBe("open");
  });

  test("a publishing or published landing is not settled again", async () => {
    await open2();
    const { d, landingId } = snap();
    d.landings[0]!.state = "published";
    expect(settleLanding(d, landingId, 10)).toEqual({});
    expect(d.landings[0]!.state).toBe("published");
  });

  test("a proposed landing with no members is dropped, one with members is kept", async () => {
    await open2();
    const { d, landingId } = snap();
    d.landings[0]!.state = "proposed";
    dropEmptyProposedLanding(d, landingId);
    expect(d.landings).toHaveLength(1);
    d.tasks = [];
    dropEmptyProposedLanding(d, landingId);
    expect(d.landings).toHaveLength(0);
  });

  test("proposeLanding reuses a branch and refuses one that has a pull request", async () => {
    await open2();
    const { d, landingId } = snap();
    expect(proposeLanding(d, { name: "feat-settle", from: "development", at: 1 })).toBe(landingId);
    d.landings[0]!.state = "publishing";
    expect(() => proposeLanding(d, { name: "feat-settle", from: "development", at: 1 })).toThrow();
  });
});

describe("cutting", () => {
  const ctxOf = () => (rig.svc as unknown as { ctx: Parameters<typeof cutLanding>[0] }).ctx;

  test("two starts on one branch at once cut it once and both go on", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await branchTask(id, "feat-race");
    const landingId = state().landings[0]!.id;
    const both = await Promise.all([cutLanding(ctxOf(), landingId), cutLanding(ctxOf(), landingId)]);
    expect(both.filter((r) => r.created)).toHaveLength(1);
    expect(state().landings[0]).toMatchObject({ state: "open", cutSha: git(rig.repo, "rev-parse", "HEAD") });
  });

  test("a restart adopts a cut that reached git and rolls back one that did not", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await branchTask(id, "feat-made");
    await branchTask(id, "feat-lost");
    const head = git(rig.repo, "rev-parse", "HEAD");
    await ctxOf().mutate((d) => {
      for (const l of d.landings) {
        l.state = "cutting";
        l.fromSha = head;
      }
    });
    git(rig.repo, "branch", "feat-made", head);
    await recoverLandings(ctxOf());
    const by = (b: string) => state().landings.find((l) => l.branch === b)!;
    expect(by("feat-made")).toMatchObject({ state: "open", cutSha: head });
    expect(by("feat-lost").state).toBe("proposed");
    expect(git(rig.repo, "branch", "--list", "feat-lost")).toBe("");
  });
});
