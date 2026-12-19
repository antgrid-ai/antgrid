import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  LIST_FILES_MAX,
  LeadRefusal,
  READ_FILE_MAX_BYTES,
  READ_FILE_MAX_LINES,
  SEARCH_MAX_MATCHES,
} from "../../src/lead/contracts";
import { buildFindRipgrepArgs } from "../../src/file-find";
import {
  buildLeadSearchArgs,
  listLeadFiles,
  readLeadFile,
  searchLead,
  setLeadRgCommand,
  type LeadReadRoots,
} from "../../src/lead/read-tools";

let base: string;
let project: string;
let outside: string;
let roots: LeadReadRoots;
let savedAbDir: string | undefined;

beforeEach(() => {
  base = realpathSync(mkdtempSync(join(tmpdir(), "lead-read-")));
  project = join(base, "project");
  outside = join(base, "outside");
  mkdirSync(project);
  mkdirSync(outside);
  mkdirSync(join(project, ".git"));
  writeFileSync(join(project, ".git", "config"), "secret");
  writeFileSync(join(project, "a.txt"), "one\ntwo\nthree\n");
  writeFileSync(join(outside, "secret.txt"), "outside needle\n");
  savedAbDir = process.env.ANTGRID_DIR;
  roots = { projectPath: project, workerPath: (id) => (id === "w1" ? join(base, "worker") : undefined) };
});
afterEach(() => {
  if (savedAbDir === undefined) delete process.env.ANTGRID_DIR;
  else process.env.ANTGRID_DIR = savedAbDir;
  setLeadRgCommand(undefined);
  rmSync(base, { recursive: true, force: true });
});

async function code(p: Promise<unknown>): Promise<string> {
  try {
    await p;
  } catch (e) {
    if (e instanceof LeadRefusal) return e.code;
    throw e;
  }
  return "none";
}

function trySymlink(target: string, path: string): boolean {
  try {
    symlinkSync(target, path, "junction");
    return true;
  } catch {
    return false;
  }
}

describe("lead read tools", () => {
  test("read_file refuses a path outside the root after realpath", async () => {
    expect(await code(readLeadFile(roots, { path: join(outside, "secret.txt") }))).toBe("PATH_NOT_ALLOWED");
    expect(await code(readLeadFile(roots, { path: "../outside/secret.txt" }))).toBe("PATH_NOT_ALLOWED");
    if (trySymlink(outside, join(project, "link"))) {
      expect(await code(readLeadFile(roots, { path: "link/secret.txt" }))).toBe("PATH_NOT_ALLOWED");
    }
  });

  test("read_file refuses .git internals and ~/.antgrid*", async () => {
    expect(await code(readLeadFile(roots, { path: ".git/config" }))).toBe("PATH_NOT_ALLOWED");
    const state = join(base, "state");
    mkdirSync(state);
    writeFileSync(join(state, "lead.json"), "{}");
    process.env.ANTGRID_DIR = state;
    if (trySymlink(state, join(project, "state-link"))) {
      expect(await code(readLeadFile(roots, { path: "state-link/lead.json" }))).toBe("PATH_NOT_ALLOWED");
    }
  });

  test("a missing file is PATH_NOT_FOUND", async () => {
    expect(await code(readLeadFile(roots, { path: "nope.txt" }))).toBe("PATH_NOT_FOUND");
  });

  test("a binary file is refused", async () => {
    writeFileSync(join(project, "bin.dat"), Buffer.from([1, 2, 0, 3]));
    expect(await code(readLeadFile(roots, { path: "bin.dat" }))).toBe("PATH_NOT_ALLOWED");
  });

  test("read_file reads a window of lines", async () => {
    const r = await readLeadFile(roots, { path: "a.txt", offset: 1, limit: 1 });
    expect(r).toEqual({ path: "a.txt", text: "two", lines: 1, truncated: true });
  });

  test("read_file stops at its line and byte caps", async () => {
    writeFileSync(join(project, "long.txt"), Array.from({ length: READ_FILE_MAX_LINES + 50 }, (_, i) => `l${i}`).join("\n"));
    const lines = await readLeadFile(roots, { path: "long.txt" });
    expect(lines.lines).toBe(READ_FILE_MAX_LINES);
    expect(lines.truncated).toBe(true);

    const row = "x".repeat(1000);
    writeFileSync(join(project, "wide.txt"), Array.from({ length: 400 }, () => row).join("\n"));
    const bytes = await readLeadFile(roots, { path: "wide.txt" });
    expect(Buffer.byteLength(bytes.text)).toBeLessThanOrEqual(READ_FILE_MAX_BYTES);
    expect(bytes.truncated).toBe(true);
  });

  test("search stops at SEARCH_MAX_MATCHES", async () => {
    writeFileSync(join(project, "many.txt"), Array.from({ length: SEARCH_MAX_MATCHES + 25 }, () => "needle").join("\n"));
    const r = await searchLead(roots, { pattern: "needle" });
    expect(r.matches.length).toBe(SEARCH_MAX_MATCHES);
    expect(r.truncated).toBe(true);
    expect(r.matches[0]).toEqual({ path: "many.txt", line: 1, text: "needle" });
  });

  test("search refuses an invalid pattern", async () => {
    expect(await code(searchLead(roots, { pattern: "(" }))).toBe("INVALID_ARGUMENT");
  });

  test("list_files stops at LIST_FILES_MAX", async () => {
    mkdirSync(join(project, "many"));
    for (let i = 0; i < LIST_FILES_MAX + 20; i++) writeFileSync(join(project, "many", `f${i}.txt`), "");
    const r = await listLeadFiles(roots, { under: "many" });
    expect(r.files.length).toBe(LIST_FILES_MAX);
    expect(r.truncated).toBe(true);
  }, 30_000);

  test("list_files narrows by glob and never lists .git", async () => {
    writeFileSync(join(project, "b.md"), "");
    const r = await listLeadFiles(roots, { glob: "*.md" });
    expect(r.files).toEqual(["b.md"]);
    const all = await listLeadFiles(roots, {});
    expect(all.files.some((f) => f.startsWith(".git/"))).toBe(false);
  });

  test("a symlink out of the root is not returned by search or list_files", async () => {
    if (!trySymlink(outside, join(project, "escape"))) return;
    const listed = await listLeadFiles(roots, {});
    expect(listed.files.some((f) => f.startsWith("escape"))).toBe(false);
    const found = await searchLead(roots, { pattern: "outside needle" });
    expect(found.matches).toEqual([]);
  });

  test("workerId reads the worker's copy", async () => {
    mkdirSync(join(base, "worker"));
    writeFileSync(join(base, "worker", "w.txt"), "from worker\n");
    const r = await readLeadFile(roots, { path: "w.txt", workerId: "w1" });
    expect(r.text).toBe("from worker");
    expect(await code(readLeadFile(roots, { path: "w.txt", workerId: "nope" }))).toBe("UNKNOWN_WORKER");
    expect(await code(readLeadFile(roots, { path: "w.txt" }))).toBe("PATH_NOT_FOUND");
  });
});

// The bridge bundles no ripgrep. A stand-in process drives the engine path
// deterministically; the real binary is exercised only where it exists.
describe("lead read tools: ripgrep engine", () => {
  function fakeRg(out: string): void {
    const script = join(base, "fake-rg.js");
    writeFileSync(
      script,
      'if (process.argv.includes("--version")) { console.log("ripgrep 14"); process.exit(0); }\n' +
        'process.stdout.write(require("fs").readFileSync(process.argv[2], "utf8"));\n',
    );
    writeFileSync(join(base, "rg-out.txt"), out);
    setLeadRgCommand([process.execPath, script, join(base, "rg-out.txt")]);
  }
  const hit = (path: string, line: number, text: string): string =>
    JSON.stringify({ type: "match", data: { path: { text: path }, line_number: line, lines: { text: `${text}\n` } } });

  test("search and listing exclude .git and include hidden files the same way", () => {
    const search = buildLeadSearchArgs("x", undefined);
    const list = buildFindRipgrepArgs(false, []);
    for (const args of [search, list]) {
      expect(args).toContain("--hidden");
      expect(args.join(" ")).toContain("--glob !/.git/**");
    }
  });

  test("rg search results are re-checked against the path rule and the match cap", async () => {
    const lines = [
      hit("./a.txt", 2, "needle two"),
      hit("./.git/config", 1, "needle secret"),
      hit("../outside/secret.txt", 1, "outside needle"),
      ...Array.from({ length: SEARCH_MAX_MATCHES + 10 }, (_, i) => hit("./a.txt", i + 3, "needle")),
    ];
    fakeRg(lines.join("\n") + "\n");
    const r = await searchLead(roots, { pattern: "needle" });
    expect(r.matches[0]).toEqual({ path: "a.txt", line: 2, text: "needle two" });
    expect(r.matches.some((m) => m.path.startsWith(".git") || m.path.includes("outside"))).toBe(false);
    expect(r.matches.length).toBe(SEARCH_MAX_MATCHES);
    expect(r.truncated).toBe(true);
  });

  test("rg listing is re-checked against the path rule and the list cap", async () => {
    for (let i = 0; i < LIST_FILES_MAX + 5; i++) writeFileSync(join(project, `g${i}.txt`), "");
    fakeRg(
      ["a.txt", ".git/config", "../outside/secret.txt", ...Array.from({ length: LIST_FILES_MAX + 5 }, (_, i) => `g${i}.txt`)].join("\n") +
        "\n",
    );
    const r = await listLeadFiles(roots, {});
    expect(r.files.includes(".git/config")).toBe(false);
    expect(r.files.some((f) => f.includes("outside"))).toBe(false);
    expect(r.files.length).toBe(LIST_FILES_MAX);
    expect(r.truncated).toBe(true);
    // Creating two thousand real files is slow on Windows under a loaded suite.
  }, 30_000);

  const realRg = Bun.which("rg") !== null;
  test.skipIf(!realRg)("real rg finds hidden files, never .git, and agrees with the fallbacks", async () => {
    writeFileSync(join(project, ".hidden.txt"), "needle hidden\n");
    writeFileSync(join(project, ".git", "needle.txt"), "needle\n");
    const found = await searchLead(roots, { pattern: "needle" });
    expect(found.matches.map((m) => m.path)).toEqual([".hidden.txt"]);
    const listed = await listLeadFiles(roots, {});
    expect(listed.files).toContain(".hidden.txt");
    expect(listed.files.some((f) => f.startsWith(".git/"))).toBe(false);
  });
});
