import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { AGENTS } from "../src/agents/registry";
import { claudeProjectSlug } from "../src/agents/claude-code/transcript-read";
import { withEnv } from "./fixtures/with-env";

const ID = "11111111-2222-4333-8444-555555555555";
let home: string;
let project: string;
beforeEach(() => {
  home = realpathSync(mkdtempSync(join(tmpdir(), "claude-resumable-")));
  project = join(home, "project");
  mkdirSync(project);
});
afterEach(() => rmSync(home, { recursive: true, force: true }));

function keep(folder: string): string {
  const dir = join(home, "projects", folder);
  mkdirSync(dir, { recursive: true });
  const path = join(dir, `${ID}.jsonl`);
  writeFileSync(path, "{}\n");
  return path;
}

const resumable = (args: { transcriptPath?: string; cwd?: string }): Promise<boolean | null> =>
  withEnv("CLAUDE_CONFIG_DIR", home, async () => AGENTS["claude-code"].resumable!({ agentSessionId: ID, ...args }));

describe("where the resume runs", () => {
  test("a recorded transcript counts only when it is kept for that directory", async () => {
    expect(await resumable({ transcriptPath: keep(claudeProjectSlug(project)), cwd: project })).toBe(true);
    expect(await resumable({ transcriptPath: keep(claudeProjectSlug(join(project, "app"))), cwd: project })).toBe(false);
    expect(await resumable({ transcriptPath: join(home, "projects", claudeProjectSlug(project), "gone.jsonl"), cwd: project })).toBe(false);
  });

  test("the directory's name is compared without case", async () => {
    expect(await resumable({ transcriptPath: keep(claudeProjectSlug(project).toUpperCase()), cwd: project })).toBe(true);
  });

  test("a directory reached through a link is found under its real path", async () => {
    const link = join(home, "link");
    symlinkSync(project, link, "junction");
    expect(await resumable({ cwd: link })).toBe(false);
    const transcriptPath = keep(claudeProjectSlug(project));
    expect(await resumable({ cwd: link })).toBe(true);
    expect(await resumable({ transcriptPath, cwd: link })).toBe(true);
  });

  test("with no recorded transcript it is looked up by id", async () => {
    keep(claudeProjectSlug(join(project, "app")));
    expect(await resumable({ cwd: project })).toBe(false);
    keep(claudeProjectSlug(project));
    expect(await resumable({ cwd: project })).toBe(true);
  });

  test("a name Claude cut short matches by what is left of it, and cannot be looked up", async () => {
    const deep = join(project, "a".repeat(200));
    const kept = `${claudeProjectSlug(deep).slice(0, 200)}-1x2y3z`;
    expect(await resumable({ transcriptPath: keep(kept), cwd: deep })).toBe(true);
    expect(await resumable({ cwd: deep })).toBeNull();
    expect(await resumable({ transcriptPath: keep(claudeProjectSlug(project)), cwd: deep })).toBe(false);
  });
});

test("without a directory only a recorded transcript that is gone counts against it", async () => {
  expect(await resumable({})).toBe(true);
  expect(await resumable({ transcriptPath: keep("any-folder") })).toBe(true);
  expect(await resumable({ transcriptPath: join(home, "gone.jsonl") })).toBe(false);
});
