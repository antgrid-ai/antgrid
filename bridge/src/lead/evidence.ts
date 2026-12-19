// Evidence files: a file a worker's report names, copied into the task's own
// storage when the Lead marks a goal done on it, and served back only by the
// id the bridge issued. The copy is what makes the proof outlive the worker's
// folder; the checks are what keep "a path in a report" from becoming a way
// to read anything the worker can reach.

import { randomBytes } from "node:crypto";
import { constants as fsConstants, type Stats } from "node:fs";
import { chmod, lstat, mkdir, open, readdir, realpath, rename, rm, stat } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { resolveAbDir } from "../antgrid-dir";
import { isRefusedPathShape } from "../terminal-links/grammar";
import { pathBelow } from "../worktrees/path-guard";
import {
  EVIDENCE_CHUNK_BYTES,
  EVIDENCE_EXTENSIONS,
  EVIDENCE_FILE_MAX_BYTES,
  EVIDENCE_TASK_MAX_BYTES,
  LeadRefusal,
  type LeadEvidence,
} from "./contracts";

const safe = (s: string): string => s.replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 80);

/** A folder outside every repo, so a worker can save evidence without leaving
 *  an untracked file in its copy (which would make the copy look unfinished). */
export function evidenceInboxDir(projectId: string, taskId: string): string {
  return join(tmpdir(), "antgrid-evidence", `${safe(projectId)}-${safe(taskId)}`);
}

/** A real directory of this user's, not a link. The inbox path is predictable and
 *  sits in the temp folder, which on POSIX is shared: a folder another account made
 *  first could read what workers save there, and a link in its place would make
 *  whatever it points at a place a report may name files from. */
async function ownRealDir(path: string): Promise<boolean> {
  const info = await lstat(path).catch(() => undefined);
  if (!info || info.isSymbolicLink() || !info.isDirectory()) return false;
  const uid = process.getuid?.();
  return uid === undefined || info.uid === uid;
}

async function makeOwnDir(path: string): Promise<void> {
  await mkdir(path, { mode: 0o700 }).catch((err: NodeJS.ErrnoException) => {
    if (err.code !== "EEXIST") throw err;
  });
  if (!(await ownRealDir(path))) throw new Error(`The evidence folder ${path} is not a folder of this user's own.`);
  // An existing folder keeps the mode it was made with.
  if (process.platform !== "win32") await chmod(path, 0o700);
}

export async function ensureEvidenceInbox(projectId: string, taskId: string): Promise<string> {
  const dir = evidenceInboxDir(projectId, taskId);
  await makeOwnDir(dirname(dir));
  await makeOwnDir(dir);
  return dir;
}

/** The task's inbox when it is safe to read from, else undefined: an inbox that is
 *  not the user's own real folder is never a root a report's paths resolve in. */
export async function evidenceInboxRoot(projectId: string, taskId: string): Promise<string | undefined> {
  const dir = evidenceInboxDir(projectId, taskId);
  return (await ownRealDir(dirname(dir))) && (await ownRealDir(dir)) ? dir : undefined;
}

export async function removeEvidenceInbox(projectId: string, taskId: string): Promise<void> {
  await rm(evidenceInboxDir(projectId, taskId), { recursive: true, force: true }).catch(() => undefined);
}

export function evidenceStoreDir(abDir: string, projectId: string, taskId: string): string {
  return join(abDir, "agents", projectId, "lead-evidence", encodeURIComponent(taskId));
}

const MEDIA_TYPES: Record<string, string> = {
  ".txt": "text/plain",
  ".log": "text/plain",
  ".out": "text/plain",
  ".md": "text/markdown",
  ".json": "application/json",
  ".xml": "application/xml",
  ".html": "text/html",
  ".htm": "text/html",
  ".csv": "text/csv",
  ".tsv": "text/tab-separated-values",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".bmp": "image/bmp",
  ".svg": "image/svg+xml",
  ".pdf": "application/pdf",
};

/** Names that usually hold credentials; a worker's report naming one is refused, not judged. */
const DENIED_NAME_PARTS = ["secret", "credential", "token", "password", "id_rsa", "id_ed25519"];

const caseKey = (p: string): string => (process.platform === "win32" ? p.toLowerCase() : p);

function under(base: string, target: string): boolean {
  const b = caseKey(base);
  const t = caseKey(target);
  return t === b || t.startsWith(b.endsWith(sep) ? b : b + sep);
}

/** `~/.antgrid*` literally as well as the configured Antgrid directory: the
 *  environment override moves the one, a project's own symlinks reach the other. */
function isAntgridPath(real: string): boolean {
  const home = homedir();
  if (under(home, real)) {
    const first = relative(home, real).split(sep)[0] ?? "";
    if (caseKey(first).startsWith(".antgrid")) return true;
  }
  return [resolveAbDir(), join(home, ".antgrid")].some((d) => under(d, real));
}

const hasGitSegment = (rel: string): boolean => rel.split(/[\\/]/).some((s) => s === ".git");

const notAllowed = (why: string) => new LeadRefusal("EVIDENCE_NOT_ALLOWED", `That file cannot be kept as evidence: ${why}.`);
const notFound = () => new LeadRefusal("EVIDENCE_NOT_FOUND", "No such file. Name the full path exactly as the agent's report wrote it.");
const tooLarge = (what: string) => new LeadRefusal("EVIDENCE_TOO_LARGE", `${what} Ask the agent for a smaller file.`);

interface Resolved {
  real: string;
  rel: string;
  /** The cited path's own entry, read before anything resolved it: the file that
   *  is opened later has to be this one. */
  entry: Stats;
}

/** The first root the cited path resolves inside, or a refusal that tells the
 *  Lead which of "missing" and "not allowed" it was. */
async function resolveCited(cited: string, roots: readonly string[]): Promise<Resolved> {
  if (cited.length === 0 || cited.includes("\0") || isRefusedPathShape(cited)) throw notAllowed("the path is not a plain file path");
  const absolute = isAbsolute(cited);
  let sawInside = false;
  for (const root of roots) {
    let realRoot: string;
    try {
      realRoot = await realpath(root);
    } catch {
      continue; // a copy that is gone
    }
    const abs = absolute ? resolve(cited) : resolve(realRoot, cited);
    // Lexical first so a path elsewhere answers the same whether or not it exists.
    const lexical = relative(realRoot, abs);
    const rawLexical = relative(resolve(root), abs);
    if (!pathBelow(realRoot, abs) && !pathBelow(resolve(root), abs)) continue;
    sawInside = true;
    if (hasGitSegment(lexical) || hasGitSegment(rawLexical)) throw notAllowed("it is inside a .git folder");
    let entry: Stats;
    try {
      entry = await lstat(abs);
    } catch {
      continue;
    }
    if (entry.isSymbolicLink()) throw notAllowed("it is a link");
    // A hard link inside the folder can be another name for any file on the volume.
    if (entry.isFile() && entry.nlink > 1) throw notAllowed("it is a link to a file elsewhere");
    let real: string;
    try {
      real = await realpath(abs);
    } catch {
      continue;
    }
    if (!pathBelow(realRoot, real)) throw notAllowed("it leaves the agent's folder");
    const rel = relative(realRoot, real);
    if (hasGitSegment(rel)) throw notAllowed("it is inside a .git folder");
    if (isAntgridPath(real) && !isAntgridPath(realRoot)) throw notAllowed("it is inside Antgrid's own folder");
    return { real, rel, entry };
  }
  if (!sawInside && (absolute || cited.split(/[\\/]/).includes(".."))) throw notAllowed("it is outside the agent's folders");
  throw notFound();
}

function checkName(name: string): string {
  const ext = extname(name).toLowerCase();
  if (!(EVIDENCE_EXTENSIONS as readonly string[]).includes(ext)) throw notAllowed(`${ext || "a file with no extension"} is not a kind of file kept as evidence`);
  const lower = name.toLowerCase();
  if (lower.startsWith(".env") || DENIED_NAME_PARTS.some((p) => lower.includes(p))) {
    throw notAllowed("its name looks like a credentials file");
  }
  return ext;
}

/** Copies one cited file into `storeDir` and returns its record. Every check
 *  runs before a byte is read, and the size is checked again on the open
 *  descriptor so a file swapped in between cannot slip past the cap. */
export async function copyCitedEvidence(args: {
  cited: string;
  roots: string[];
  storeDir: string;
  taskBytesSoFar: number;
  at: number;
}): Promise<LeadEvidence> {
  const { cited, roots, storeDir, taskBytesSoFar, at } = args;
  const { real, entry: linkInfo } = await resolveCited(cited, roots);
  const name = basename(real);
  const ext = checkName(name);

  if (!linkInfo.isFile()) throw notAllowed("it is not a file");
  if (linkInfo.size > EVIDENCE_FILE_MAX_BYTES) throw tooLarge("That file is over the size a task keeps as evidence.");
  if (taskBytesSoFar + linkInfo.size > EVIDENCE_TASK_MAX_BYTES) throw tooLarge("This task already keeps as much evidence as it can.");

  const id = randomBytes(8).toString("hex");
  await mkdir(storeDir, { recursive: true });
  const finalPath = join(storeDir, `${id}${ext}`);
  const tmpPath = `${finalPath}.tmp`;
  // O_NOFOLLOW is absent on Windows; the identity check below is the check there.
  const handle = await open(real, fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0)).catch(() => {
    throw notAllowed("it could not be opened");
  });
  let bytes = 0;
  try {
    const info = await handle.stat();
    if (!info.isFile() || info.nlink > 1) throw notAllowed("it is not a plain file");
    // A folder on the way swapped for a link after the checks would open some other file.
    const differs = (a: number, b: number): boolean => a !== 0 && b !== 0 && a !== b;
    if (differs(info.ino, linkInfo.ino) || differs(info.dev, linkInfo.dev)) throw notAllowed("it changed while it was read");
    if (info.size > EVIDENCE_FILE_MAX_BYTES) throw tooLarge("That file is over the size a task keeps as evidence.");
    if (taskBytesSoFar + info.size > EVIDENCE_TASK_MAX_BYTES) throw tooLarge("This task already keeps as much evidence as it can.");
    const out = await open(tmpPath, "wx", 0o600);
    try {
      const buf = Buffer.allocUnsafe(64 * 1024);
      for (;;) {
        const { bytesRead } = await handle.read(buf, 0, buf.length, null);
        if (bytesRead === 0) break;
        bytes += bytesRead;
        // A file still growing is held to the same cap as one that was big at the start.
        if (bytes > EVIDENCE_FILE_MAX_BYTES || taskBytesSoFar + bytes > EVIDENCE_TASK_MAX_BYTES) {
          throw tooLarge("That file grew past the size a task keeps as evidence.");
        }
        await out.write(buf, 0, bytesRead);
      }
    } finally {
      await out.close();
    }
    await rename(tmpPath, finalPath);
  } catch (err) {
    await rm(tmpPath, { force: true }).catch(() => undefined);
    throw err;
  } finally {
    await handle.close();
  }

  // The stored copy is found again by the record's extension, so a long name keeps it.
  const nameExt = extname(name);
  return {
    id,
    name: name.length <= 200 ? name : `${name.slice(0, 200 - nameExt.length)}${nameExt}`,
    cited: cited.slice(0, 1000),
    bytes,
    mediaType: MEDIA_TYPES[ext] ?? "application/octet-stream",
    at,
  };
}

function storedPath(storeDir: string, ev: Pick<LeadEvidence, "id" | "name">): string {
  if (!/^[A-Za-z0-9_-]+$/.test(ev.id)) throw notFound();
  return join(storeDir, `${ev.id}${extname(ev.name).toLowerCase()}`);
}

/** At most EVIDENCE_CHUNK_BYTES of the stored copy, base64, from `offset`. */
export async function readEvidenceChunk(
  storeDir: string,
  ev: LeadEvidence,
  offset: number,
): Promise<{ data: string; eof: boolean; size: number }> {
  const path = storedPath(storeDir, ev);
  let handle;
  try {
    handle = await open(path, "r");
  } catch {
    throw new LeadRefusal("EVIDENCE_NOT_FOUND", "That evidence file is no longer kept.");
  }
  try {
    const { size } = await handle.stat();
    const start = Math.min(Math.max(0, offset), size);
    const want = Math.min(EVIDENCE_CHUNK_BYTES, size - start);
    const buf = Buffer.alloc(want);
    let read = 0;
    while (read < want) {
      const { bytesRead } = await handle.read(buf, read, want - read, start + read);
      if (bytesRead === 0) break;
      read += bytesRead;
    }
    return { data: buf.subarray(0, read).toString("base64"), eof: start + read >= size, size };
  } finally {
    await handle.close();
  }
}

/** Deletes the stored copies of records that are no longer referenced. */
export async function removeEvidenceFiles(storeDir: string, evidence: readonly LeadEvidence[]): Promise<void> {
  for (const ev of evidence) {
    try {
      await rm(storedPath(storeDir, ev), { force: true });
    } catch {
      // nothing to remove
    }
  }
}

/** Evidence ids each task's goals still reference. */
export function liveEvidenceIds(tasks: readonly { id: string; goals: readonly { evidence?: readonly { id: string }[] }[] }[]): Map<string, Set<string>> {
  const live = new Map<string, Set<string>>();
  for (const t of tasks) {
    const ids = new Set<string>();
    for (const g of t.goals) for (const e of g.evidence ?? []) ids.add(e.id);
    live.set(t.id, ids);
  }
  return live;
}

/** A copy lands on disk before the commit that records it, so a file this
 *  young may belong to a call still in flight. */
const SWEEP_GRACE_MS = 5 * 60_000;

/** Deletes task folders no task owns and files no goal references. Never
 *  throws: a leftover costs disk, not correctness. */
export async function sweepEvidence(
  abDir: string,
  projectId: string,
  liveIds: Map<string, Set<string>>,
  graceMs = SWEEP_GRACE_MS,
): Promise<void> {
  const base = join(abDir, "agents", projectId, "lead-evidence");
  let dirs: string[];
  try {
    dirs = await readdir(base);
  } catch {
    return;
  }
  const cutoff = Date.now() - graceMs;
  // With no grace nothing is young: a file's mtime can sit a fraction of a millisecond past Date.now().
  const old = (mtimeMs: number): boolean => graceMs <= 0 || mtimeMs < cutoff;
  for (const dirName of dirs) {
    const dir = join(base, dirName);
    try {
      if (!(await stat(dir)).isDirectory()) continue;
      let taskId: string;
      try {
        taskId = decodeURIComponent(dirName);
      } catch {
        taskId = dirName;
      }
      const keep = liveIds.get(taskId);
      if (keep === undefined) {
        if (old(await newestMtime(dir))) await rm(dir, { recursive: true, force: true });
        continue;
      }
      for (const file of await readdir(dir)) {
        const id = file.split(".")[0] ?? "";
        if (!file.endsWith(".tmp") && keep.has(id)) continue;
        const path = join(dir, file);
        const info = await stat(path).catch(() => undefined);
        if (info && old(info.mtimeMs)) await rm(path, { force: true });
      }
    } catch {
      // keep going: one unreadable folder must not stop the rest
    }
  }
}

async function newestMtime(dir: string): Promise<number> {
  let newest = (await stat(dir)).mtimeMs;
  for (const f of await readdir(dir).catch(() => [])) {
    const info = await stat(join(dir, f)).catch(() => undefined);
    if (info) newest = Math.max(newest, info.mtimeMs);
  }
  return newest;
}
