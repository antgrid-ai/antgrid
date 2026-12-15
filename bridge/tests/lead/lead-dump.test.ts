import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { runLeadDumpCli } from "../../src/cli/lead-dump";
import { emptyLeadState, leadStorePath } from "../../src/lead/store";

let dir: string;
let savedDir: string | undefined;
let out: string;
let err: string;
let savedOut: typeof process.stdout.write;
let savedErr: typeof process.stderr.write;
let savedExit: typeof process.exitCode;

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "lead-dump-"));
  savedDir = process.env.ANTGRID_DIR;
  process.env.ANTGRID_DIR = dir;
  out = "";
  err = "";
  savedOut = process.stdout.write;
  savedErr = process.stderr.write;
  savedExit = process.exitCode;
  process.stdout.write = ((s: string) => ((out += s), true)) as typeof process.stdout.write;
  process.stderr.write = ((s: string) => ((err += s), true)) as typeof process.stderr.write;
});
afterEach(() => {
  process.stdout.write = savedOut;
  process.stderr.write = savedErr;
  process.exitCode = savedExit ?? 0;
  if (savedDir === undefined) delete process.env.ANTGRID_DIR;
  else process.env.ANTGRID_DIR = savedDir;
  rmSync(dir, { recursive: true, force: true });
});

describe("lead dump", () => {
  test("lead dump prints lengths, never text", async () => {
    const CANARY = "canary-user-words-9f3";
    const state = emptyLeadState("proj1");
    state.userMessages.push({ id: "m1", at: 1, text: CANARY, via: "chat", taskId: null, binding: null });
    const path = leadStorePath(dir, "proj1");
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, JSON.stringify(state));

    await runLeadDumpCli("proj1");
    expect(out).not.toContain(CANARY);
    const parsed = JSON.parse(out);
    expect(parsed.kind).toBe("ok");
    expect(parsed.state.userMessages[0]).toMatchObject({ id: "m1", via: "chat", text: `<${CANARY.length} chars>` });
  });

  test("lead dump redacts a decision's words but keeps its scope, state and ids", async () => {
    const CANARY = "canary-decision-7c1";
    const state = emptyLeadState("proj1");
    state.decisions.push({
      id: "d1", text: `${CANARY}-text`, quote: `${CANARY}-quote`, sourceMessageId: "m1",
      why: { quote: `${CANARY}-why`, sourceMessageId: "m2" }, scope: "project", taskId: null,
      scopeQuote: `${CANARY}-scope`, scopeBy: "user", state: "replaced", replacedBy: "d2", at: 1, endedBy: "lead",
    });
    const path = leadStorePath(dir, "proj1");
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, JSON.stringify(state));

    await runLeadDumpCli("proj1");
    expect(out).not.toContain(CANARY);
    expect(JSON.parse(out).state.decisions[0]).toMatchObject({
      id: "d1", scope: "project", scopeBy: "user", state: "replaced", replacedBy: "d2", endedBy: "lead", sourceMessageId: "m1",
      text: `<${CANARY.length + 5} chars>`,
      why: { quote: `<${CANARY.length + 4} chars>`, sourceMessageId: "m2" },
    });
  });

  test("lead dump reports an unreadable store by reason only", async () => {
    const path = leadStorePath(dir, "proj1");
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, "{not json");
    await runLeadDumpCli("proj1");
    expect(JSON.parse(out)).toMatchObject({ kind: "unreadable", reason: "json" });
  });

  test("lead dump refuses an unsafe project id", async () => {
    await runLeadDumpCli("../escape");
    expect(out).toBe("");
    expect(err).toContain("Not a valid project id");
    expect(process.exitCode).toBe(1);
  });
});
