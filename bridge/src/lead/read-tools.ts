import { open, readdir, realpath, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { isAbsolute, join, relative, resolve, sep } from "node:path";
import { resolveAbDir } from "../antgrid-dir";
import { buildFindRipgrepArgs } from "../file-find";
import { pathBelow } from "../worktrees/path-guard";
import {
  LIST_FILES_MAX,
  LeadRefusal,
  READ_FILE_MAX_BYTES,
  READ_FILE_MAX_LINES,
  SEARCH_MAX_MATCHES,
} from "./contracts";

export interface LeadReadRoots {
  projectPath: string;
  workerPath(workerId: string): string | undefined;
}

const BINARY_PROBE_BYTES = 8 * 1024;
/** A file past this is not something a lead reads whole; refusing beats
 *  allocating it just to cut it down to the byte cap. */
const READ_FILE_CEILING_BYTES = 32 * 1024 * 1024;
const SEARCH_FILE_MAX_BYTES = 1024 * 1024;
const MATCH_TEXT_MAX = 500;

const caseKey = (p: string): string => (process.platform === "win32" ? p.toLowerCase() : p);

function under(base: string, target: string): boolean {
  const b = caseKey(base);
  const t = caseKey(target);
  return t === b || t.startsWith(b.endsWith(sep) ? b : b + sep);
}

/** `~/.antgrid*` literally as well as the configured Antgrid directory: the
 *  environment override moves the one, a project's own symlinks reach the other. */
function antgridDirs(): string[] {
  return [resolveAbDir(), join(homedir(), ".antgrid")];
}

function hasGitSegment(rel: string): boolean {
  return rel.split(/[\\/]/).some((s) => s === ".git");
}

function isAntgridPath(real: string): boolean {
  const home = homedir();
  if (under(home, real)) {
    const first = relative(home, real).split(sep)[0] ?? "";
    if (caseKey(first).startsWith(".antgrid")) return true;
  }
  return antgridDirs().some((d) => under(d, real));
}

const notAllowed = (what = "That path is not available to the orchestrator.") => new LeadRefusal("PATH_NOT_ALLOWED", what);

export interface LeadRoot {
  real: string;
  /** A root the bridge itself placed inside the Antgrid directory (a worker's
   *  managed copy) must stay readable; the Antgrid-directory refusal protects
   *  the state around it. */
  insideAntgrid: boolean;
}

export async function resolveLeadRoot(roots: LeadReadRoots, workerId: string | undefined): Promise<LeadRoot> {
  let path = roots.projectPath;
  if (workerId !== undefined) {
    const w = roots.workerPath(workerId);
    if (w === undefined) throw new LeadRefusal("UNKNOWN_WORKER", `No worker ${workerId} on this project.`);
    path = w;
  }
  let real: string;
  try {
    real = await realpath(path);
  } catch {
    throw new LeadRefusal("PATH_NOT_FOUND", "That copy is not on disk.");
  }
  return { real, insideAntgrid: isAntgridPath(real) };
}

/** Lexical check first so an absolute path elsewhere answers the same way
 *  whether or not it exists, then realpath so a symlink cannot walk out. */
async function resolveInside(root: LeadRoot, input: string, allowRoot: boolean): Promise<{ real: string; rel: string }> {
  if (input.includes("\0")) throw notAllowed();
  const abs = isAbsolute(input) ? resolve(input) : resolve(root.real, input);
  const lexicalRel = relative(root.real, abs);
  if (!(allowRoot && lexicalRel === "") && !pathBelow(root.real, abs)) throw notAllowed();
  if (hasGitSegment(lexicalRel)) throw notAllowed();
  let real: string;
  try {
    real = await realpath(abs);
  } catch {
    throw new LeadRefusal("PATH_NOT_FOUND", "No such file or folder.");
  }
  return { real, rel: checkReal(root, real, allowRoot) };
}

function checkReal(root: LeadRoot, real: string, allowRoot: boolean): string {
  const rel = relative(root.real, real);
  if (!(allowRoot && rel === "") && !pathBelow(root.real, real)) throw notAllowed();
  if (hasGitSegment(rel)) throw notAllowed();
  if (!root.insideAntgrid && isAntgridPath(real)) throw notAllowed();
  return rel.split(sep).join("/");
}

/** Used on engine output: a symlink the engine followed or listed is dropped
 *  rather than failing the whole call. */
async function safeRel(root: LeadRoot, relPath: string): Promise<string | undefined> {
  try {
    const real = await realpath(resolve(root.real, relPath));
    return checkReal(root, real, false);
  } catch {
    return undefined;
  }
}

export async function readLeadFile(
  roots: LeadReadRoots,
  a: { path: string; offset?: number; limit?: number; workerId?: string },
): Promise<{ path: string; text: string; lines: number; truncated: boolean }> {
  const root = await resolveLeadRoot(roots, a.workerId);
  const { real, rel } = await resolveInside(root, a.path, false);
  const st = await stat(real);
  if (!st.isFile()) throw notAllowed("Not a file.");
  if (st.size > READ_FILE_CEILING_BYTES) throw notAllowed("File is too large to read.");

  const fh = await open(real, "r");
  let buf: Buffer;
  try {
    buf = Buffer.alloc(st.size);
    let got = 0;
    while (got < st.size) {
      const { bytesRead } = await fh.read(buf, got, st.size - got, got);
      if (bytesRead === 0) break;
      got += bytesRead;
    }
    buf = buf.subarray(0, got);
  } finally {
    await fh.close();
  }
  if (buf.subarray(0, BINARY_PROBE_BYTES).includes(0)) throw notAllowed("Binary file.");

  const all = buf.toString("utf8").split(/\r?\n/);
  if (all.length > 1 && all[all.length - 1] === "") all.pop();
  const offset = a.offset ?? 0;
  const limit = Math.min(a.limit ?? READ_FILE_MAX_LINES, READ_FILE_MAX_LINES);
  const slice = all.slice(offset, offset + limit);
  const out: string[] = [];
  let bytes = 0;
  let cut = offset + slice.length < all.length;
  for (const line of slice) {
    const n = Buffer.byteLength(line) + 1;
    if (bytes + n > READ_FILE_MAX_BYTES) {
      cut = true;
      break;
    }
    bytes += n;
    out.push(line);
  }
  return { path: rel, text: out.join("\n"), lines: out.length, truncated: cut };
}

// ---------------------------------------------------------------------------
// Listing and search engines. Argv only, never a shell.
// ---------------------------------------------------------------------------

type Engine = "rg" | "git" | "walk";
let cachedRg: boolean | undefined;
let rgCommand: readonly string[] = ["rg"];

/** The bridge bundles no ripgrep, so the engine is whatever `rg` is on PATH.
 *  Swapping the command prefix lets a test drive the engine path with a stand-in
 *  without depending on the machine having ripgrep. */
export function setLeadRgCommand(command: readonly string[] | undefined): void {
  rgCommand = command ?? ["rg"];
  cachedRg = undefined;
}

const withRgCommand = (args: string[]): string[] => [...rgCommand, ...args.slice(1)];

/** Same `--hidden` plus `.git` floor the listing engine uses, so a search
 *  sees exactly the files the fallbacks do. */
export function buildLeadSearchArgs(pattern: string, glob: string | undefined): string[] {
  const args = ["rg", "--json", "-n", "--hidden", "--glob", "!/.git/**"];
  if (glob) args.push("--glob", glob);
  args.push("-e", pattern, "--", ".");
  return args;
}

async function hasRg(): Promise<boolean> {
  if (cachedRg !== undefined) return cachedRg;
  try {
    const p = Bun.spawn([...rgCommand, "--version"], { stdout: "pipe", stderr: "pipe" });
    await p.exited;
    cachedRg = p.exitCode === 0;
  } catch {
    cachedRg = false;
  }
  return cachedRg;
}

/** Reads a child's stdout line by line, stopping (and killing it) when `onLine`
 *  returns false. */
async function streamLines(
  argv: string[],
  cwd: string,
  delim: "\n" | "\0",
  onLine: (line: string) => Promise<boolean> | boolean,
): Promise<{ exitCode: number | null; started: boolean }> {
  let proc: ReturnType<typeof Bun.spawn>;
  try {
    proc = Bun.spawn(argv, { cwd, stdout: "pipe", stderr: "ignore" });
  } catch {
    return { exitCode: null, started: false };
  }
  const reader = (proc.stdout as ReadableStream<Uint8Array>).getReader();
  const dec = new TextDecoder();
  let pending = "";
  let stopped = false;
  try {
    while (!stopped) {
      const { done, value } = await reader.read();
      if (done) break;
      pending += dec.decode(value, { stream: true });
      let i: number;
      while (!stopped && (i = pending.indexOf(delim)) >= 0) {
        const line = pending.slice(0, i);
        pending = pending.slice(i + 1);
        if (line && !(await onLine(line))) stopped = true;
      }
    }
    if (!stopped && pending) await onLine(pending);
  } finally {
    if (stopped) proc.kill();
    reader.releaseLock();
  }
  await proc.exited;
  return { exitCode: stopped ? 0 : proc.exitCode, started: true };
}

function globMatches(glob: string | undefined): (rel: string) => boolean {
  if (!glob) return () => true;
  const g = new Bun.Glob(glob);
  const base = !glob.includes("/") ? new Bun.Glob(glob) : undefined;
  return (rel) => g.match(rel) || (base !== undefined && base.match(rel.split("/").pop() ?? rel));
}

async function walkList(dir: string, accept: (rel: string) => boolean, add: (rel: string) => Promise<boolean>): Promise<void> {
  const visit = async (abs: string, rel: string): Promise<boolean> => {
    let entries;
    try {
      entries = await readdir(abs, { withFileTypes: true });
    } catch {
      return true;
    }
    entries.sort((x, y) => (x.name < y.name ? -1 : x.name > y.name ? 1 : 0));
    for (const e of entries) {
      if (e.name === ".git" || e.isSymbolicLink()) continue;
      const r = rel === "" ? e.name : `${rel}/${e.name}`;
      if (e.isDirectory()) {
        if (!(await visit(join(abs, e.name), r))) return false;
      } else if (e.isFile() && accept(r)) {
        if (!(await add(r))) return false;
      }
    }
    return true;
  };
  await visit(dir, "");
}

/** LeadRoot-relative files under `dir`, each re-checked against the path rule. */
async function listUnder(
  root: LeadRoot,
  dir: string,
  glob: string | undefined,
  cap: number,
): Promise<{ files: string[]; truncated: boolean }> {
  const dirRel = relative(root.real, dir).split(sep).join("/");
  const files: string[] = [];
  let truncated = false;
  const matches = globMatches(glob);
  const add = async (relToDir: string): Promise<boolean> => {
    const norm = relToDir.replace(/^\.\//, "").split(sep).join("/");
    const full = dirRel === "" ? norm : `${dirRel}/${norm}`;
    const ok = await safeRel(root, full);
    if (ok === undefined) return true;
    if (files.length >= cap) {
      truncated = true;
      return false;
    }
    files.push(ok);
    return true;
  };

  const engines: Engine[] = (await hasRg()) ? ["rg", "git", "walk"] : ["git", "walk"];
  for (const engine of engines) {
    files.length = 0;
    truncated = false;
    if (engine === "rg") {
      const args = withRgCommand(buildFindRipgrepArgs(false, []));
      if (glob) args.push("--glob", glob);
      const r = await streamLines(args, dir, "\n", (l) => add(l));
      if (r.started && (r.exitCode === 0 || r.exitCode === 1)) break;
    } else if (engine === "git") {
      const r = await streamLines(["git", "ls-files", "-z", "-c", "-o", "--exclude-standard"], dir, "\0", (l) =>
        matches(l) && !hasGitSegment(l) ? add(l) : true,
      );
      if (r.started && r.exitCode === 0) break;
    } else {
      await walkList(dir, matches, add);
    }
  }
  files.sort();
  return { files, truncated };
}

export async function listLeadFiles(
  roots: LeadReadRoots,
  a: { glob?: string; under?: string; workerId?: string },
): Promise<{ files: string[]; truncated: boolean }> {
  const root = await resolveLeadRoot(roots, a.workerId);
  const dir = a.under === undefined ? root.real : (await resolveInside(root, a.under, true)).real;
  return listUnder(root, dir, a.glob, LIST_FILES_MAX);
}

const BAD_PATTERN = "The pattern is not a valid regular expression. Inline flags such as (?i) are not supported; write [Ll]ogin to match either case.";

export async function searchLead(
  roots: LeadReadRoots,
  a: { pattern: string; glob?: string; under?: string; workerId?: string },
): Promise<{ matches: { path: string; line: number; text: string }[]; truncated: boolean }> {
  let re: RegExp;
  try {
    re = new RegExp(a.pattern);
  } catch {
    throw new LeadRefusal("INVALID_ARGUMENT", BAD_PATTERN);
  }
  const root = await resolveLeadRoot(roots, a.workerId);
  const dir = a.under === undefined ? root.real : (await resolveInside(root, a.under, true)).real;
  const dirRel = relative(root.real, dir).split(sep).join("/");
  const matches: { path: string; line: number; text: string }[] = [];
  let truncated = false;
  const verdict = new Map<string, boolean>();
  const allowed = async (relPath: string): Promise<boolean> => {
    let v = verdict.get(relPath);
    if (v === undefined) {
      v = (await safeRel(root, relPath)) !== undefined;
      verdict.set(relPath, v);
    }
    return v;
  };
  const push = (path: string, line: number, text: string): boolean => {
    if (matches.length >= SEARCH_MAX_MATCHES) {
      truncated = true;
      return false;
    }
    matches.push({ path, line, text: text.slice(0, MATCH_TEXT_MAX) });
    return true;
  };

  if (await hasRg()) {
    const args = withRgCommand(buildLeadSearchArgs(a.pattern, a.glob));
    const r = await streamLines(args, dir, "\n", async (line) => {
      let ev: any;
      try {
        ev = JSON.parse(line);
      } catch {
        return true;
      }
      if (ev?.type !== "match") return true;
      const p = String(ev.data?.path?.text ?? "").replace(/^\.[\\/]/, "").split(sep).join("/");
      const full = dirRel === "" ? p : `${dirRel}/${p}`;
      if (!(await allowed(full))) return true;
      return push(full, Number(ev.data?.line_number ?? 0), String(ev.data?.lines?.text ?? "").replace(/\r?\n$/, ""));
    });
    if (r.started && (r.exitCode === 0 || r.exitCode === 1)) return { matches, truncated };
    if (r.started && r.exitCode === 2 && matches.length === 0) {
      throw new LeadRefusal("INVALID_ARGUMENT", BAD_PATTERN);
    }
    matches.length = 0;
    truncated = false;
  }

  const listed = await listUnder(root, dir, a.glob, LIST_FILES_MAX);
  truncated = listed.truncated;
  for (const full of listed.files) {
    let buf: Buffer;
    try {
      const real = resolve(root.real, full);
      if ((await stat(real)).size > SEARCH_FILE_MAX_BYTES) continue;
      const fh = await open(real, "r");
      try {
        buf = await fh.readFile();
      } finally {
        await fh.close();
      }
    } catch {
      continue;
    }
    if (buf.subarray(0, BINARY_PROBE_BYTES).includes(0)) continue;
    const lines = buf.toString("utf8").split(/\r?\n/);
    for (let i = 0; i < lines.length; i++) {
      if (re.test(lines[i]!) && !push(full, i + 1, lines[i]!)) return { matches, truncated };
    }
  }
  return { matches, truncated };
}
