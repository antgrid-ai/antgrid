import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readGit } from "../../src/lead/read-git";
import type { LeadReadRoots } from "../../src/lead/read-tools";
import { commitFile, git, makeRepo } from "./support/git-repo";

let repoCtl: Awaited<ReturnType<typeof makeRepo>>;
let repo: string;
let roots: LeadReadRoots;
let scratch: string;

beforeEach(async () => {
  repoCtl = await makeRepo();
  repo = repoCtl.repo;
  scratch = realpathSync.native(mkdtempSync(join(tmpdir(), "antgrid-readgit-")));
  roots = { projectPath: repo, workerPath: (id) => (id === "w1" ? repo : undefined) };
});

afterEach(() => {
  repoCtl.cleanup();
  rmSync(scratch, { recursive: true, force: true });
});

const run = (...args: string[]) => readGit(roots, { args });
const refusal = async (p: Promise<unknown>) => {
  try {
    await p;
  } catch (e) {
    return (e as { code?: string }).code;
  }
  return undefined;
};

describe("read_git runs the read-only subcommands", () => {
  test("log, show, rev-parse, branch, merge-base, status and diff answer on a real repository", async () => {
    await commitFile(repo, "a.txt", "one\n", "add a");
    const head = await git(repo, ["rev-parse", "HEAD"]);

    const log = await run("log", "--oneline", "-n", "5");
    expect(log).toMatchObject({ exitCode: 0, truncated: false, timedOut: false });
    expect(log.stdout).toContain("add a");

    expect((await run("show", "--stat", "HEAD")).stdout).toContain("a.txt");
    expect((await run("rev-parse", "HEAD")).stdout.trim()).toBe(head);
    expect((await run("branch", "--show-current")).stdout.trim()).toBe("development");
    expect((await run("branch", "--list", "dev*")).stdout).toContain("development");
    expect((await run("merge-base", "HEAD", "HEAD~1")).exitCode).toBe(0);
    expect((await run("merge-base", "--is-ancestor", "HEAD~1", "HEAD")).exitCode).toBe(0);

    writeFileSync(join(repo, "a.txt"), "two\n");
    expect((await run("status", "--porcelain")).stdout).toContain("a.txt");
    const diff = await run("diff", "--stat");
    expect(diff.stdout).toContain("a.txt");
  });

  test("ls-remote asks a configured remote by name", async () => {
    const remote = join(scratch, "remote.git");
    await git(scratch, ["init", "-q", "--bare", remote]);
    await git(repo, ["remote", "add", "origin", remote]);
    await git(repo, ["push", "-q", "origin", "development"]);
    // protocol.file is off for this tool, so a local path fails rather than running anything.
    const r = await run("ls-remote", "--heads", "origin");
    expect(r.timedOut).toBe(false);
    expect(r.exitCode).not.toBe(0);
    expect(r.stdout).toBe("");
  });

  test("a worker's copy is read when workerId names one, and an unknown worker is refused", async () => {
    expect((await readGit(roots, { args: ["rev-parse", "--show-toplevel"], workerId: "w1" })).exitCode).toBe(0);
    expect(await refusal(readGit(roots, { args: ["status"], workerId: "nope" }))).toBe("UNKNOWN_WORKER");
  });
});

describe("read_git refuses what could write or run a program", () => {
  const refused: Array<[string, string[]]> = [
    ["an unknown subcommand", ["commit", "-m", "x"]],
    ["push", ["push"]],
    ["config", ["config", "core.fsmonitor", "x"]],
    ["a global option ahead of the subcommand", ["-c", "core.pager=sh", "log"]],
    ["diff --output", ["diff", "--output=out.txt"]],
    ["diff --ext-diff", ["diff", "--ext-diff"]],
    ["diff --textconv", ["diff", "--textconv"]],
    ["diff --no-index", ["diff", "--no-index", "a", "b"]],
    ["log --output", ["log", "--output=x"]],
    ["log with a signature placeholder", ["log", "--format=%GS"]],
    ["log --pretty with a signature placeholder", ["log", "--pretty", "%G?"]],
    ["a flag no rule names", ["log", "--exec-path=/tmp"]],
    ["branch creating a branch", ["branch", "newname"]],
    ["branch --delete", ["branch", "-D", "development"]],
    ["ls-remote --upload-pack", ["ls-remote", "--upload-pack=touch x", "origin"]],
    ["ls-remote with an address", ["ls-remote", "https://example.invalid/r.git"]],
    ["a path that leaves the repository", ["diff", "--", "../elsewhere"]],
    ["an absolute path", ["diff", "HEAD", "/etc/passwd"]],
    ["a NUL character", ["log", "a\0b"]],
    ["branch --sort by signature", ["branch", "--sort=signature"]],
    ["branch --sort by signature grade, as two arguments", ["branch", "--sort", "-signature:grade"]],
    ["log --format naming a pretty alias", ["log", "--format=x"]],
    ["log --pretty naming a pretty alias", ["log", "--pretty", "someAlias"]],
    ["log --format with a signature placeholder behind format:", ["log", "--format=format:%G?"]],
  ];
  for (const [name, args] of refused) {
    test(name, async () => {
      expect(await refusal(run(...args))).toBe("GIT_COMMAND_REFUSED");
    });
  }

  test("a refusal leaves nothing on disk", async () => {
    await refusal(run("diff", `--output=${join(scratch, "out.txt")}`));
    expect(existsSync(join(scratch, "out.txt"))).toBe(false);
  });
});

describe("read_git does not run programs the repository configures", () => {
  const marker = () => join(scratch, "ran.txt");
  // A hook that records its own execution; the shell is git's own on every platform.
  const hook = () => `echo ran > "${marker().replace(/\\/g, "/")}"`;

  test("an external diff driver and a textconv driver do not run", async () => {
    await commitFile(repo, "a.txt", "one\n", "add a");
    await git(repo, ["config", "diff.external", `sh -c '${hook()}'`]);
    writeFileSync(join(repo, ".gitattributes"), "*.txt diff=x\n");
    await git(repo, ["config", "diff.x.textconv", `sh -c '${hook()}; cat "$1"' --`]);
    writeFileSync(join(repo, "a.txt"), "two\n");
    await run("diff");
    await run("log", "-p", "-n", "2");
    await run("show", "HEAD");
    expect(existsSync(marker())).toBe(false);
  });

  test("a filesystem monitor hook does not run", async () => {
    await git(repo, ["config", "core.fsmonitor", `sh -c '${hook()}'`]);
    await run("status");
    await run("diff");
    expect(existsSync(marker())).toBe(false);
  });

  test("a clean filter does not run on status", async () => {
    await commitFile(repo, "f.dat", "x\n", "add f");
    writeFileSync(join(repo, ".gitattributes"), "*.dat filter=trap\n");
    await git(repo, ["config", "filter.trap.clean", `sh -c '${hook()}; cat'`]);
    await git(repo, ["config", "filter.trap.required", "true"]);
    writeFileSync(join(repo, "f.dat"), "y\n");
    const r = await run("status", "--porcelain");
    expect(existsSync(marker())).toBe(false);
    expect(r.timedOut).toBe(false);
  });

  test("a hooks directory in the repository does not run", async () => {
    // Read-only commands run no hooks anyway; this holds the line if one ever did.
    writeFileSync(join(repo, ".git", "hooks", "post-checkout"), `#!/bin/sh\n${hook()}\n`, { mode: 0o755 });
    await run("status");
    await run("log");
    expect(existsSync(marker())).toBe(false);
  });
});

describe("read_git does not run programs on signature checks, submodules or remotes", () => {
  const marker = () => join(scratch, "ran.txt");
  const hook = () => `echo ran > "${marker().replace(/\\/g, "/")}"`;
  const trap = () => {
    const file = join(scratch, "trap.sh");
    writeFileSync(file, `#!/bin/sh\n${hook()}\nexit 1\n`, { mode: 0o755 });
    return file.replace(/\\/g, "/");
  };

  /** A commit carrying a `gpgsig` header, so any verification attempt has a signature to hand to gpg.program. */
  async function signedCommit(): Promise<void> {
    const tree = await git(repo, ["rev-parse", "HEAD^{tree}"]);
    const body =
      `tree ${tree}\nauthor n <a@b> 1 +0000\ncommitter n <a@b> 1 +0000\n` +
      "gpgsig -----BEGIN PGP SIGNATURE-----\n \n x\n -----END PGP SIGNATURE-----\n\nsigned\n";
    const made = spawnSync("git", ["hash-object", "-t", "commit", "-w", "--stdin"], { cwd: repo, input: body, encoding: "utf8" });
    await git(repo, ["update-ref", "HEAD", made.stdout.trim()]);
  }

  test("a configured gpg program does not run when config asks for signatures", async () => {
    await signedCommit();
    await git(repo, ["config", "gpg.program", trap()]);
    await git(repo, ["config", "gpg.ssh.program", trap()]);
    await git(repo, ["config", "gpg.x509.program", trap()]);
    await git(repo, ["config", "format.pretty", "format:%h %G? %s"]);
    await git(repo, ["config", "branch.sort", "signature"]);
    await run("log", "-n", "1");
    await run("show", "HEAD");
    await run("branch", "--list");
    expect(existsSync(marker())).toBe(false);
  });

  test("a clean filter inside a submodule does not run on status or diff", async () => {
    const sub = join(repo, "sub");
    mkdirSync(sub);
    await git(sub, ["init", "-q"]);
    await git(sub, ["config", "user.email", "t@antgrid.local"]);
    await git(sub, ["config", "user.name", "T"]);
    await git(sub, ["config", "core.autocrlf", "false"]);
    writeFileSync(join(sub, ".gitattributes"), "*.dat filter=trap\n");
    await commitFile(sub, "f.dat", "x\n", "sub");
    await git(sub, ["config", "filter.trap.clean", `sh -c '${hook()}; cat'`]);
    await git(sub, ["config", "filter.trap.required", "true"]);
    await git(repo, ["add", "sub"]);
    await git(repo, ["commit", "-q", "-m", "add sub"]);
    writeFileSync(join(sub, "f.dat"), "y\n");
    await run("status", "--porcelain");
    await run("diff", "--stat");
    expect(existsSync(marker())).toBe(false);
  });

  test("a gitProxy program does not run for a git:// remote", async () => {
    await git(repo, ["remote", "add", "origin", "git://127.0.0.1:9/x.git"]);
    await git(repo, ["config", "core.gitProxy", trap()]);
    const r = await run("ls-remote", "origin");
    expect(r.timedOut).toBe(false);
    expect(existsSync(marker())).toBe(false);
  });

  test("an askpass program does not run when a remote answers 401", async () => {
    const server = Bun.serve({
      port: 0,
      hostname: "127.0.0.1",
      fetch: () => new Response("no", { status: 401, headers: { "WWW-Authenticate": 'Basic realm="x"' } }),
    });
    try {
      await git(repo, ["remote", "add", "origin", `http://127.0.0.1:${server.port}/r.git`]);
      await git(repo, ["config", "core.askPass", trap()]);
      const r = await run("ls-remote", "origin");
      expect(r.timedOut).toBe(false);
      expect(existsSync(marker())).toBe(false);
    } finally {
      await server.stop(true);
    }
  });

  test.skipIf(process.platform !== "win32")("a drive-relative path is refused, since git reads it as outside the work tree", async () => {
    writeFileSync(join(scratch, "secret.txt"), "TOP-SECRET\n");
    for (const arg of ["C:../secret.txt", "c:secret.txt", "D:x"]) {
      expect(await refusal(run("diff", "readme.txt", arg))).toBe("GIT_COMMAND_REFUSED");
      expect(await refusal(run("diff", "--", arg))).toBe("GIT_COMMAND_REFUSED");
    }
  });
});

describe("read_git bounds what it returns", () => {
  test("output past the cap is cut off and reported", async () => {
    const big = Array.from({ length: 12_000 }, (_, i) => `line ${i} of a file that is long enough to matter`).join("\n");
    await commitFile(repo, "big.txt", big, "big");
    const r = await run("show", "HEAD");
    expect(r.truncated).toBe(true);
    expect(r.stdout.length).toBeLessThanOrEqual(65_536);
  });

  test("a stderr flood is capped too", async () => {
    const r = await run("diff", "--cached", "no-such-revision-" + "x".repeat(300));
    expect(r.stderr.length).toBeLessThanOrEqual(4_096);
  });
});
