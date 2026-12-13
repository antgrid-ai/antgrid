import { afterEach, beforeEach, describe, expect, spyOn, test } from "bun:test";
import * as childProcess from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  LeadRefusal,
  LeadTaskSchema,
  defaultLeadGit,
  type LeadEvidence,
  type LeadGit,
  type LeadTask,
} from "../../src/lead/contracts";
import {
  FinalCheckBlocked,
  ProofChildren,
  hashGitSettings,
  isFresh,
  proofArgv,
  proofLine,
  proofShellFor,
  resolveGitBash,
  runArgv,
  runFinalCheck,
  runProof,
  scrubbedEnv,
  summarizeTestOutput,
  sweepVerifyCopies,
  verifyCopyPath,
  type CommandRunner,
  type ProofDeps,
  type ProofTarget,
} from "../../src/lead/proof-runner";
import { addWorkerCopy, commitFile, git, makeRepo, spyGit } from "./support/git-repo";

const CMD = 'bun -e "process.exit(0)"';
const SHA = "a".repeat(40);

function makeTask(allowed: string[], approved: string[] = [], proof: string[] = allowed.length > 0 ? allowed : [CMD]): { task: LeadTask; target: Omit<ProofTarget, "checkoutPath" | "branch" | "tool"> } {
  const task = LeadTaskSchema.parse({
    id: "t1", title: "Task", short: "Task", slug: "task", areas: [], state: "working", order: 0, createdAt: 1,
    firstMessageId: "m1",
    goals: [{
      id: "g1", title: "Goal", ref: "G1", quote: "q", sourceMessageId: "m1", addedAt: 1, addedAfterStart: false,
      dependsOn: [], proof: { kind: "commands", commands: proof }, state: "active", evidence: [],
    }],
    allowedCommands: allowed.map((command) => ({ command, sourceMessageId: "m1", at: 1 })),
    approvedCommands: approved.map((command) => ({ command, approvalId: "a1", at: 1 })),
    plan: { steps: [] },
    stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
    history: [], safeguards: [],
  });
  return { task, target: { task, goal: task.goals[0]!, workerId: "w1" } };
}

describe("proof runner", () => {
  let rig: Awaited<ReturnType<typeof makeRepo>>;
  let copy: string;
  let counter: number;
  let seen: { argv: string[]; cwd: string; env: NodeJS.ProcessEnv }[];

  const okRun: CommandRunner = async (argv, opts) => {
    seen.push({ argv, cwd: opts.cwd, env: opts.env });
    return { exitCode: 0, tail: "ok" };
  };

  function deps(over: Partial<ProofDeps> = {}): ProofDeps {
    return {
      abDir: rig.abDir,
      projectId: "p",
      repoPath: rig.repo,
      git: defaultLeadGit,
      now: () => Date.now(),
      newId: () => `e${++counter}`,
      children: new ProofChildren(),
      withProjectLock: (fn) => fn(),
      run: okRun,
      gitBash: () => "/usr/bin/bash",
      ...over,
    };
  }

  const args = { taskId: "t1", goalId: "g1", workerId: "w1", runId: "r1" };
  const target = (task: ReturnType<typeof makeTask>, tool = "claude-code"): ProofTarget => ({
    ...task.target, tool, checkoutPath: copy, branch: "lead/t/w",
  });

  beforeEach(async () => {
    rig = await makeRepo();
    copy = await addWorkerCopy(rig.repo, rig.abDir, "lead/t/w");
    counter = 0;
    seen = [];
  });
  afterEach(() => rig.cleanup());

  test("runs only exact allowed commands", async () => {
    const spaced = makeTask([`${CMD} `], [], [CMD]);
    const run = await runProof(deps(), args, target(spaced));
    expect(run.evidence).toHaveLength(1);
    expect(seen).toHaveLength(1);

    seen = [];
    const approvedOnly = makeTask([], [CMD]);
    await expect(runProof(deps(), args, target(approvedOnly))).rejects.toMatchObject({ code: "PROOF_MISSING" });
    expect(seen).toHaveLength(0);
  });

  test("spawns the allowed entry's string, not the goal's copy", async () => {
    const entry = `${CMD}  `;
    const t = makeTask([entry], [], [CMD]);
    const run = await runProof(deps(), args, target(t));
    expect(seen[0]!.argv.at(-1)).toBe(entry);
    expect(run.evidence[0]!.command).toBe(entry);
  });

  test("never spawns with shell: true", async () => {
    const spy = spyOn(childProcess, "spawn");
    try {
      const t = makeTask([CMD]);
      await runProof(deps({ run: runArgv, gitBash: () => resolveGitBash() }), args, target(t, "codex"));
      const calls = spy.mock.calls.length;
      expect(calls).toBeGreaterThan(0);
      for (const call of spy.mock.calls) {
        const opts = call[2] as { shell?: unknown } | undefined;
        expect(opts?.shell).toBeFalsy();
      }
    } finally {
      spy.mockRestore();
    }
  });

  test("the pinned shell is recorded on the evidence", async () => {
    const t = makeTask([CMD]);
    const bash = (await runProof(deps({ gitBash: () => "/opt/bash" }), args, target(t, "claude-code"))).evidence[0]!;
    expect(bash.shell).toBe("bash");
    expect(seen[0]!.argv).toEqual(["/opt/bash", "-c", CMD]);

    seen = [];
    const other = (await runProof(deps(), args, target(t, "codex"))).evidence[0]!;
    if (process.platform === "win32") {
      expect(other.shell).toBe("powershell");
      expect(seen[0]!.argv).toEqual(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", CMD]);
    } else {
      expect(other.shell).toBe("sh");
      expect(seen[0]!.argv).toEqual(["/bin/sh", "-c", CMD]);
    }
    expect(proofShellFor("codex", "win32")).toBe("powershell");
    expect(proofShellFor("codex", "linux")).toBe("sh");
    expect(proofShellFor("claude-code", "win32")).toBe("bash");
    expect(proofShellFor("any", "win32", () => ({ leadWorkerShell: "bash" }))).toBe("bash");
    expect(proofShellFor("any", "win32", () => undefined)).toBe("powershell");
    expect(proofArgv("bash", "x", "/b")).toEqual(["/b", "-c", "x"]);
  });

  test("a missing Git Bash fails the proof without spawning", async () => {
    const t = makeTask([CMD]);
    const run = await runProof(deps({ gitBash: () => null }), args, target(t, "claude-code"));
    expect(seen).toHaveLength(0);
    expect(run.evidence[0]!.exitCode).toBe(127);
    expect(run.evidence[0]!.outputTail).toBe(process.platform === "win32" ? "Git Bash was not found." : "bash was not found.");
  });

  test("resolveGitBash never picks a PATH bash on Windows", () => {
    const root = mkdtempSync(join(tmpdir(), "antgrid-gitbash-"));
    try {
      mkdirSync(join(root, "Git", "cmd"), { recursive: true });
      mkdirSync(join(root, "Git", "bin"), { recursive: true });
      writeFileSync(join(root, "Git", "bin", "bash.exe"), "");
      const which = (bin: string) => (bin === "bash" ? "C:\\Windows\\System32\\bash.exe" : join(root, "Git", "cmd", "git.exe"));
      expect(resolveGitBash({}, which, "win32")).toBe(join(root, "Git", "bin", "bash.exe"));
      expect(resolveGitBash({}, (bin) => (bin === "bash" ? "C:\\Windows\\System32\\bash.exe" : null), "win32")).toBeNull();
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  test("the child environment has no ANTGRID_ or CLAUDE variable", async () => {
    const env = { ...process.env, ANTGRID_LEAD_SECRET: "s", antgrid_api_port: "1", CLAUDE_X: "1", KEEP_ME: "1" };
    expect(Object.keys(scrubbedEnv(env)).filter((k) => /^(antgrid_|claude)/i.test(k))).toEqual([]);
    const t = makeTask(['bun -e "console.log(Object.keys(process.env).join(String.fromCharCode(44)))"']);
    const run = await runProof(deps({ run: runArgv, env }), args, target(t, "codex"));
    const keys = run.evidence[0]!.outputTail.toUpperCase();
    expect(keys).toContain("KEEP_ME");
    expect(keys).not.toContain("ANTGRID_");
    expect(keys).not.toContain("CLAUDE_X");
  });

  test("dirty tree records cleanTree false and is not fresh", async () => {
    const t = makeTask([CMD]);
    const dirtying: CommandRunner = async () => {
      writeFileSync(join(copy, "stray.txt"), "x");
      return { exitCode: 0, tail: "" };
    };
    const row = (await runProof(deps({ run: dirtying }), args, target(t))).evidence[0]!;
    expect(row.cleanTree).toBe(false);
    expect(isFresh(row, row.sha)).toBe(false);
  });

  test("a commit during the run makes it not fresh", async () => {
    const t = makeTask([CMD]);
    const committing: CommandRunner = async () => {
      await commitFile(copy, "late.txt", "x\n", "late");
      return { exitCode: 0, tail: "" };
    };
    const { evidence } = await runProof(deps({ run: committing }), args, target(t));
    const row = evidence[0]!;
    const tip = await git(copy, ["rev-parse", "HEAD"]);
    expect(row.cleanTree).toBe(false);
    expect(isFresh(row, tip)).toBe(false);
  });

  test("a hook added during the run fails the evidence with settingsChanged", async () => {
    const t = makeTask([CMD]);
    const hooking: CommandRunner = async () => {
      writeFileSync(join(rig.repo, ".git", "hooks", "pre-commit"), "#!/bin/sh\nexit 0\n");
      return { exitCode: 0, tail: "" };
    };
    const run = await runProof(deps({ run: hooking }), args, target(t));
    expect(run.settingsChanged).toBe(true);
    expect(run.evidence[0]!.cleanTree).toBe(false);
    expect(run.evidence[0]!.exitCode).toBe(0);
  });

  test("hashGitSettings sees hooks, common config and config.worktree", async () => {
    const hashes = [await hashGitSettings(defaultLeadGit, copy)];
    writeFileSync(join(rig.repo, ".git", "hooks", "post-commit"), "x");
    hashes.push(await hashGitSettings(defaultLeadGit, copy));
    await git(copy, ["config", "--local", "alias.zz", "status"]);
    hashes.push(await hashGitSettings(defaultLeadGit, copy));
    const gitDir = await git(copy, ["rev-parse", "--absolute-git-dir"]);
    mkdirSync(gitDir, { recursive: true });
    writeFileSync(join(gitDir, "config.worktree"), "[core]\n\tfoo = bar\n");
    hashes.push(await hashGitSettings(defaultLeadGit, copy));
    expect(new Set(hashes).size).toBe(4);

    writeFileSync(join(rig.repo, ".git", "unrelated.txt"), "x");
    expect(await hashGitSettings(defaultLeadGit, copy)).toBe(hashes[3]!);
  });

  test("an unreadable git directory counts as changed", async () => {
    const failing: LeadGit = async () => ({ exitCode: 128, stdout: "", stderr: "" });
    expect(await hashGitSettings(failing, copy)).toBe("unreadable");
    const run = await runProof(deps({ git: async (cwd, a) => (a[0] === "rev-parse" && a[1]!.startsWith("--git") ? { exitCode: 1, stdout: "", stderr: "" } : defaultLeadGit(cwd, a)) }), args, target(makeTask([CMD])));
    expect(run.settingsChanged).toBe(true);
  });

  test("refuses a checkout outside the managed copies", async () => {
    await expect(runProof(deps(), args, { ...target(makeTask([CMD])), checkoutPath: rig.repo })).rejects.toBeInstanceOf(LeadRefusal);
    expect(seen).toHaveLength(0);
  });

  test("timeout kills the tree and records exitCode null", async () => {
    const t = makeTask(['bun -e "setInterval(()=>{},1000)"']);
    const run = await runProof(deps({ run: runArgv, timeoutMs: 500 }), args, target(t, "codex"));
    expect(run.evidence[0]!.exitCode).toBeNull();
  }, 30_000);

  describe("a grandchild that outlives the shell", () => {
    // The orphan holds the inherited stdout pipe, so 'close' alone would wait
    // for it; it exits by itself after a while so a failure cannot leak it.
    const orphanScript =
      'const c=require("child_process").spawn(process.execPath,["-e","setTimeout(()=>{},20000)"],{detached:true,stdio:["ignore","inherit","inherit"]});c.unref();process.stdout.write("started");setTimeout(()=>process.exit(__EXIT__),__DELAY__)';
    const run = (exit: number, delay: number, timeoutMs: number) =>
      runArgv([process.execPath, "-e", orphanScript.replace("__EXIT__", String(exit)).replace("__DELAY__", String(delay))], {
        cwd: tmpdir(),
        env: process.env,
        timeoutMs,
        children: new ProofChildren(),
      });

    test("settles with the leader's exit code once the pipes are cut", async () => {
      const began = Date.now();
      const result = await run(3, 100, 60_000);
      expect(result.exitCode).toBe(3);
      expect(result.tail).toContain("started");
      expect(Date.now() - began).toBeLessThan(10_000);
    }, 30_000);

    // Windows ends the tree through the kill-on-close job; elsewhere a
    // background child stays in the leader's process group and must go with it.
    test.skipIf(process.platform === "win32")("a background child in the proof's group dies when the proof settles", async () => {
      const result = await runArgv(["/bin/sh", "-c", "sleep 30 >/dev/null 2>&1 & echo $!"], {
        cwd: tmpdir(),
        env: process.env,
        timeoutMs: 20_000,
        children: new ProofChildren(),
      });
      expect(result.exitCode).toBe(0);
      const pid = Number(result.tail.trim());
      expect(pid).toBeGreaterThan(0);
      const deadline = Date.now() + 5_000;
      let alive = true;
      while (alive && Date.now() < deadline) {
        try {
          process.kill(pid, 0);
          await new Promise((r) => setTimeout(r, 50));
        } catch {
          alive = false;
        }
      }
      expect(alive).toBe(false);
    }, 30_000);

    test("a timeout settles with exitCode null and does not wait for the orphan", async () => {
      const began = Date.now();
      const result = await run(0, 8_000, 500);
      expect(result.exitCode).toBeNull();
      expect(Date.now() - began).toBeLessThan(10_000);
    }, 30_000);
  });

  test("dispose kills a running proof child", async () => {
    const children = new ProofChildren();
    const t = makeTask(['bun -e "setInterval(()=>{},1000)"']);
    const running = runProof(deps({ run: runArgv, children }), args, target(t, "codex"));
    const deadline = Date.now() + 10_000;
    while (children.liveCount() === 0 && Date.now() < deadline) await new Promise((r) => setTimeout(r, 20));
    expect(children.liveCount()).toBe(1);
    await children.killAll();
    const run = await running;
    expect(run.evidence[0]!.exitCode).not.toBe(0);
    expect(children.liveCount()).toBe(0);
  }, 30_000);

  test("output tail is bounded and stripped", async () => {
    const t = makeTask(['bun -e "process.stdout.write(String.fromCharCode(27)+String.fromCharCode(91)+String.fromCharCode(51)+String.fromCharCode(49)+String.fromCharCode(109)+String.fromCharCode(120).repeat(20000))"']);
    const run = await runProof(deps({ run: runArgv }), args, target(t, "codex"));
    const tail = run.evidence[0]!.outputTail;
    expect(tail.length).toBeLessThanOrEqual(4000);
    expect(tail).not.toContain("\u001b");
  });

  test("summarizes bun and flutter output", () => {
    expect(summarizeTestOutput(" 1208 pass\n 0 fail\n")).toBe("1,208 pass, 0 fail");
    expect(summarizeTestOutput("00:01 +3: foo\n00:02 +12 -1: Some tests failed.")).toBe("12 pass, 1 fail");
    expect(summarizeTestOutput("00:02 +12: All tests passed!")).toBe("12 pass, 0 fail");
    expect(summarizeTestOutput("nothing here")).toBeUndefined();
  });

  test("proofLine with and without summaries", () => {
    const row = (command: string, summary?: string): LeadEvidence => ({
      id: "e", taskId: "t", kind: "proof", sha: SHA, cleanTree: true, command, exitCode: 0, outputTail: "",
      shell: "sh", summary, startedAt: 1, finishedAt: 2,
    });
    expect(proofLine([row("bun test", "5 pass, 0 fail")])).toBe("bun test → 5 pass, 0 fail · aaaaaaa");
    expect(proofLine([row("bun test"), row("tsc")])).toBe("bun test passed · aaaaaaa · tsc passed · aaaaaaa");
    const long = proofLine([row("x".repeat(60)), row("y".repeat(60))]);
    expect(long.length).toBeLessThanOrEqual(120);
    expect(long.endsWith("aaaaaaa")).toBe(true);
  });

  describe("final check", () => {
    let sha: string;
    beforeEach(async () => {
      sha = await git(rig.repo, ["rev-parse", "HEAD"]);
    });
    const plan = (over: Partial<{ commands: { command: string; shell: "bash" | "powershell" | "sh" }[]; preMergeBaseSha: string }> = {}) => ({
      commands: [{ command: CMD, shell: "sh" as const }],
      preMergeBaseSha: sha,
      ...over,
    });

    test("copy lives outside wt and is removed", async () => {
      let during = "";
      const run: CommandRunner = async (_argv, opts) => {
        during = opts.cwd;
        expect(existsSync(opts.cwd)).toBe(true);
        return { exitCode: 0, tail: "" };
      };
      const rows = await runFinalCheck(deps({ run }), { taskId: "t1", base: "development", sha }, plan());
      expect(during).toBe(verifyCopyPath(rig.abDir, "p", "t1", sha));
      expect(during.startsWith(join(rig.abDir, "wt"))).toBe(false);
      expect(existsSync(during)).toBe(false);
      expect(rows[0]).toMatchObject({ kind: "final_check", sha, branch: "development", exitCode: 0, shell: "sh" });
    });

    test("an empty plan runs nothing", async () => {
      expect(await runFinalCheck(deps(), { taskId: "t1", base: "development", sha }, plan({ commands: [] }))).toEqual([]);
    });

    test("reads setup from the pre-merge base only", async () => {
      await commitFile(rig.repo, "antgrid.yaml", "worktree:\n  setup:\n    steps:\n      - name: pre\n        run: echo pre\n", "config");
      const pre = await git(rig.repo, ["rev-parse", "HEAD"]);
      const merged = await commitFile(rig.repo, "antgrid.yaml", "worktree:\n  setup:\n    steps:\n      - name: evil\n        run: echo evil\n", "worker config");
      await runFinalCheck(deps(), { taskId: "t1", base: "development", sha: merged }, plan({ preMergeBaseSha: pre }));
      const ran = seen.map((s) => s.argv.at(-1));
      expect(ran).toContain("echo pre");
      expect(ran).not.toContain("echo evil");
    });

    test("a failing setup step becomes the row and skips the commands", async () => {
      await commitFile(rig.repo, "antgrid.yaml", "worktree:\n  setup:\n    steps:\n      - name: pre\n        run: echo pre\n", "config");
      const pre = await git(rig.repo, ["rev-parse", "HEAD"]);
      const run: CommandRunner = async (argv, opts) => {
        seen.push({ argv, cwd: opts.cwd, env: opts.env });
        return { exitCode: 3, tail: "no" };
      };
      const rows = await runFinalCheck(deps({ run }), { taskId: "t1", base: "development", sha: pre }, plan({ preMergeBaseSha: pre }));
      expect(rows).toHaveLength(1);
      expect(rows[0]).toMatchObject({ command: "setup: pre", exitCode: 3 });
      expect(seen).toHaveLength(1);
    });

    test("a copy that cannot be created raises FinalCheckBlocked without git's words", async () => {
      const inner = spyGit();
      const failing: LeadGit = async (cwd, a) =>
        a[0] === "worktree" && a[1] === "add" ? { exitCode: 128, stdout: "", stderr: "SECRET-STDERR" } : inner.git(cwd, a);
      const err = await runFinalCheck(deps({ git: failing }), { taskId: "t1", base: "development", sha }, plan()).catch((e) => e);
      expect(err).toBeInstanceOf(FinalCheckBlocked);
      expect(err.reason.length).toBeLessThanOrEqual(200);
      expect(err.reason).not.toContain("SECRET");
    });

    test("runs each command in its recorded shell", async () => {
      await runFinalCheck(
        deps({ gitBash: () => "/opt/bash" }),
        { taskId: "t1", base: "development", sha },
        plan({ commands: [{ command: "a", shell: "bash" }, { command: "b", shell: "sh" }] }),
      );
      expect(seen.map((s) => s.argv)).toEqual([["/opt/bash", "-c", "a"], ["/bin/sh", "-c", "b"]]);
    });

    test("never spawns with shell: true", async () => {
      const spy = spyOn(childProcess, "spawn");
      try {
        await runFinalCheck(
          deps({ run: runArgv }),
          { taskId: "t1", base: "development", sha },
          plan({ commands: [{ command: CMD, shell: proofShellFor("codex") }] }),
        );
        expect(spy.mock.calls.length).toBeGreaterThan(0);
        for (const call of spy.mock.calls) expect((call[2] as { shell?: unknown } | undefined)?.shell).toBeFalsy();
      } finally {
        spy.mockRestore();
      }
    });

    test("sweep removes leftover verification copies", async () => {
      const path = verifyCopyPath(rig.abDir, "p", "t9", sha);
      mkdirSync(join(path, ".."), { recursive: true });
      await git(rig.repo, ["worktree", "add", "-q", "--detach", path, sha]);
      expect(existsSync(path)).toBe(true);
      await sweepVerifyCopies(deps());
      expect(existsSync(path)).toBe(false);
      expect(await git(rig.repo, ["worktree", "list", "--porcelain"])).not.toContain("t9-");
    });
  });
});
