import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { defaultLeadGit, type LeadGit } from "../../../src/lead/contracts";
import { copyOfRepo, git as gitSync } from "../support";

export async function git(cwd: string, args: string[]): Promise<string> {
  const run = await defaultLeadGit(cwd, args);
  if (run.exitCode !== 0) throw new Error(`git ${args.join(" ")} failed: ${run.stderr}`);
  return run.stdout.trim();
}

export async function gitCode(cwd: string, args: string[]): Promise<number> {
  return (await defaultLeadGit(cwd, args)).exitCode;
}

export async function makeRepo(opts: { base?: string } = {}): Promise<{ repo: string; abDir: string; cleanup(): void }> {
  const base = opts.base ?? "development";
  const repo = realpathSync.native(copyOfRepo(`managed:${base}`, "antgrid-lead-repo-", (dir) => {
    gitSync(dir, "init", "-q", "--template=", "-b", base);
    gitSync(dir, "config", "user.email", "test@antgrid.local");
    gitSync(dir, "config", "user.name", "Antgrid Test");
    gitSync(dir, "config", "core.autocrlf", "false");
    writeFileSync(join(dir, "readme.txt"), "readme\n");
    gitSync(dir, "add", ".");
    gitSync(dir, "commit", "-q", "-m", "initial");
  }));
  const abDir = realpathSync.native(mkdtempSync(join(tmpdir(), "antgrid-lead-home-")));
  return {
    repo,
    abDir,
    cleanup() {
      for (const dir of [repo, abDir]) {
        try { rmSync(dir, { recursive: true, force: true }); } catch { /* best effort */ }
      }
    },
  };
}

export async function commitFile(cwd: string, path: string, content: string, message: string): Promise<string> {
  const file = join(cwd, path);
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, content);
  await git(cwd, ["add", "--", path]);
  await git(cwd, ["commit", "-q", "-m", message]);
  return git(cwd, ["rev-parse", "HEAD"]);
}

let copySerial = 0;

/** A managed-shaped worker copy: `<abDir>/wt/p/<n>` on a new branch. */
export async function addWorkerCopy(repo: string, abDir: string, branch: string): Promise<string> {
  const path = join(abDir, "wt", "p", String(++copySerial));
  mkdirSync(dirname(path), { recursive: true });
  await git(repo, ["worktree", "add", "-q", "-b", branch, path]);
  return realpathSync.native(path);
}

/** Records every argv; `inner` defaults to the production runner. */
export function spyGit(inner: LeadGit = defaultLeadGit): { git: LeadGit; calls: string[][] } {
  const calls: string[][] = [];
  return {
    calls,
    git: (cwd, args) => {
      calls.push(args);
      return inner(cwd, args);
    },
  };
}
