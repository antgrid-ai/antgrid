import { describe, it, expect, beforeEach, afterEach, setSystemTime } from "bun:test";
import {
  chmodSync, existsSync, mkdirSync, mkdtempSync, rmSync, utimesSync, writeFileSync,
} from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import {
  runFetch, sweepStaleTmpPacks, sweepStaleTmpPacksOnce, type FetchSpawn,
} from "../src/git-fetch";

function scriptSpawn(script: string, extraEnv: Record<string, string> = {}): FetchSpawn {
  return (_args, cwd) =>
    Bun.spawn([process.execPath, "-e", script], {
      cwd,
      env: { ...process.env, ...extraEnv },
      stdout: "pipe",
      stderr: "pipe",
    }) as ReturnType<FetchSpawn>;
}

function alive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

async function git(cwd: string, args: string[]): Promise<string> {
  const p = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const out = await new Response(p.stdout).text();
  await p.exited;
  return out.trim();
}

describe("runFetch supervision", () => {
  let dir: string;
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "antgrid-git-fetch-")); });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  const base = () => ({ cwd: dir, commonDir: join(dir, ".git"), remote: "origin", branches: ["main"] });

  it("a process that keeps reporting progress and exits 0 is ok", async () => {
    const spawn = scriptSpawn(
      `let n=0; const t=setInterval(()=>{ process.stderr.write("Receiving objects: "+(++n)+"\\n"); if(n>=5){clearInterval(t); process.exit(0);} },50);`,
    );
    const r = await runFetch({ ...base(), spawn, stallMs: 1000 });
    expect(r).toMatchObject({ ok: true, exitCode: 0, killed: null, failureKind: null });
    expect(r.stderr).toContain("Receiving objects: 5");
  });

  it("turns off auto gc and maintenance for the fetch", async () => {
    let seen: string[] = [];
    const spawn: FetchSpawn = (args, cwd) => {
      seen = args;
      return scriptSpawn(`process.exit(0);`)(args, cwd);
    };
    await runFetch({ ...base(), branches: ["main", "feat"], spawn });
    const verb = seen.indexOf("fetch");
    expect(seen.slice(0, verb)).toEqual(["-c", "gc.auto=0", "-c", "maintenance.auto=false"]);
    expect(seen.slice(verb)).toEqual(["fetch", "--progress", "origin", "main", "feat"]);
  });

  it("kills a process that goes silent", async () => {
    const spawn = scriptSpawn(`process.stderr.write("hello\\n"); setInterval(()=>{},1000);`);
    const r = await runFetch({ ...base(), spawn, stallMs: 300, settleMs: 10 });
    expect(r.ok).toBe(false);
    expect(r.killed).toBe("stall");
    expect(r.exitCode).toBe(124);
    expect(r.failureKind).toBe("unknown");
  });

  it("lets a chatty process outlive the stall window until the hard cap", async () => {
    const spawn = scriptSpawn(`setInterval(()=>process.stderr.write("."),50);`);
    const started = Date.now();
    const r = await runFetch({ ...base(), spawn, stallMs: 300, capMs: 1000, settleMs: 10 });
    expect(r.killed).toBe("cap");
    expect(Date.now() - started).toBeGreaterThan(900);
  });

  it("keeps only the tail of stderr", async () => {
    const spawn = scriptSpawn(`process.stderr.write("x".repeat(50000)+"END\\n"); process.exit(1);`);
    const r = await runFetch({ ...base(), spawn });
    expect(r.ok).toBe(false);
    expect(r.stderr.length).toBeLessThanOrEqual(8 * 1024);
    expect(r.stderr).toContain("END");
  });

  it.skipIf(process.platform !== "win32")("kills the whole process tree on Windows", async () => {
    const script = `
      const c = Bun.spawn([process.execPath, "-e", "setInterval(()=>{},1000)"], { stdout: "ignore", stderr: "ignore" });
      process.stderr.write("CHILD:" + c.pid + "\\n");
      setInterval(()=>{},1000);`;
    const r = await runFetch({ ...base(), spawn: scriptSpawn(script), stallMs: 500, settleMs: 10 });
    expect(r.killed).toBe("stall");
    const pid = Number(/CHILD:(\d+)/.exec(r.stderr)?.[1]);
    expect(pid).toBeGreaterThan(0);
    expect(alive(pid)).toBe(false);
  });
});

describe("runFetch tmp pack cleanup", () => {
  let dir: string;
  let pack: string;
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), "antgrid-git-fetch-"));
    pack = join(dir, ".git", "objects", "pack");
    mkdirSync(pack, { recursive: true });
  });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  const opts = (spawn: FetchSpawn) => ({
    cwd: dir, commonDir: join(dir, ".git"), remote: "origin", branches: ["main"],
    spawn, stallMs: 400, settleMs: 100,
  });

  const onWindows = it.skipIf(process.platform !== "win32");

  onWindows("removes the tmp pack the killed run left, keeps one that predates it", async () => {
    writeFileSync(join(pack, "tmp_pack_old"), "old");
    const spawn = scriptSpawn(
      `require("fs").writeFileSync(process.env.PACK+"/tmp_pack_new","data"); process.stderr.write("x\\n"); setInterval(()=>{},1000);`,
      { PACK: pack },
    );
    const r = await runFetch(opts(spawn));
    expect(r.killed).toBe("stall");
    expect(existsSync(join(pack, "tmp_pack_new"))).toBe(false);
    expect(existsSync(join(pack, "tmp_pack_old"))).toBe(true);
  });

  onWindows("deletes a read-only tmp pack", async () => {
    const spawn = scriptSpawn(
      `const fs=require("fs"); const p=process.env.PACK+"/tmp_pack_ro"; fs.writeFileSync(p,"d"); fs.chmodSync(p,0o444); process.stderr.write("x\\n"); setInterval(()=>{},1000);`,
      { PACK: pack },
    );
    await runFetch(opts(spawn));
    expect(existsSync(join(pack, "tmp_pack_ro"))).toBe(false);
  });

  onWindows("leaves a file that is still being written", async () => {
    const spawn = scriptSpawn(
      `const fs=require("fs"); const p=process.env.PACK+"/tmp_pack_busy"; fs.writeFileSync(p,"d");
       process.stderr.write("x\\n");
       setInterval(()=>{},1000);`,
      { PACK: pack },
    );
    // A second writer (standing in for the user's own fetch) keeps growing it
    // through the settle window.
    const busy = join(pack, "tmp_pack_busy");
    const grower = setInterval(() => {
      try { writeFileSync(busy, "x".repeat(Math.floor(Math.random() * 1000) + 10), { flag: "a" }); } catch { /* not created yet */ }
    }, 20);
    try {
      const r = await runFetch({ ...opts(spawn), settleMs: 300 });
      expect(r.killed).toBe("stall");
    } finally {
      clearInterval(grower);
    }
    expect(existsSync(busy)).toBe(true);
  });

  it.skipIf(process.platform === "win32")("off Windows removes the killed run's pack after returning", async () => {
    const spawn = scriptSpawn(
      `require("fs").writeFileSync(process.env.PACK+"/tmp_pack_k","d"); process.stderr.write("x\\n"); setInterval(()=>{},1000);`,
      { PACK: pack },
    );
    const r = await runFetch({ ...opts(spawn), settleMs: 300 });
    expect(r.killed).toBe("stall");
    expect(existsSync(join(pack, "tmp_pack_k"))).toBe(true);
    const end = Date.now() + 3000;
    while (existsSync(join(pack, "tmp_pack_k")) && Date.now() < end) await new Promise((res) => setTimeout(res, 25));
    expect(existsSync(join(pack, "tmp_pack_k"))).toBe(false);
  });

  it("does not touch tmp files after a successful run", async () => {
    const spawn = scriptSpawn(
      `require("fs").writeFileSync(process.env.PACK+"/tmp_pack_x","d"); process.exit(0);`,
      { PACK: pack },
    );
    const r = await runFetch(opts(spawn));
    expect(r.ok).toBe(true);
    expect(existsSync(join(pack, "tmp_pack_x"))).toBe(true);
  });
});

describe("sweepStaleTmpPacks", () => {
  let dir: string;
  let pack: string;
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), "antgrid-git-sweep-"));
    pack = join(dir, "objects", "pack");
    mkdirSync(pack, { recursive: true });
  });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("removes old tmp files only, including read-only ones", async () => {
    const old = join(pack, "tmp_pack_old");
    const idx = join(pack, "tmp_idx_old");
    writeFileSync(old, "o");
    writeFileSync(idx, "o");
    chmodSync(old, 0o444);
    writeFileSync(join(pack, "tmp_pack_fresh"), "f");
    writeFileSync(join(pack, "pack-abc.pack"), "keep");
    const twoDays = new Date(Date.now() - 2 * 24 * 3600 * 1000);
    utimesSync(old, twoDays, twoDays);
    utimesSync(idx, twoDays, twoDays);
    utimesSync(join(pack, "pack-abc.pack"), twoDays, twoDays);

    expect(await sweepStaleTmpPacks(dir)).toBe(2);
    expect(existsSync(old)).toBe(false);
    expect(existsSync(idx)).toBe(false);
    expect(existsSync(join(pack, "tmp_pack_fresh"))).toBe(true);
    expect(existsSync(join(pack, "pack-abc.pack"))).toBe(true);
  });

  it("a missing pack dir is zero, not an error", async () => {
    expect(await sweepStaleTmpPacks(join(dir, "nope"))).toBe(0);
  });

  it("Once sweeps a repo at most once a day", async () => {
    const f = join(pack, "tmp_pack_a");
    writeFileSync(f, "a");
    const old = new Date(Date.now() - 3 * 24 * 3600 * 1000);
    utimesSync(f, old, old);
    expect(await sweepStaleTmpPacksOnce(dir)).toBe(1);

    const g = join(pack, "tmp_pack_b");
    writeFileSync(g, "b");
    utimesSync(g, old, old);
    expect(await sweepStaleTmpPacksOnce(dir)).toBe(0);
    expect(existsSync(g)).toBe(true);

    setSystemTime(new Date(Date.now() + 24 * 3600 * 1000 + 1000));
    try {
      expect(await sweepStaleTmpPacksOnce(dir)).toBe(1);
      expect(existsSync(g)).toBe(false);
    } finally {
      setSystemTime();
    }
  });
});

describe("runFetch against real git", () => {
  let root: string;
  beforeEach(() => { root = mkdtempSync(join(tmpdir(), "antgrid-git-fetch-real-")); });
  afterEach(() => rmSync(root, { recursive: true, force: true }));

  async function setup() {
    const bare = join(root, "origin.git");
    const work = join(root, "work");
    const other = join(root, "other");
    await git(root, ["init", "--bare", "-b", "main", bare]);
    await git(root, ["clone", bare, work]);
    for (const d of [work]) {
      await git(d, ["config", "user.email", "t@antgrid.local"]);
      await git(d, ["config", "user.name", "T"]);
    }
    await git(work, ["checkout", "-b", "main"]);
    writeFileSync(join(work, "f.txt"), "1");
    await git(work, ["add", "."]);
    await git(work, ["commit", "-m", "one"]);
    await git(work, ["push", "-u", "origin", "main"]);
    await git(work, ["push", "origin", "main:side"]);
    await git(root, ["clone", bare, other]);
    await git(other, ["config", "user.email", "o@antgrid.local"]);
    await git(other, ["config", "user.name", "O"]);
    return { work, other };
  }

  it("fetches one branch, then two branches in a single command", async () => {
    const { work, other } = await setup();
    await git(other, ["checkout", "main"]);
    writeFileSync(join(other, "g.txt"), "2");
    await git(other, ["add", "."]);
    await git(other, ["commit", "-m", "two"]);
    await git(other, ["push", "origin", "main:main", "main:side"]);
    const tip = await git(other, ["rev-parse", "HEAD"]);
    const common = join(work, ".git");

    const r1 = await runFetch({ cwd: work, commonDir: common, remote: "origin", branches: ["main"] });
    expect(r1.ok).toBe(true);
    expect(await git(work, ["rev-parse", "refs/remotes/origin/main"])).toBe(tip);
    expect(await git(work, ["rev-parse", "refs/remotes/origin/side"])).not.toBe(tip);

    const r2 = await runFetch({ cwd: work, commonDir: common, remote: "origin", branches: ["main", "side"] });
    expect(r2.ok).toBe(true);
    expect(await git(work, ["rev-parse", "refs/remotes/origin/side"])).toBe(tip);
  });

  it("classifies a missing remote", async () => {
    const { work } = await setup();
    const r = await runFetch({
      cwd: work, commonDir: join(work, ".git"), remote: "nowhere", branches: ["main"],
    });
    expect(r.ok).toBe(false);
    expect(r.killed).toBeNull();
    expect(r.failureKind).toBe("no-remote");
  });
});
