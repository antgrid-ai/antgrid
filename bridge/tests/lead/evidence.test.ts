import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, linkSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { EVIDENCE_CHUNK_BYTES, EVIDENCE_FILE_MAX_BYTES, EVIDENCE_TASK_MAX_BYTES } from "../../src/lead/contracts";
import {
  copyCitedEvidence,
  ensureEvidenceInbox,
  evidenceInboxDir,
  evidenceInboxRoot,
  evidenceStoreDir,
  readEvidenceChunk,
  removeEvidenceFiles,
  removeEvidenceInbox,
  sweepEvidence,
} from "../../src/lead/evidence";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig | undefined;
const dirs: string[] = [];
afterEach(() => {
  rig?.cleanup();
  rig = undefined;
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

const temp = (): string => {
  const d = mkdtempSync(join(tmpdir(), "antgrid-evidence-test-"));
  dirs.push(d);
  return d;
};

const codeOf = async (p: Promise<unknown>): Promise<string | undefined> => {
  try {
    await p;
    return "ok";
  } catch (err) {
    return (err as { code?: string }).code;
  }
};

describe("copyCitedEvidence", () => {
  const copy = (cited: string, roots: string[], store: string, over: { taskBytesSoFar?: number } = {}) =>
    copyCitedEvidence({ cited, roots, storeDir: store, taskBytesSoFar: over.taskBytesSoFar ?? 0, at: 5 });

  test("a relative path resolves against a root and the copy survives deleting the source", async () => {
    const root = temp();
    const store = join(temp(), "store");
    mkdirSync(join(root, "out"));
    writeFileSync(join(root, "out", "test.log"), "all green\n");
    const ev = await copy("out/test.log", [root], store);
    expect(ev).toMatchObject({ name: "test.log", cited: "out/test.log", bytes: 10, mediaType: "text/plain", at: 5 });
    rmSync(join(root, "out"), { recursive: true });
    const chunk = await readEvidenceChunk(store, ev, 0);
    expect(Buffer.from(chunk.data, "base64").toString()).toBe("all green\n");
    expect(chunk).toMatchObject({ eof: true, size: 10 });
  });

  test("an absolute path inside a root works, and the second root is tried for a relative one", async () => {
    const a = temp();
    const b = temp();
    const store = join(temp(), "store");
    writeFileSync(join(b, "shot.png"), Buffer.from([1, 2, 3]));
    expect((await copy(join(b, "shot.png"), [a, b], store)).mediaType).toBe("image/png");
    expect((await copy("shot.png", [a, b], store)).name).toBe("shot.png");
  });

  test("a path outside every root is refused whether or not it exists", async () => {
    const root = temp();
    const other = temp();
    const store = join(temp(), "store");
    writeFileSync(join(other, "x.log"), "x");
    expect(await codeOf(copy(join(other, "x.log"), [root], store))).toBe("EVIDENCE_NOT_ALLOWED");
    expect(await codeOf(copy(join(other, "missing.log"), [root], store))).toBe("EVIDENCE_NOT_ALLOWED");
    expect(await codeOf(copy("../x.log", [root], store))).toBe("EVIDENCE_NOT_ALLOWED");
  });

  test("a missing file inside a root is not found", async () => {
    const root = temp();
    expect(await codeOf(copy("nope.log", [root], join(temp(), "s")))).toBe("EVIDENCE_NOT_FOUND");
    expect(await codeOf(copy("nope.log", [join(root, "gone")], join(temp(), "s")))).toBe("EVIDENCE_NOT_FOUND");
  });

  test("a symlink is refused, and so is a file reached through a link that leaves the root", async () => {
    const root = temp();
    const outside = temp();
    writeFileSync(join(outside, "real.log"), "secret-ish");
    try {
      symlinkSync(join(outside, "real.log"), join(root, "link.log"), "file");
      symlinkSync(outside, join(root, "dir"), "junction");
    } catch {
      return; // symlinks need a privilege on this machine
    }
    const store = join(temp(), "s");
    expect(await codeOf(copy("link.log", [root], store))).toBe("EVIDENCE_NOT_ALLOWED");
    expect(await codeOf(copy("dir/real.log", [root], store))).toBe("EVIDENCE_NOT_ALLOWED");
    expect(existsSync(store) ? readdirSync(store) : []).toEqual([]);
  });

  test("anything under .git is refused", async () => {
    const root = temp();
    mkdirSync(join(root, ".git"));
    writeFileSync(join(root, ".git", "config.log"), "x");
    expect(await codeOf(copy(".git/config.log", [root], join(temp(), "s")))).toBe("EVIDENCE_NOT_ALLOWED");
  });

  test("control characters in the path are refused", async () => {
    const root = temp();
    expect(await codeOf(copy("a\u0007b.log", [root], join(temp(), "s")))).toBe("EVIDENCE_NOT_ALLOWED");
    expect(await codeOf(copy("a\0b.log", [root], join(temp(), "s")))).toBe("EVIDENCE_NOT_ALLOWED");
  });

  test("denied names and extensions are refused", async () => {
    const root = temp();
    const store = join(temp(), "s");
    for (const name of [".env.log", "My-Secret.txt", "credentials.json", "api_token.log", "password.txt", "id_rsa.txt", "id_ed25519.log"]) {
      writeFileSync(join(root, name), "x");
      expect(await codeOf(copy(name, [root], store))).toBe("EVIDENCE_NOT_ALLOWED");
    }
    for (const name of ["run.sh", "app.exe", "noext", "data.zip"]) {
      writeFileSync(join(root, name), "x");
      expect(await codeOf(copy(name, [root], store))).toBe("EVIDENCE_NOT_ALLOWED");
    }
    writeFileSync(join(root, "UPPER.LOG"), "x");
    expect((await copy("UPPER.LOG", [root], store)).name).toBe("UPPER.LOG");
  });

  test("a folder is not a file", async () => {
    const root = temp();
    mkdirSync(join(root, "dir.log"));
    expect(await codeOf(copy("dir.log", [root], join(temp(), "s")))).toBe("EVIDENCE_NOT_ALLOWED");
  });

  test("the file cap and the task cap both refuse with EVIDENCE_TOO_LARGE", async () => {
    const root = temp();
    const store = join(temp(), "s");
    writeFileSync(join(root, "big.log"), Buffer.alloc(EVIDENCE_FILE_MAX_BYTES + 1));
    expect(await codeOf(copy("big.log", [root], store))).toBe("EVIDENCE_TOO_LARGE");
    writeFileSync(join(root, "ok.log"), "12345");
    expect(await codeOf(copy("ok.log", [root], store, { taskBytesSoFar: EVIDENCE_TASK_MAX_BYTES - 4 }))).toBe("EVIDENCE_TOO_LARGE");
    expect((await copy("ok.log", [root], store, { taskBytesSoFar: EVIDENCE_TASK_MAX_BYTES - 5 })).bytes).toBe(5);
    expect(readdirSync(store).filter((f) => f.endsWith(".tmp"))).toEqual([]);
  });

  test("a symlink is refused even when it points inside the root", async () => {
    const root = temp();
    writeFileSync(join(root, "real.log"), "x");
    try {
      symlinkSync(join(root, "real.log"), join(root, "link.log"), "file");
    } catch {
      return; // symlinks need a privilege on this machine
    }
    expect(await codeOf(copy("link.log", [root], join(temp(), "s")))).toBe("EVIDENCE_NOT_ALLOWED");
    expect((await copy("real.log", [root], join(temp(), "s"))).name).toBe("real.log");
  });

  test("a hard link to a file outside the root is refused", async () => {
    const root = temp();
    const outside = temp();
    writeFileSync(join(outside, "host.json"), "{\"secret\":1}");
    linkSync(join(outside, "host.json"), join(root, "proof.json"));
    const store = join(temp(), "s");
    expect(await codeOf(copy("proof.json", [root], store))).toBe("EVIDENCE_NOT_ALLOWED");
    expect(existsSync(store) ? readdirSync(store) : []).toEqual([]);
  });

  test("a name too long to keep whole keeps its extension, so the copy can still be read and removed", async () => {
    const root = temp();
    const store = join(temp(), "s");
    const long = `${"a".repeat(206)}.log`;
    writeFileSync(join(root, long), "long");
    const ev = await copy(long, [root], store);
    expect(ev.name.length).toBeLessThanOrEqual(200);
    expect(ev.name.endsWith(".log")).toBe(true);
    expect(Buffer.from((await readEvidenceChunk(store, ev, 0)).data, "base64").toString()).toBe("long");
    await removeEvidenceFiles(store, [ev]);
    expect(readdirSync(store)).toEqual([]);
  });

  test("an inbox that is a link is not made a root, nor used as one", async () => {
    const taskId = `link-${Date.now()}`;
    const inbox = evidenceInboxDir("p", taskId);
    const outside = temp();
    writeFileSync(join(outside, "host.json"), "{}");
    mkdirSync(dirname(inbox), { recursive: true });
    try {
      symlinkSync(outside, inbox, "junction");
    } catch {
      return; // links need a privilege on this machine
    }
    try {
      expect(await evidenceInboxRoot("p", taskId)).toBeUndefined();
      await expect(ensureEvidenceInbox("p", taskId)).rejects.toThrow();
    } finally {
      rmSync(inbox, { force: true, recursive: true });
    }
    expect(existsSync(join(outside, "host.json"))).toBe(true);
  });

  test.skipIf(process.platform === "win32")("the inbox and its parent are made for this user alone", async () => {
    const inbox = await ensureEvidenceInbox("p", `mode-${Date.now()}`);
    try {
      expect(statSync(inbox).mode & 0o777).toBe(0o700);
      expect(statSync(dirname(inbox)).mode & 0o777).toBe(0o700);
    } finally {
      rmSync(inbox, { recursive: true, force: true });
    }
  });

  test("a file in the evidence inbox is a root of its own", async () => {
    const inbox = await ensureEvidenceInbox("proj", "task-1");
    try {
      writeFileSync(join(inbox, "out.txt"), "hi");
      const store = join(temp(), "s");
      expect((await copy(join(inbox, "out.txt"), [inbox], store)).bytes).toBe(2);
      expect(inbox).toBe(evidenceInboxDir("proj", "task-1"));
    } finally {
      await removeEvidenceInbox("proj", "task-1");
    }
    expect(existsSync(inbox)).toBe(false);
  });
});

describe("readEvidenceChunk", () => {
  test("a file larger than a chunk is served in pieces that join to the original", async () => {
    const root = temp();
    const store = join(temp(), "s");
    const bytes = Buffer.alloc(EVIDENCE_CHUNK_BYTES * 2 + 17);
    for (let i = 0; i < bytes.length; i++) bytes[i] = i % 251;
    writeFileSync(join(root, "big.out"), bytes);
    const ev = await copyCitedEvidence({ cited: "big.out", roots: [root], storeDir: store, taskBytesSoFar: 0, at: 1 });
    const parts: Buffer[] = [];
    let offset = 0;
    for (;;) {
      const c = await readEvidenceChunk(store, ev, offset);
      const part = Buffer.from(c.data, "base64");
      expect(part.length).toBeLessThanOrEqual(EVIDENCE_CHUNK_BYTES);
      parts.push(part);
      offset += part.length;
      if (c.eof) break;
    }
    expect(Buffer.concat(parts).equals(bytes)).toBe(true);
  });

  test("an id that is not a stored file is not found, never a path", async () => {
    const store = temp();
    const ev = { id: "../escape", name: "x.log", cited: "x", bytes: 1, mediaType: "text/plain", at: 1 };
    expect(await codeOf(readEvidenceChunk(store, ev, 0))).toBe("EVIDENCE_NOT_FOUND");
    expect(await codeOf(readEvidenceChunk(store, { ...ev, id: "deadbeef" }, 0))).toBe("EVIDENCE_NOT_FOUND");
  });
});

describe("sweepEvidence", () => {
  test("removes folders of tasks that are gone and files no goal references", async () => {
    const ab = temp();
    const store = (t: string) => evidenceStoreDir(ab, "p", t);
    mkdirSync(store("keep"), { recursive: true });
    mkdirSync(store("gone"), { recursive: true });
    writeFileSync(join(store("keep"), "aaaa1111.log"), "kept");
    writeFileSync(join(store("keep"), "bbbb2222.log"), "orphan");
    writeFileSync(join(store("keep"), "cccc3333.log.tmp"), "half");
    writeFileSync(join(store("gone"), "dddd4444.log"), "x");
    await sweepEvidence(ab, "p", new Map([["keep", new Set(["aaaa1111"])]]), 0);
    expect(readdirSync(store("keep"))).toEqual(["aaaa1111.log"]);
    expect(existsSync(store("gone"))).toBe(false);
  });

  test("spares files young enough to belong to a call still in flight", async () => {
    const ab = temp();
    const dir = evidenceStoreDir(ab, "p", "t");
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "aaaa1111.log"), "fresh");
    writeFileSync(join(dir, "bbbb2222.log"), "old");
    const old = new Date(Date.now() - 3_600_000);
    utimesSync(join(dir, "bbbb2222.log"), old, old);
    await sweepEvidence(ab, "p", new Map([["t", new Set()]]));
    expect(readdirSync(dir)).toEqual(["aaaa1111.log"]);
  });

  test("a project with no evidence folder is a no-op", async () => {
    await sweepEvidence(temp(), "p", new Map());
  });
});

// ---------------------------------------------------------------------------
// mark_goal_done and the goal lifecycle
// ---------------------------------------------------------------------------

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);

async function evidenceTask(opts: { needsEvidence?: boolean } = {}) {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug and show me the test log" } as never, LOCAL);
  const msgId = String(said.messageId);
  const made = await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [
      {
        title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" },
        expects: "the test log as a file", ...(opts.needsEvidence === false ? {} : { needsEvidence: true }),
      },
      { title: "Second", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" }, expects: "a line saying it was checked" },
    ],
  });
  if (!made.ok) throw new Error(`create_task refused: ${JSON.stringify(made)}`);
  const taskId = String((made.result as { taskId: string }).taskId);
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const started = await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  if (!started.ok) throw new Error(`start_worker refused: ${JSON.stringify(started)}`);
  const worker = rig.svc.state().workers[0]!;
  const task = () => rig!.svc.state().tasks.find((t) => t.id === taskId)!;
  const ctx = (rig.svc as unknown as { ctx: { reports: Map<string, string[]> } }).ctx;
  return { id, taskId, goalId: task().goals[0]!.id, otherGoalId: task().goals[1]!.id, copy: worker.profile.checkoutPath, workerId: worker.sessionId, task, ctx };
}

describe("mark_goal_done with evidence", () => {
  test("a goal that needs a file refuses a done mark without one", async () => {
    const t = await evidenceTask();
    t.ctx.reports.set(t.workerId, ["I fixed the login bug and all tests pass."]);
    const r = await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass" });
    expect(code(r)).toBe("EVIDENCE_REQUIRED");
    expect(t.task().goals[0]!.state).not.toBe("done");
    expect(t.task().goals[0]!.needsEvidence).toBe(true);
  });

  test("a path named in the report is copied, recorded on the goal, and served by id after the copy is gone", async () => {
    const t = await evidenceTask();
    mkdirSync(join(t.copy, "out"));
    writeFileSync(join(t.copy, "out", "test.log"), "42 pass\n");
    t.ctx.reports.set(t.workerId, ["Fixed. All tests pass. Log saved at out/test.log for you."]);
    const r = await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass", evidence: ["out/test.log"] });
    expect(r.ok).toBe(true);
    const ev = t.task().goals[0]!.evidence!;
    expect(ev).toHaveLength(1);
    expect(ev[0]).toMatchObject({ name: "test.log", cited: "out/test.log", bytes: 8 });

    rmSync(join(t.copy, "out"), { recursive: true });
    const chunk = await rig!.svc.request({ kind: "get_evidence", taskId: t.taskId, goalId: t.goalId, evidenceId: ev[0]!.id } as never, LOCAL);
    expect(Buffer.from(String(chunk.data), "base64").toString()).toBe("42 pass\n");
    expect(chunk).toMatchObject({ name: "test.log", mediaType: "text/plain", size: 8, offset: 0, eof: true });
  });

  test("a path that is not in a report is refused even when the file exists", async () => {
    const t = await evidenceTask();
    writeFileSync(join(t.copy, "other.log"), "x");
    t.ctx.reports.set(t.workerId, ["All tests pass. Log is at out/test.log"]);
    const r = await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass", evidence: ["other.log"] });
    expect(code(r)).toBe("EVIDENCE_NOT_IN_REPORT");
    // Verbatim: a different case is a different path.
    const r2 = await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass", evidence: ["OUT/TEST.LOG"] });
    expect(code(r2)).toBe("EVIDENCE_NOT_IN_REPORT");
  });

  test("a refused file leaves nothing stored, and a later good call still works", async () => {
    const t = await evidenceTask();
    writeFileSync(join(t.copy, "good.log"), "ok");
    writeFileSync(join(t.copy, "bad.sh"), "ok");
    t.ctx.reports.set(t.workerId, ["All tests pass. Files: good.log and bad.sh"]);
    const bad = await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass", evidence: ["good.log", "bad.sh"] });
    expect(code(bad)).toBe("EVIDENCE_NOT_ALLOWED");
    const store = evidenceStoreDir(rig!.abDir, "p", t.taskId);
    expect(existsSync(store) ? readdirSync(store) : []).toEqual([]);
    expect(t.task().goals[0]!.evidence).toBeUndefined();
    const good = await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass", evidence: ["good.log"] });
    expect(good.ok).toBe(true);
  });

  test("a file in the task's evidence inbox can be cited by its full path", async () => {
    const t = await evidenceTask();
    const inbox = await ensureEvidenceInbox("p", t.taskId);
    try {
      writeFileSync(join(inbox, "shot.png"), Buffer.from([9, 9]));
      const path = join(inbox, "shot.png");
      t.ctx.reports.set(t.workerId, [`All tests pass. Screenshot: ${path}`]);
      const r = await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass", evidence: [path] });
      expect(r.ok).toBe(true);
      expect(t.task().goals[0]!.evidence![0]!.mediaType).toBe("image/png");
    } finally {
      await removeEvidenceInbox("p", t.taskId);
    }
  });

  test("two goals kept at once cannot take the task past its total", async () => {
    const t = await evidenceTask();
    const size = 9 * 1024 * 1024;
    const files = ["a.log", "b.log", "c.log"];
    for (const f of files) writeFileSync(join(t.copy, f), Buffer.alloc(size));
    t.ctx.reports.set(t.workerId, [`All tests pass. Logs: ${files.join(", ")}`]);
    // Each call alone fits (27 MiB); both together do not, and neither has committed when the other checks.
    const mark = (goalId: string) => rig!.call(t.id, "mark_goal_done", { goalId, summary: "done", citation: "All tests pass", evidence: files });
    const results = await Promise.all([mark(t.goalId), mark(t.otherGoalId)]);
    expect(results.map(code).sort()).toEqual(["EVIDENCE_TOO_LARGE", "ok"]);
    const kept = t.task().goals.flatMap((g) => g.evidence ?? []);
    expect(kept.reduce((n, e) => n + e.bytes, 0)).toBeLessThanOrEqual(EVIDENCE_TASK_MAX_BYTES);
    // The refused call's copies are gone again.
    expect(readdirSync(evidenceStoreDir(rig!.abDir, "p", t.taskId))).toHaveLength(files.length);
  // About 27 MiB written and copied, so a loaded disk outruns the default 5 s limit.
  }, 30_000);

  test("a file reached through an inbox that was swapped for a link is not kept", async () => {
    const t = await evidenceTask();
    const inbox = evidenceInboxDir("p", t.taskId);
    const outside = temp();
    writeFileSync(join(outside, "host.json"), "{}");
    rmSync(inbox, { recursive: true, force: true });
    mkdirSync(dirname(inbox), { recursive: true });
    try {
      symlinkSync(outside, inbox, "junction");
    } catch {
      return; // links need a privilege on this machine
    }
    try {
      const path = join(inbox, "host.json");
      t.ctx.reports.set(t.workerId, [`All tests pass. Proof: ${path}`]);
      const r = await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "All tests pass", evidence: [path] });
      expect(code(r)).toBe("EVIDENCE_NOT_ALLOWED");
      expect(t.task().goals[0]!.evidence).toBeUndefined();
    } finally {
      rmSync(inbox, { force: true, recursive: true });
    }
  });

  test("a goal that does not need a file takes none without asking", async () => {
    const t = await evidenceTask();
    t.ctx.reports.set(t.workerId, ["It was checked at the latest commit."]);
    const r = await rig!.call(t.id, "mark_goal_done", { goalId: t.otherGoalId, summary: "done", citation: "checked at the latest commit" });
    expect(r.ok).toBe(true);
    expect(t.task().goals[1]!.evidence).toBeUndefined();
  });

  test("reopening a goal drops its evidence and deletes the stored copy", async () => {
    const t = await evidenceTask();
    writeFileSync(join(t.copy, "run.log"), "x");
    t.ctx.reports.set(t.workerId, ["All tests pass, see run.log"]);
    await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass", evidence: ["run.log"] });
    const store = evidenceStoreDir(rig!.abDir, "p", t.taskId);
    expect(readdirSync(store)).toHaveLength(1);
    await rig!.svc.request({ kind: "reopen_goal", goalId: t.goalId } as never, LOCAL);
    expect(t.task().goals[0]!.evidence).toBeUndefined();
    expect(t.task().goals[0]!.state).toBe("open");
    expect(readdirSync(store)).toEqual([]);
  });

  test("get_evidence answers only for an id the goal holds", async () => {
    const t = await evidenceTask();
    const ask = (over: object) => rig!.svc.request({ kind: "get_evidence", taskId: t.taskId, goalId: t.goalId, evidenceId: "abcdef12", ...over } as never, LOCAL);
    await expect(ask({})).rejects.toMatchObject({ code: "EVIDENCE_NOT_FOUND" });
    await expect(ask({ taskId: "nope" })).rejects.toMatchObject({ code: "EVIDENCE_NOT_FOUND" });
  });

  test("closing the task removes its inbox and keeps the recorded evidence", async () => {
    const t = await evidenceTask();
    const inbox = await ensureEvidenceInbox("p", t.taskId);
    writeFileSync(join(inbox, "a.log"), "x");
    writeFileSync(join(t.copy, "run.log"), "kept");
    t.ctx.reports.set(t.workerId, ["All tests pass, see run.log. Also checked at the latest commit."]);
    await rig!.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done", citation: "all tests pass", evidence: ["run.log"] });
    await rig!.call(t.id, "mark_goal_done", { goalId: t.otherGoalId, summary: "done", citation: "checked at the latest commit" });
    expect(t.task().state).toBe("done");
    // The copy is dirty with an untracked file, so closing keeps it, which is fine here.
    await rig!.svc.request({ kind: "close_task", taskId: t.taskId } as never, LOCAL);
    expect(existsSync(inbox)).toBe(false);
    const ev = t.task().goals[0]!.evidence![0]!;
    const chunk = await rig!.svc.request({ kind: "get_evidence", taskId: t.taskId, goalId: t.goalId, evidenceId: ev.id } as never, LOCAL);
    expect(Buffer.from(String(chunk.data), "base64").toString()).toBe("kept");
    expect(readFileSync(join(evidenceStoreDir(rig!.abDir, "p", t.taskId), readdirSync(evidenceStoreDir(rig!.abDir, "p", t.taskId))[0]!), "utf8")).toBe("kept");
  });
});
