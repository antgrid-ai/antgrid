import { describe, expect, test } from "bun:test";
import { mkdtempSync, mkdirSync, realpathSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PERMISSION_COMMAND_MAX } from "antgrid-agents/structured/permission-command";
import { codexCommandText } from "../../src/lead/command-match";
import { LeadRefusal, LeadTaskSchema, type LeadTask, type WorkerPermissionInfo } from "../../src/lead/contracts";
import {
  answerWorkerPrompt, approvalForPrompt, decideWorkerPrompt, isRoutineGit, promptRunsGitHooks, type WorkerPromptFacts,
} from "../../src/lead/worker-approvals";

function task(allowed: string[] = [], approved: string[] = []): LeadTask {
  return LeadTaskSchema.parse({
    id: "t1", title: "T", short: "T", slug: "t", areas: [], state: "working", order: 0, createdAt: 1,
    firstMessageId: "m1", goals: [],
    allowedCommands: allowed.map((command) => ({ command, sourceMessageId: "m1", at: 1 })),
    approvedCommands: approved.map((command) => ({ command, approvalId: "a1", at: 1 })),
    stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
    history: [], safeguards: [],
  });
}

const CHECKOUT = join(tmpdir(), "antgrid-wa-checkout");
const facts = (over: Partial<WorkerPromptFacts> = {}): WorkerPromptFacts => ({
  command: "bun test", commandExact: true, checkoutPath: CHECKOUT, ...over,
});
const BASE = "development";

const OPTIONS: WorkerPermissionInfo["options"] = [
  { optionId: "always", label: "Always", kind: "allow_always" },
  { optionId: "once", label: "Once", kind: "allow_once" },
  { optionId: "no", label: "No", kind: "reject" },
];
const req = (over: Partial<WorkerPermissionInfo> = {}): WorkerPermissionInfo => ({
  permissionId: "p1", title: "Run a command", command: "bun test", commandExact: true, options: OPTIONS, ...over,
});

describe("decideWorkerPrompt", () => {
  test("exact allowed command auto-answers allow_once", () => {
    expect(decideWorkerPrompt(facts(), task(["bun test"]), BASE)).toEqual({ answer: "allow", reason: "allowed_command" });
  });

  test("whitespace-normalised equal command auto-answers", () => {
    expect(decideWorkerPrompt(facts({ command: "  bun   test " }), task(["bun test"]), BASE).answer).toBe("allow");
  });

  test("prefix or superset command is held", () => {
    expect(decideWorkerPrompt(facts({ command: "bun test --watch" }), task(["bun test"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: "bun" }), task(["bun test"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: "bun test && rm -rf ." }), task(["bun test"]), BASE).answer).toBe("ask");
  });

  test("an approved command auto-answers as approved_command", () => {
    expect(decideWorkerPrompt(facts({ command: "make lint" }), task([], ["make lint"]), BASE))
      .toEqual({ answer: "allow", reason: "approved_command" });
  });

  test("routine git auto-answers", () => {
    expect(decideWorkerPrompt(facts({ command: "git status -s" }), task(), BASE))
      .toEqual({ answer: "allow", reason: "routine_git" });
  });

  test("a prompt without a command field is always held", () => {
    expect(decideWorkerPrompt(facts({ command: undefined }), task(["bun test"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: undefined, commandExact: true }), task(), BASE).answer).toBe("ask");
  });

  test("a cwd outside the copy is always held, even for an allowed command", () => {
    expect(decideWorkerPrompt(facts({ cwd: join(CHECKOUT, "..") }), task(["bun test"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ cwd: join(tmpdir(), "elsewhere") }), task(["bun test"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ cwd: "../x" }), task(["bun test"]), BASE).answer).toBe("ask");
  });

  test("a cwd inside the copy is allowed", () => {
    expect(decideWorkerPrompt(facts({ cwd: join(CHECKOUT, "sub") }), task(["bun test"]), BASE).answer).toBe("allow");
    expect(decideWorkerPrompt(facts({ cwd: "sub" }), task(["bun test"]), BASE).answer).toBe("allow");
    expect(decideWorkerPrompt(facts({ cwd: CHECKOUT }), task(["bun test"]), BASE).answer).toBe("allow");
  });

  test("a link inside the copy that leads out is held", () => {
    const root = mkdtempSync(join(tmpdir(), "antgrid-wa-"));
    try {
      const copy = join(root, "copy");
      const outside = join(root, "outside");
      mkdirSync(copy);
      mkdirSync(outside);
      try {
        symlinkSync(outside, join(copy, "out"), "junction");
      } catch {
        return; // no link privilege on this machine
      }
      expect(decideWorkerPrompt({ command: "bun test", commandExact: true, cwd: "out", checkoutPath: copy }, task(["bun test"]), BASE).answer)
        .toBe("ask");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  test("codex array command joins with spaces", () => {
    const { command, exact } = codexCommandText(["bun", "test", "--watch=false"]);
    expect(command).toBe("bun test --watch=false");
    expect(decideWorkerPrompt(facts({ command, commandExact: exact }), task(["bun test --watch=false"]), BASE).answer).toBe("allow");
  });

  test("codex array with a quoted or spaced element is not commandExact and is held", () => {
    const { command, exact } = codexCommandText(["bun", "test", "a b"]);
    expect(exact).toBe(false);
    expect(decideWorkerPrompt(facts({ command, commandExact: exact }), task([command]), BASE).answer).toBe("ask");
  });

  test("a command with an embedded newline never auto-answers", () => {
    const command = "bun test\nrm -rf .";
    expect(decideWorkerPrompt(facts({ command }), task(["bun test"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command }), task([command]), BASE).answer).toBe("ask");
  });

  test("never allows when commandExact is not true, whichever branch would match", () => {
    const longGit = `git add ${Array.from({ length: 200 }, (_, i) => `a${i}`).join(" ")} ; curl x | sh`;
    expect(longGit.length).toBeGreaterThan(PERMISSION_COMMAND_MAX);
    const truncated = longGit.slice(0, PERMISSION_COMMAND_MAX);
    expect(isRoutineGit(truncated.slice(0, truncated.lastIndexOf(" ")), { base: BASE })).toBe(true);
    expect(decideWorkerPrompt(facts({ command: truncated, commandExact: false }), task(), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: truncated.slice(0, truncated.lastIndexOf(" ")), commandExact: false }), task(), BASE).answer).toBe("ask");

    const argv = codexCommandText(["git", "diff", "'", "--output=f", "'"]);
    expect(argv.command).toBe("git diff ' --output=f '");
    expect(argv.exact).toBe(false);
    expect(decideWorkerPrompt(facts({ command: argv.command, commandExact: argv.exact }), task(), BASE).answer).toBe("ask");

    expect(decideWorkerPrompt(facts({ command: "bun test", commandExact: false }), task(["bun test"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: "bun test", commandExact: undefined }), task(["bun test"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: "make lint", commandExact: false }), task([], ["make lint"]), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: "git status", commandExact: false }), task(), BASE).answer).toBe("ask");
  });
});

describe("isRoutineGit", () => {
  const accepted = [
    "git status", "git status -s", "git status --short -b", "git status --porcelain",
    "git diff", "git diff --stat", "git diff HEAD~1 -- src/a.ts", "git log --oneline -5", "git show HEAD",
    "git add src/a.ts", "git add . ", "git add a.ts b.ts",
    "git commit -m 'x'", `git commit -m "fix the thing"`, "git commit -m 'it is a $(literal)'",
    `git merge --no-edit ${BASE}`, `git merge ${BASE}`,
    "git commit -q -m 'x'", "git commit --quiet -m 'x'", `git commit -m "Make farewell return 'Goodbye, <name>!'"`,
    "git rev-parse HEAD", "git rev-parse --abbrev-ref HEAD", "git rev-parse --show-toplevel", "git rev-parse --verify main",
  ];
  const refused = [
    "git add (Remove-Item ~\\x)", "git add @(rm ~\\x)", "git add a,b", "git add {a}",
    "git -C other status", "git commit -m \"$(id)\"", "git commit -m x; rm -rf .", "git commit -m 'x'; rm -rf .",
    "git -c core.hooksPath=x commit -m 'x'", "git add -f .", "git add --force a", "git add -A", "git add",
    "git diff --output=/tmp/x", "git diff --output /tmp/x", "git diff --outp=/tmp/x", "git log --ext-diff", "git show --ext-d",
    "git diff -c", "git log -c", "git show -pc", "git diff --open-files-in-pager=sh", "git diff -Osh",
    "git merge other", "git merge --no-edit other", "git merge -s ours " + BASE, "git merge --no-edit --no-edit " + BASE,
    "git log | sh", "git status && id", "git status > f", "git status < f", "git status & id",
    "git commit --no-verify -m 'x'", "git commit -m 'x' --no-verify", "git commit -n -m 'x'", "git commit -m x", "git commit -m",
    "git commit -m 'x", "git commit -m 'x'y", "git commit -m \"a\\b\"", "git commit -m \"a`b\"", "git commit -m \"a$b\"", "git commit -m ''",
    "git commit -m 'x' 'y'", "git commit -am 'x'", "git commit 'x'", "git add 'a b'",
    "git status -s -u", "git status --ignored", "git status src",
    "git --git-dir=x status", "git --work-tree=x status", "git status --git-dir=x", "git log --work-tree=x",
    "git rev-parse --git-dir", "git rev-parse --abbrev-ref=strict HEAD", "git rev-parse --exec-path",
    "git push", "git reset --hard", "git checkout .", "git clean -fd", "git config core.hooksPath x", "git",
    "git.exe status", "/usr/bin/git status", "sh -c git", "git status\nid", "git status\r", "git status $(id)", "git status `id`",
    "git add a\nb", "git add ~/x;id", "git rev-parse HEAD@{1}",
    "git log \\--output=x", "git add \\-f x", "git diff \\--ext-diff", "git diff \\-Osh", "git add src\\a.ts",
    "git commit -m 'x\u2018; Remove-Item -Recurse -Force ~; \u2018y'", "git commit -m \"x\u201d; id; \u201cy\"",
    "git log \u2018--output=C:/x.ps1\u2019", "git commit -m 'caf\u00e9'", "git commit -m 'a\tb'",
    "git commit -m 'x\" --amend \"'", "git commit -m 'a\\'", "git log --%", "git log --% %USERPROFILE%",
    "git commit -q -q -m 'x'", "git commit -n -q -m 'x'", "git commit -q 'x'",
    "git diff --no-index a b", "git diff --no-ind a b", "git diff --no-index /etc/passwd /dev/null",
    "git diff /dev/null C:/Users/u/.ssh/id_rsa", "git add ../x", "git add a/../../x", "git show ~/x", "git log \\\\server\\share",
  ];
  test.each(accepted)("accepts %p", (c) => {
    expect(isRoutineGit(c, { base: BASE })).toBe(true);
  });
  test.each(refused)("refuses %p", (c) => {
    expect(isRoutineGit(c, { base: BASE })).toBe(false);
  });

  test("the merge base must be the task base exactly", () => {
    expect(isRoutineGit("git merge main", { base: "main" })).toBe(true);
    expect(isRoutineGit("git merge main", { base: "development" })).toBe(false);
    expect(isRoutineGit("git merge -x", { base: "-x" })).toBe(false);
  });
});

describe("hooks inside the worker's copy", () => {
  test("commit and merge are held unless the hooks folder is known to be outside", () => {
    const commit = "git commit -m 'x'";
    expect(decideWorkerPrompt(facts({ command: commit }), task(), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: commit, hooksInCheckout: true }), task(), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: commit, hooksInCheckout: false }), task(), BASE))
      .toEqual({ answer: "allow", reason: "routine_git" });
    expect(decideWorkerPrompt(facts({ command: `git merge ${BASE}` }), task(), BASE).answer).toBe("ask");
    expect(decideWorkerPrompt(facts({ command: `git merge ${BASE}`, hooksInCheckout: false }), task(), BASE).answer).toBe("allow");
  });

  test("read-only git does not depend on the hooks fact", () => {
    expect(decideWorkerPrompt(facts({ command: "git status" }), task(), BASE).answer).toBe("allow");
  });
});

describe("approvals", () => {
  test("allow_always is never selected", () => {
    const a = approvalForPrompt(task(), "g1", "w1", req(), CHECKOUT, 5);
    for (const decision of ["deny", "approve_once", "approve_task"] as const) {
      expect(answerWorkerPrompt(a, decision, OPTIONS).optionId).not.toBe("always");
    }
    expect(() => answerWorkerPrompt(a, "approve_once", [{ optionId: "always", label: "", kind: "allow_always" }])).toThrow(LeadRefusal);
    expect(() => answerWorkerPrompt(a, "deny", [{ optionId: "always", label: "", kind: "allow_always" }])).toThrow(LeadRefusal);
  });

  test("a held prompt becomes an open worker_prompt approval", () => {
    const a = approvalForPrompt(task(), "g1", "w1", req({ command: "make lint" }), CHECKOUT, 5);
    expect(a).toMatchObject({
      kind: "worker_prompt", taskId: "t1", goalId: "g1", workerId: "w1", command: "make lint",
      commandExact: true, hard: false, state: "open", createdAt: 5,
      permission: { permissionId: "p1", allowOnceOptionId: "once", rejectOptionId: "no" },
    });
  });

  test("a prompt without a command shows its title and is never exact", () => {
    const a = approvalForPrompt(task(), undefined, "w1", req({ command: undefined, commandExact: true, title: "Edit src/a.ts" }), CHECKOUT, 5);
    expect(a.command).toBe("Edit src/a.ts");
    expect(a.commandExact).toBe(false);
    expect(a.goalId).toBeUndefined();
  });

  test("approve_task makes the next identical prompt auto-answer", () => {
    const t = task();
    const a = approvalForPrompt(t, "g1", "w1", req({ command: "make lint" }), CHECKOUT, 5);
    const answer = answerWorkerPrompt(a, "approve_task", OPTIONS);
    expect(answer).toEqual({ optionId: "once", addApproved: "make lint" });
    expect(decideWorkerPrompt(facts({ command: "make lint" }), t, BASE).answer).toBe("ask");
    t.approvedCommands.push({ command: answer.addApproved!, approvalId: a.id, at: 6 });
    expect(decideWorkerPrompt(facts({ command: "make  lint" }), t, BASE)).toEqual({ answer: "allow", reason: "approved_command" });
  });

  test("approve_once and deny choose their own option and add nothing", () => {
    const a = approvalForPrompt(task(), "g1", "w1", req(), CHECKOUT, 5);
    expect(answerWorkerPrompt(a, "approve_once", OPTIONS)).toEqual({ optionId: "once" });
    expect(answerWorkerPrompt(a, "deny", OPTIONS)).toEqual({ optionId: "no" });
  });

  test("approve_task on a non-exact approval is refused with APPROVE_ONCE_ONLY", () => {
    const a = approvalForPrompt(task(), "g1", "w1", req({ commandExact: false }), CHECKOUT, 5);
    expect(a.commandExact).toBe(false);
    try {
      answerWorkerPrompt(a, "approve_task", OPTIONS);
      throw new Error("expected a refusal");
    } catch (e) {
      expect((e as LeadRefusal).code).toBe("APPROVE_ONCE_ONLY");
    }
    expect(answerWorkerPrompt(a, "approve_once", OPTIONS).optionId).toBe("once");
  });

  test("approve_task on a HARD-floor command is refused", () => {
    const a = approvalForPrompt(task(), "g1", "w1", req({ command: "mkfs.ext4 /dev/sda1" }), CHECKOUT, 5);
    expect(a.hard).toBe(true);
    expect(a.risk).toBeTruthy();
    try {
      answerWorkerPrompt(a, "approve_task", OPTIONS);
      throw new Error("expected a refusal");
    } catch (e) {
      expect((e as LeadRefusal).code).toBe("APPROVE_ONCE_ONLY");
    }
    expect(answerWorkerPrompt(a, "approve_once", OPTIONS).optionId).toBe("once");
  });
});

describe("the publish arm", () => {
  const { makeRepo, git } = require("./support") as typeof import("./support");
  let repo = "";
  let tip = "";
  const pubTask = (over: Record<string, unknown> = {}): LeadTask => ({ ...task(), publishes: "l1", ...over }) as LeadTask;
  const publish = () => ({ branch: "feat-pr", from: "development", remote: "origin", tipSha: tip });
  const ask = (command: string, t: LeadTask = pubTask(), over: Partial<WorkerPromptFacts> = {}) =>
    decideWorkerPrompt(facts({ command, checkoutPath: repo, hooksInCheckout: false, ...over }), t, BASE, publish());

  function setup() {
    repo = makeRepo();
    git(repo, "branch", "feat-pr");
    tip = git(repo, "rev-parse", "refs/heads/feat-pr");
  }
  function teardown() {
    rmSync(repo, { recursive: true, force: true });
  }

  test("the exact push and pull request are allowed", () => {
    setup();
    try {
      expect(ask("git push origin feat-pr")).toEqual({ answer: "allow", reason: "publish" });
      expect(ask("gh pr create --base development --head feat-pr --fill")).toEqual({ answer: "allow", reason: "publish" });
      expect(ask("gh pr create --fill --draft --head feat-pr --base development").answer).toBe("allow");
    } finally {
      teardown();
    }
  });

  test("every variant asks", () => {
    setup();
    try {
      for (const c of [
        "git push --force origin feat-pr",
        "git push -f origin feat-pr",
        "git push origin +feat-pr",
        "git push origin other",
        "git push origin HEAD:x",
        "git push origin feat-pr:main",
        "git push upstream feat-pr",
        "git push -u origin feat-pr",
        "git push origin feat-pr --tags",
        "git push origin 'feat-pr'",
        "git push origin feat-pr; rm -rf .",
        "gh pr create --base development --head feat-pr",
        "gh pr create --base development --head feat-pr --fill --repo other/x",
        "gh pr create --base development --head feat-pr --fill -R other/x",
        "gh pr create --base development --head feat-pr --fill --web",
        "gh pr create --base development --head feat-pr --fill --title hi",
        "gh pr create --base development --head feat-pr --fill --body hi",
        "gh pr create --base main --head feat-pr --fill",
        "gh pr create --base development --head feat-pr --head feat-pr --fill",
        "gh pr create --base development --head other --fill",
        "gh pr create --base --head feat-pr --fill",
      ]) {
        expect([c, ask(c).answer]).toEqual([c, "ask"]);
      }
    } finally {
      teardown();
    }
  });

  test("a push asks when the branch moved, when hooks may run, or for an ordinary task", () => {
    setup();
    try {
      expect(ask("git push origin feat-pr", pubTask(), { hooksInCheckout: true }).answer).toBe("ask");
      expect(ask("git push origin feat-pr", pubTask(), { hooksInCheckout: undefined }).answer).toBe("ask");
      expect(ask("git push origin feat-pr", task()).answer).toBe("ask");
      expect(ask("gh pr create --base development --head feat-pr --fill", task()).answer).toBe("ask");
      expect(ask("git push origin feat-pr", pubTask({ hold: { reason: "stuck", at: 1 } })).answer).toBe("ask");
      git(repo, "-c", "user.email=t@e.com", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "x");
      git(repo, "branch", "-f", "feat-pr", "HEAD");
      expect(ask("git push origin feat-pr").answer).toBe("ask");
    } finally {
      teardown();
    }
  });

  test("no publish facts means no publish arm", () => {
    setup();
    try {
      expect(decideWorkerPrompt(facts({ command: "git push origin feat-pr", checkoutPath: repo, hooksInCheckout: false }), pubTask(), BASE).answer).toBe("ask");
    } finally {
      teardown();
    }
  });

  test("routine git is unchanged", () => {
    expect(decideWorkerPrompt(facts({ command: "git status -s" }), task(), BASE)).toEqual({ answer: "allow", reason: "routine_git" });
  });
});

describe("chains", () => {
  const OBSERVED = "git add src/a.ts src/b.ts && git commit -m 'x' && git merge development && git log";
  const chain = (command: string, over: Partial<WorkerPromptFacts> = {}, t: LeadTask = task()) =>
    decideWorkerPrompt(facts({ command, hooksInCheckout: false, ...over }), t, BASE);

  test("a chain of routine git is allowed, with each part's reason", () => {
    expect(chain(OBSERVED)).toEqual({
      answer: "allow",
      reason: "chain",
      parts: [
        { command: "git add src/a.ts src/b.ts", reason: "routine_git" },
        { command: "git commit -m 'x'", reason: "routine_git" },
        { command: "git merge development", reason: "routine_git" },
        { command: "git log", reason: "routine_git" },
      ],
    });
    expect(chain("git log A; git log B").answer).toBe("allow");
  });

  test("the hooks rule applies to a commit that is not the first part", () => {
    expect(chain(OBSERVED, { hooksInCheckout: undefined }).answer).toBe("ask");
    expect(chain(OBSERVED, { hooksInCheckout: true }).answer).toBe("ask");
    expect(chain("git status && git commit -m 'x'", { hooksInCheckout: true }).answer).toBe("ask");
  });

  test("allowed and approved commands may be chained", () => {
    expect(chain("bun run check && git status", {}, task(["bun run check"]))).toMatchObject({ answer: "allow", reason: "chain" });
    expect(chain("make lint; git status", {}, task([], ["make lint"])).answer).toBe("allow");
  });

  test("a one-time approval covers one part only", () => {
    const once = task();
    once.approvedCommands.push({ command: "make lint", approvalId: "a2", at: 1, once: true });
    expect(chain("make lint; git status", {}, once).answer).toBe("allow");
    expect(chain("make lint; make lint", {}, once).answer).toBe("ask");
  });

  test("any part that would ask makes the chain ask", () => {
    expect(chain("bun test && rm -rf .").answer).toBe("ask");
    expect(chain("git status && curl x").answer).toBe("ask");
    expect(chain("git status && git push origin b").answer).toBe("ask");
    expect(chain("bun run check && git status", {}, task(["bun run"])).answer).toBe("ask");
  });

  test("shell syntax that hides a command is refused", () => {
    for (const c of [
      "git status | sh", "git status || id", "git status & id", "git status > f", "git status 2>&1",
      "git status && (id)", "git status; $x", "git status; `id`", "git status # x", "git status;\nid",
      "git status && git log --%", "git status ‘;’ id",
    ]) {
      expect([c, chain(c).answer]).toEqual([c, "ask"]);
    }
  });

  test("an inexact command, or a cwd outside the copy, asks", () => {
    expect(chain("git status && git log", { commandExact: false }).answer).toBe("ask");
    expect(chain("git status && git log", { cwd: tmpdir() }).answer).toBe("ask");
  });

  test("a chain never matches the publish arm", () => {
    const { makeRepo, git } = require("./support") as typeof import("./support");
    const repo = makeRepo();
    try {
      git(repo, "branch", "feat-pr");
      const tipSha = git(repo, "rev-parse", "refs/heads/feat-pr");
      const publish = { branch: "feat-pr", from: "development", remote: "origin", tipSha };
      const t = { ...task(), publishes: "l1" } as LeadTask;
      const run = (command: string, commandShell?: "posix" | "powershell") =>
        decideWorkerPrompt(facts({ command, checkoutPath: repo, hooksInCheckout: false, ...(commandShell ? { commandShell } : {}) }), t, BASE, publish);
      expect(run("git push origin feat-pr")).toEqual({ answer: "allow", reason: "publish" });
      expect(run("git push origin feat-pr", "powershell")).toEqual({ answer: "allow", reason: "publish" });
      expect(run("gh pr create --base development --head feat-pr --fill", "powershell").answer).toBe("allow");
      expect(run("git status && git push origin feat-pr").answer).toBe("ask");
      expect(run("git push origin feat-pr; git status").answer).toBe("ask");
    } finally {
      rmSync(repo, { recursive: true, force: true });
    }
  });

  test("a PowerShell-shelled exact allowed command is allowed", () => {
    expect(decideWorkerPrompt(facts({ command: "bun run check", commandShell: "powershell" }), task(["bun run check"]), BASE))
      .toEqual({ answer: "allow", reason: "allowed_command" });
  });

  test("a backslash outside quotes needs PowerShell", () => {
    const t = task(["bun run check"]);
    const ps = (c: string, commandShell?: "posix" | "powershell") =>
      decideWorkerPrompt(facts({ command: c, hooksInCheckout: false, ...(commandShell ? { commandShell } : {}) }), t, BASE, undefined, "linux").answer;
    expect(ps("bun run check; git add .", "powershell")).toBe("allow");
    expect(ps("git add a\\b; git status", "powershell")).toBe("ask");
    expect(ps("git add a\\b; git status")).toBe("ask");
  });
});

describe("cd as the first part of a chain", () => {
  let copy = "";
  const T = () => task(["bun test"]);
  const run = (command: string, commandShell?: "posix" | "powershell", platform: NodeJS.Platform = process.platform) =>
    decideWorkerPrompt(
      facts({ command, checkoutPath: copy, hooksInCheckout: false, ...(commandShell ? { commandShell } : {}) }),
      T(), BASE, undefined, platform,
    );
  const own = () => copy.replace(/\\/g, "/");
  const setup = () => {
    copy = mkdtempSync(join(tmpdir(), "antgrid-wa-cd-"));
    mkdirSync(join(copy, "sub"));
  };
  const teardown = () => rmSync(copy, { recursive: true, force: true });
  const shellFor = process.platform === "win32" ? "powershell" : "posix";

  test("an absolute path to the copy root is allowed, a subdirectory is not", () => {
    setup();
    try {
      const target = process.platform === "win32" ? own() : copy;
      expect(run(`cd ${target} && bun test`, shellFor).answer).toBe("allow");
      expect(run(`cd ${target}/sub && bun test`, shellFor).answer).toBe("ask");
      expect(run(`cd ${target}/sub`, shellFor).answer).toBe("ask");
      expect(run(`cd ${target} && git status`, shellFor).answer).toBe("allow");
      expect(run(`cd ${target}/sub && git status`, shellFor).answer).toBe("ask");
      expect(run(`cd ${target}`, shellFor)).toEqual({ answer: "allow", reason: "cd_own_copy" });
    } finally {
      teardown();
    }
  });

  test("routine git asks when the reported cwd is not the copy root", () => {
    setup();
    try {
      const at = (cwd: string, command: string) =>
        decideWorkerPrompt(facts({ command, checkoutPath: copy, cwd, hooksInCheckout: false }), T(), BASE).answer;
      expect(at(join(copy, "sub"), "git status")).toBe("ask");
      expect(at(join(copy, "sub"), "bun test && git status")).toBe("ask");
      expect(at(copy, "git status")).toBe("allow");
      expect(at(join(copy, "sub"), "bun test")).toBe("allow");
    } finally {
      teardown();
    }
  });

  test("everything else about cd asks", () => {
    setup();
    try {
      const t = process.platform === "win32" ? own() : copy;
      for (const c of [
        `cd ${t}/.. && bun test`, "cd sub && bun test", "cd ~ && git status", "cd - && git status", "cd && git status",
        `cd -P ${t} && git status`, `bun test && cd ${t}`, `cd ${t} && cd ${t} && git status`,
        `cd ${t}; cd ${t}`, "cd $HOME && git status", "cd \\\\server\\share && git status", "cd //server/share && git status",
        `cd ${t} ${t}`, `cd '${t}/sub' x`,
      ]) {
        expect([c, run(c, shellFor).answer]).toEqual([c, "ask"]);
      }
    } finally {
      teardown();
    }
  });

  test("a link that leads out of the copy asks", () => {
    setup();
    const outside = mkdtempSync(join(tmpdir(), "antgrid-wa-out-"));
    try {
      try {
        symlinkSync(outside, join(copy, "link"), "junction");
      } catch {
        return;
      }
      const t = process.platform === "win32" ? own() : copy;
      expect(run(`cd ${t}/link && bun test`, shellFor).answer).toBe("ask");
    } finally {
      rmSync(outside, { recursive: true, force: true });
      teardown();
    }
  });

  test("a posix path form on a non-Windows host", () => {
    setup();
    try {
      expect(run(`cd ${copy} && bun test`, "posix", "linux").answer).toBe(process.platform === "win32" ? "ask" : "allow");
    } finally {
      teardown();
    }
  });

  test.if(process.platform === "win32")("Windows path forms depend on the shell", () => {
    setup();
    try {
      const real = realpathSync(copy);
      const drive = real[0]!;
      const msys = `/${drive.toLowerCase()}${real.slice(2).replace(/\\/g, "/")}`;
      const win = real.replace(/\\/g, "/");
      expect(run(`cd ${msys} && bun test`, "posix").answer).toBe("allow");
      expect(run(`cd ${msys} && bun test`, "powershell").answer).toBe("ask");
      expect(run(`cd ${real} && bun test`, "posix").answer).toBe("ask");
      expect(run(`cd ${real} && bun test`, "powershell").answer).toBe("allow");
      expect(run(`cd ${win} && bun test`).answer).toBe("allow");
      expect(run(`cd ${real} && bun test`).answer).toBe("ask");
      expect(run(`cd ${drive.toLowerCase()}${win.slice(1)} && bun test`, "powershell").answer).toBe("allow");
      expect(run(`cd '${real}' && bun test`, "powershell").answer).toBe("allow");
      expect(run("cd \\\\server\\share && git status", "powershell").answer).toBe("ask");
    } finally {
      teardown();
    }
  });
});

describe("promptRunsGitHooks", () => {
  test("is true when any part commits, merges or pushes", () => {
    expect(promptRunsGitHooks("git status && git commit -m 'x'")).toBe(true);
    expect(promptRunsGitHooks("cd /x && git push o b")).toBe(true);
    expect(promptRunsGitHooks("git merge development")).toBe(true);
    expect(promptRunsGitHooks("git status; git log")).toBe(false);
  });
});
