import { afterAll, afterEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { __setRootForTest } from "../../src/logger";
import { defaultLeadGit, type LeadGit } from "../../src/lead/contracts";
import { sweepHandlerData, type HandlerSweepResult } from "../../src/lead/handler-sweep";
import { leadStorePath } from "../../src/lead/store";
import { git, makeRepo, makeRig, restartedService, working, type Rig } from "./support";

const lines: string[] = [];
const capture = { write: (s: string): boolean => (lines.push(s), true) };
afterAll(() => __setRootForTest(process.stdout));

const dirs: string[] = [];
let rig: Rig | undefined;
afterEach(() => {
  rig?.cleanup();
  rig = undefined;
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

function tmpAb(projectId = "p"): { abDir: string; dir: string } {
  const abDir = mkdtempSync(join(tmpdir(), "antgrid-sweep-"));
  dirs.push(abDir);
  const dir = join(abDir, "agents", projectId);
  mkdirSync(dir, { recursive: true });
  return { abDir, dir };
}

const NONE: LeadGit = async () => ({ exitCode: 0, stdout: "", stderr: "" }) as never;

test("removes the Handler's per-project files and leaves everything else", async () => {
  const { abDir, dir } = tmpAb();
  for (const n of ["handler-wrapups.json", "handler-snapshots.json", "handler-activity.jsonl", "handler-activity.1.jsonl", "handler-session-a.json", "handler-session-b.json"]) {
    writeFileSync(join(dir, n), "x");
  }
  for (const n of ["safety-snapshots.json", "lead.json", "lead.json.prev", "lead-outbox.json", "bus.db", "sessions.json", "handler-sessionx.json.bak"]) {
    writeFileSync(join(dir, n), "keep");
  }
  const r = await sweepHandlerData(abDir, "p", undefined, NONE);
  expect(r).toMatchObject({ files: 6, refs: 0, failed: 0 });
  for (const n of ["handler-wrapups.json", "handler-snapshots.json", "handler-activity.jsonl", "handler-session-a.json"]) {
    expect(existsSync(join(dir, n))).toBe(false);
  }
  for (const n of ["safety-snapshots.json", "lead.json", "lead.json.prev", "lead-outbox.json", "bus.db", "sessions.json", "handler-sessionx.json.bak"]) {
    expect(readFileSync(join(dir, n), "utf8")).toBe("keep");
  }
});

test("an interrupted write's .tmp sibling goes with its store", async () => {
  const { abDir, dir } = tmpAb();
  for (const n of ["handler-session-a.json.tmp", "handler-wrapups.json.tmp", "handler-snapshots.json.tmp"]) {
    writeFileSync(join(dir, n), "x");
  }
  for (const n of ["lead.json.tmp", "safety-snapshots.json.tmp"]) writeFileSync(join(dir, n), "keep");
  const r = await sweepHandlerData(abDir, "p", undefined, NONE);
  expect(r).toMatchObject({ files: 3, failed: 0 });
  for (const n of ["lead.json.tmp", "safety-snapshots.json.tmp"]) {
    expect(readFileSync(join(dir, n), "utf8")).toBe("keep");
  }
});

test("a project directory that does not exist is not a failure", async () => {
  const abDir = mkdtempSync(join(tmpdir(), "antgrid-sweep-"));
  dirs.push(abDir);
  expect(await sweepHandlerData(abDir, "nope", undefined, NONE)).toMatchObject({ files: 0, failed: 0 });
});

test("the machine trash goes once and a marker records it", async () => {
  const { abDir } = tmpAb();
  mkdirSync(join(abDir, "handler-trash", "s1"), { recursive: true });
  writeFileSync(join(abDir, "handler-trash", "s1", "f"), "x");
  const first = await sweepHandlerData(abDir, "p", undefined, NONE);
  expect(first.dirs).toBe(1);
  expect(existsSync(join(abDir, "handler-trash"))).toBe(false);
  expect(existsSync(join(abDir, ".handler-trash-swept"))).toBe(true);
  mkdirSync(join(abDir, "handler-trash"));
  const second = await sweepHandlerData(abDir, "p", undefined, NONE);
  expect(second.dirs).toBe(0);
  expect(existsSync(join(abDir, "handler-trash"))).toBe(true);
});

test("a trash removal that throws counts a failure and leaves no marker", async () => {
  const { abDir } = tmpAb();
  const r = await sweepHandlerData(abDir, "p", undefined, NONE, {
    rm: (async () => { throw Object.assign(new Error("locked"), { code: "EBUSY" }); }) as never,
  });
  expect(r.failed).toBe(1);
  expect(existsSync(join(abDir, ".handler-trash-swept"))).toBe(false);
});

test("deletes only the Handler's snapshot refs", async () => {
  const repo = makeRepo();
  dirs.push(repo);
  const { abDir } = tmpAb();
  git(repo, "update-ref", "refs/antgrid/handler-snapshot/a", "HEAD");
  git(repo, "update-ref", "refs/antgrid/handler-snapshot/b", "HEAD");
  git(repo, "update-ref", "refs/antgrid/safety-snapshot/keep", "HEAD");
  const r = await sweepHandlerData(abDir, "p", repo, defaultLeadGit);
  expect(r).toMatchObject({ refs: 2, failed: 0 });
  const left = git(repo, "for-each-ref", "--format=%(refname)", "refs/antgrid/");
  expect(left).toContain("refs/antgrid/safety-snapshot/keep");
  expect(left).not.toContain("handler-snapshot");
});

test("does not touch refs/antgrid/safety-snapshot, safety-trash or safety-snapshots.json", async () => {
  const { abDir, dir } = tmpAb();
  mkdirSync(join(abDir, "safety-trash", "s1"), { recursive: true });
  writeFileSync(join(abDir, "safety-trash", "s1", "x"), "trash");
  writeFileSync(join(dir, "safety-snapshots.json"), "{\"a\":1}");
  const calls: string[][] = [];
  const fake: LeadGit = async (_cwd, args) => {
    calls.push(args);
    if (args[0] === "for-each-ref") {
      return { exitCode: 0, stdout: "refs/antgrid/safety-snapshot/x\nrefs/antgrid/handler-snapshot/ok\n\n", stderr: "" } as never;
    }
    return { exitCode: 0, stdout: "", stderr: "" } as never;
  };
  await sweepHandlerData(abDir, "p", "/repo", fake);
  expect(calls[0]).toEqual(["for-each-ref", "--format=%(refname)", "refs/antgrid/handler-snapshot/"]);
  expect(calls.slice(1)).toEqual([["update-ref", "-d", "refs/antgrid/handler-snapshot/ok"]]);
  expect(readFileSync(join(abDir, "safety-trash", "s1", "x"), "utf8")).toBe("trash");
  expect(readFileSync(join(dir, "safety-snapshots.json"), "utf8")).toBe("{\"a\":1}");
});

test("a failed ref listing or deletion counts and never throws", async () => {
  const { abDir } = tmpAb();
  const listFails: LeadGit = async () => ({ exitCode: 128, stdout: "", stderr: "bad" }) as never;
  expect((await sweepHandlerData(abDir, "p", "/repo", listFails)).failed).toBe(1);
  const delFails: LeadGit = async (_c, a) =>
    (a[0] === "for-each-ref"
      ? { exitCode: 0, stdout: "refs/antgrid/handler-snapshot/a\n", stderr: "" }
      : { exitCode: 1, stdout: "", stderr: "no" }) as never;
  expect(await sweepHandlerData(abDir, "p", "/repo", delFails)).toMatchObject({ refs: 0, failed: 1 });
  const throws: LeadGit = async () => { throw new Error("spawn"); };
  expect((await sweepHandlerData(abDir, "p", "/repo", throws)).failed).toBe(1);
});

test("no repository path spawns no git", async () => {
  const { abDir } = tmpAb();
  let called = false;
  await sweepHandlerData(abDir, "p", undefined, async () => { called = true; return { exitCode: 0, stdout: "", stderr: "" } as never; });
  expect(called).toBe(false);
});

test("sweep logs carry counts and codes only", async () => {
  lines.length = 0;
  __setRootForTest(capture, "trace");
  const { abDir, dir } = tmpAb();
  writeFileSync(join(dir, "handler-session-SENTINEL.json"), "x");
  await sweepHandlerData(abDir, "p", undefined, NONE, {
    rm: (async () => { throw Object.assign(new Error("SENTINEL"), { code: "EBUSY" }); }) as never,
  });
  __setRootForTest(process.stdout);
  const all = lines.join("\n");
  expect(all).toContain("handler_sweep_failed");
  expect(all).toContain("handler_sweep_done");
  expect(all).toContain('"component":"lead"');
  expect(all).not.toContain("SENTINEL");
  expect(all).not.toContain(abDir.replaceAll("\\", "\\\\"));
});

// -- wiring in LeadService.start() ------------------------------------------

const done = (failed: number): HandlerSweepResult => ({ files: 0, refs: 0, dirs: 0, failed });

test("start sweeps once and records sweptHandlerDataAt", async () => {
  const calls: unknown[][] = [];
  rig = makeRig({ sweepHandlerData: async (...a) => (calls.push(a), done(0)) });
  await rig.svc.start();
  await rig.svc.sweeping;
  expect(calls).toHaveLength(1);
  expect(calls[0]!.slice(0, 3)).toEqual([rig.abDir, "p", rig.repo]);
  expect(typeof calls[0]![3]).toBe("function");
  expect(rig.svc.state().sweptHandlerDataAt).toBeDefined();

  const again2: unknown[][] = [];
  const again = restartedService(rig, { sweepHandlerData: async (...a) => (again2.push(a), done(0)) });
  await again.svc.start();
  await again.svc.sweeping;
  expect(again2).toEqual([]);
  again.svc.dispose();
});

test("a sweep with failures leaves sweptHandlerDataAt unset", async () => {
  rig = makeRig({ sweepHandlerData: async () => done(1) });
  await rig.svc.start();
  await rig.svc.sweeping;
  expect(rig.svc.state().sweptHandlerDataAt).toBeUndefined();
  let calls = 0;
  const again = restartedService(rig, { sweepHandlerData: async () => (calls++, done(0)) });
  await again.svc.start();
  await again.svc.sweeping;
  expect(calls).toBe(1);
  expect(again.svc.state().sweptHandlerDataAt).toBeDefined();
  again.svc.dispose();
});

test("an unreadable store skips the sweep", async () => {
  let calls = 0;
  rig = makeRig({ sweepHandlerData: async () => (calls++, done(0)) });
  const path = leadStorePath(rig.abDir, "p");
  rig.svc.dispose();
  mkdirSync(join(rig.abDir, "agents", "p"), { recursive: true });
  writeFileSync(path, "{ not json");
  rmSync(`${path}.prev`, { force: true });
  const again = restartedService(rig, { sweepHandlerData: async () => (calls++, done(0)) });
  await again.svc.start();
  await again.svc.sweeping;
  expect(calls).toBe(0);
  expect(readFileSync(path, "utf8")).toBe("{ not json");
  again.svc.dispose();
});

test("a project that is not a git repository sweeps with no repository path", async () => {
  const plain = mkdtempSync(join(tmpdir(), "antgrid-sweep-plain-"));
  dirs.push(plain);
  const seen: unknown[] = [];
  rig = makeRig({ repo: plain, sweepHandlerData: async (_a, _p, repoPath) => (seen.push(repoPath), done(0)) });
  await rig.svc.start();
  await rig.svc.sweeping;
  expect(seen).toEqual([undefined]);
  rmSync(plain, { recursive: true, force: true });
});

test("the sweep runs after the recovery pass", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  rig.svc.dispose();
  const seen: boolean[] = [];
  const again = restartedService(rig, {
    sweepHandlerData: async () => (seen.push(again.started.includes(workerId)), done(0)),
  });
  await again.svc.start();
  await again.svc.sweeping;
  expect(seen).toEqual([true]);
  again.svc.dispose();
});

test("a slow sweep does not hold up start or the tool calls behind it", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  rig = makeRig({ sweepHandlerData: async () => (await gate, done(0)) });
  await rig.svc.start();
  expect(rig.svc.state().sweptHandlerDataAt).toBeUndefined();
  release();
  await rig.svc.sweeping;
  expect(rig.svc.state().sweptHandlerDataAt).toBeDefined();
});

test("a shutdown while the sweep runs reports no error and writes no marker", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const errors: unknown[] = [];
  rig = makeRig({ sweepHandlerData: async () => (await gate, done(0)), reportError: (e: unknown) => void errors.push(e) });
  await rig.svc.start();
  rig.svc.dispose();
  release();
  await rig.svc.sweeping;
  expect(errors).toEqual([]);
});
