// Which files a task changed, from the commits each agent's copy made, one file per task beside the
// kept reports. Read from the copy's HEAD reflog and not from base...HEAD: agents merge branches shared
// with other tasks into their copies, which a comparison with the base counts as theirs. The reflog
// goes with the copy, so the result is saved while the copy exists.

import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { z } from "zod/v4";
import { atomicWriteFile } from "../discovery";
import { isCommitSha, parseNameStatusZ, parseNumstatZ } from "../git-log";
import { spawnGit } from "../git-spawn";
import type { LeadGit } from "./contracts";
import { leadStorePath } from "./store";

export const CHANGES_LIST_MAX = 500;
export const CHANGE_DIFF_MAX_BYTES = 256 * 1024;
/** A reflog this long may have been read in part, which would pass for the whole. */
const REFLOG_MAX = 5000;

const ShaSchema = z.string().refine(isCommitSha);

export const LeadChangedFileSchema = z.object({
  path: z.string(),
  oldPath: z.string().optional(),
  status: z.enum(["M", "A", "D", "R"]),
  additions: z.number().int().nonnegative(),
  deletions: z.number().int().nonnegative(),
  binary: z.literal(true).optional(),
});
export type LeadChangedFile = z.infer<typeof LeadChangedFileSchema>;

/** A run of neighbouring own commits; `from` is null for a root commit. */
export const LeadChangeRangeSchema = z.object({
  from: ShaSchema.nullable(),
  to: ShaSchema,
  files: z.array(LeadChangedFileSchema),
});
export type LeadChangeRange = z.infer<typeof LeadChangeRangeSchema>;

export const LeadCopyChangesSchema = z.object({
  ranges: z.array(LeadChangeRangeSchema),
  /** Some commits changed only files outside the project folder, so an empty list is not "no changes". */
  outside: z.literal(true).optional(),
  /** The copy's {@link reflogMark} just before it was read. */
  mark: z.string().optional(),
});
export type LeadCopyChanges = z.infer<typeof LeadCopyChangesSchema>;

/** Keyed by copy: a task can have several copies, and a replacement agent works in the same one. */
export const LeadChangesSchema = z.object({ copies: z.record(z.string(), LeadCopyChangesSchema) });
export type LeadChanges = z.infer<typeof LeadChangesSchema>;

export interface LeadChangeTotals {
  files: number;
  additions: number;
  deletions: number;
}

export interface LeadChangesView {
  files: (LeadChangedFile & { id: string })[];
  /** Counts every file, listed or not. */
  totals: LeadChangeTotals;
  notListed: number;
}

/** The actions git writes when a commit was made in this copy, as opposed to HEAD moving onto one. */
const MADE_HERE = /^(?:commit(?: \((?:initial|amend|cherry-pick)\))?|cherry-pick|revert|am)$/;
/** A rebase replays whatever is on the branch, other tasks' commits included. */
const REPLAYED = /^(?:rebase(?: -i)?|pull\b.*) \((?:pick|reword|edit|squash|fixup|continue)\)$/;

export interface OwnCommit {
  sha: string;
  parent: string | null;
}

/** False once git has expired old entries: the rest would pass for the whole. */
async function reflogIsWhole(git: LeadGit, copyDir: string): Promise<boolean> {
  const path = await git(copyDir, ["rev-parse", "--git-path", "logs/HEAD"]);
  if (path.exitCode !== 0) return false;
  try {
    return /^0+ /.test(readFileSync(resolve(copyDir, path.stdout.trim()), "utf8"));
  } catch {
    // The reftable format keeps its reflogs elsewhere, and `git log -g` has just read this one.
    return true;
  }
}

/**
 * Names the newest HEAD entry, so it differs after any git work in the copy. The tip does not: an agent
 * can commit on another branch and come back.
 */
export async function reflogMark(git: LeadGit, copyDir: string): Promise<string | undefined> {
  const newest = await git(copyDir, ["log", "-g", "-n1", "--no-show-signature", "--date=raw", "--format=%H %gd %gs", "HEAD", "--"]);
  return (newest.exitCode === 0 && newest.stdout.trim()) || undefined;
}

/** Oldest first. Undefined when the reflog cannot tell, which is not the same as no commits. */
export async function ownCommits(git: LeadGit, copyDir: string): Promise<OwnCommit[] | undefined> {
  const log = await git(copyDir, ["log", "-g", "--no-show-signature", `-n${REFLOG_MAX}`, "--format=%H%x09%P%x09%at %ae%x09%gs", "HEAD", "--"]);
  if (log.exitCode !== 0) return undefined;
  const rows = log.stdout.split("\n").filter((l) => l !== "");
  if (rows.length === 0 || rows.length >= REFLOG_MAX || !(await reflogIsWhole(git, copyDir))) return undefined;
  // Creation order, so a commit always comes after the parent it was made on.
  const made = new Map<string, OwnCommit & { change: string }>();
  // A replay keeps the author's date and address, which tells this copy's commits from the others.
  const authored = new Set<string>();
  for (const row of rows.reverse()) {
    const [sha = "", parents = "", author = "", ...rest] = row.split("\t");
    const entry = rest.join("\t");
    const colon = entry.indexOf(": ");
    const action = entry.slice(0, Math.max(colon, 0));
    if (!isCommitSha(sha) || parents.includes(" ") || made.has(sha) || entry === "cherry-pick: fast-forward") continue;
    if (MADE_HERE.test(action)) authored.add(author);
    else if (!REPLAYED.test(action) || !authored.has(author)) continue;
    made.set(sha, { sha, parent: parents || null, change: `${author}\t${entry.slice(colon)}` });
  }
  const all = [...made.values()];
  const offHead = await unreachable(git, copyDir, all, ["HEAD"]);
  // Any branch counts, since the agent may have moved on from the one it committed to.
  const gone = offHead?.size ? await unreachable(git, copyDir, all, ["HEAD", "--branches"]) : offHead;
  if (!offHead || !gone) return undefined;
  // Work that was squash-merged and its branch deleted looks the same as work that was undone.
  if (all.length > 0 && gone.size === all.length) return undefined;
  // A branch kept as a backup still has the commits a rebase replaced.
  const onHead = new Set(all.filter((c) => !offHead.has(c.sha)).map((c) => c.change));
  return all
    .filter((c) => !gone.has(c.sha) && !(offHead.has(c.sha) && onHead.has(c.change)))
    .map(({ sha, parent }) => ({ sha, parent }));
}

/** Which of these commits none of `tips` reaches. */
async function unreachable(git: LeadGit, copyDir: string, commits: OwnCommit[], tips: string[]): Promise<Set<string> | undefined> {
  const shas = commits.map((c) => c.sha);
  const out = new Set<string>();
  // In batches, for the length of a Windows command line.
  for (let i = 0; i < shas.length; i += 200) {
    const run = await git(copyDir, ["rev-list", ...shas.slice(i, i + 200), "--not", ...tips, "--"]);
    if (run.exitCode !== 0) return undefined;
    for (const sha of run.stdout.split("\n")) out.add(sha.trim());
  }
  return new Set(shas.filter((sha) => out.has(sha)));
}

function joinRanges(commits: OwnCommit[]): { from: string | null; to: string }[] {
  const ranges: { from: string | null; to: string }[] = [];
  const byTip = new Map<string, { from: string | null; to: string }>();
  for (const c of commits) {
    const before = c.parent === null ? undefined : byTip.get(c.parent);
    // A root commit is diffed by itself, so nothing joins onto it.
    if (before && before.from !== null) {
      byTip.delete(before.to);
      before.to = c.sha;
      byTip.set(c.sha, before);
    } else {
      const range = { from: c.parent, to: c.sha };
      ranges.push(range);
      byTip.set(c.sha, range);
    }
  }
  return ranges;
}

// `--relative` as the History tab does: the paths shown are the project folder's, also when that is
// below the repository root.
const DIFF_FLAGS = ["-r", "-M", "--relative", "--no-ext-diff", "--no-textconv"];

/**
 * diff-tree, so the settings for how a diff is shown (prefixes, colour, an external tool) do not reach
 * the output. A few basic ones still do: `diff.suppressBlankEmpty`, `core.abbrev` and diff attributes.
 */
function diffArgs(range: { from: string | null; to: string }, format: string[]): string[] {
  const ends = range.from === null ? ["--root", "--no-commit-id", range.to] : [range.from, range.to];
  return ["diff-tree", ...DIFF_FLAGS, ...format, ...ends];
}

/** numstat writes `-` for both counts of a binary file, with a rename's two paths in the next tokens. */
function binaryPaths(numstat: string): Set<string> {
  const tokens = numstat.split("\0").filter((t) => t !== "");
  return new Set(tokens.flatMap((t, i) => (t.startsWith("-\t-\t") ? [t.slice(4) || tokens[i + 2]!] : [])));
}

/** Undefined when the copy's commits cannot be told or git fails: unknown, never "no changes". */
export async function copyChanges(git: LeadGit, copyDir: string): Promise<LeadCopyChanges | undefined> {
  const commits = await ownCommits(git, copyDir);
  if (!commits) return undefined;
  const ranges: LeadChangeRange[] = [];
  let outside = false;
  for (const range of joinRanges(commits)) {
    const names = await git(copyDir, diffArgs(range, ["--name-status", "-z"]));
    const counts = await git(copyDir, diffArgs(range, ["--numstat", "-z"]));
    if (names.exitCode !== 0 || counts.exitCode !== 0) return undefined;
    const stats = parseNumstatZ(counts.stdout);
    const binary = binaryPaths(counts.stdout);
    const files = [...parseNameStatusZ(names.stdout)].map(([path, info]) => ({
      path,
      ...info,
      ...(stats.get(path) ?? { additions: 0, deletions: 0 }),
      ...(binary.has(path) ? { binary: true as const } : {}),
    }));
    ranges.push({ ...range, files });
    if (files.length === 0 && !outside) {
      const anywhere = await git(copyDir, diffArgs(range, ["--no-relative", "--name-only", "-z"]));
      if (anywhere.exitCode !== 0) return undefined;
      outside = anywhere.stdout !== "";
    }
  }
  return { ranges, ...(outside ? { outside: true as const } : {}) };
}

interface Touch {
  range: LeadChangeRange;
  path: string;
  oldPath?: string;
}

type Row = LeadChangedFile & { touches: Touch[] };

/** One file's earlier changes and a later one as a single row. Undefined when it was made and removed again. */
function joinRow(before: Row | undefined, next: Row): Row | undefined {
  if (!before) return next;
  const sum: Row = {
    path: next.path,
    status: next.status,
    additions: before.additions + next.additions,
    deletions: before.deletions + next.deletions,
    ...(before.binary || next.binary ? { binary: true as const } : {}),
    touches: [...before.touches, ...next.touches],
  };
  if (before.status === "A") return next.status === "D" ? undefined : { ...sum, status: "A" };
  if (next.status === "D") return { ...sum, path: before.oldPath ?? next.path };
  if (before.status === "D") return { ...sum, status: next.status === "A" ? "M" : next.status, oldPath: next.oldPath };
  const origin = before.oldPath ?? next.oldPath;
  return origin !== undefined && origin !== sum.path ? { ...sum, status: "R", oldPath: origin } : { ...sum, status: "M" };
}

/** Two rows that ended on one path: a removed file whose name another took, or files of two copies. */
function sharePath(a: Row, b: Row): Row {
  const has = (status: Row["status"]) => a.status === status || b.status === status;
  const status = a.status === b.status ? a.status : has("A") ? (has("D") ? "M" : "A") : has("R") ? "R" : "M";
  const oldPath = status === "R" ? (a.oldPath ?? b.oldPath) : undefined;
  return {
    path: a.path,
    status,
    ...(oldPath === undefined ? {} : { oldPath }),
    additions: a.additions + b.additions,
    deletions: a.deletions + b.deletions,
    ...(a.binary || b.binary ? { binary: true as const } : {}),
    touches: [...a.touches, ...b.touches],
  };
}

/** Of the path and not the place in the list, so it names the same file after more commits. */
const fileId = (path: string): string => createHash("sha1").update(path).digest("hex").slice(0, 16);

/** Every file of the task once, sorted by path. */
function mergedRows(saved: LeadChanges): Row[] {
  const rows = new Map<string, Row>();
  for (const range of Object.values(saved.copies).flatMap((c) => c.ranges)) {
    // Every earlier row is taken before any is put back, so renames within one range cannot take each other's.
    const taken = range.files.map((file) => {
      const key = file.oldPath ?? file.path;
      const before = rows.get(key);
      rows.delete(key);
      const touch = { range, path: file.path, ...(file.oldPath === undefined ? {} : { oldPath: file.oldPath }) };
      return { before, next: { ...file, touches: [touch] } };
    });
    for (const { before, next } of taken) {
      const row = joinRow(before, next);
      const there = row && rows.get(row.path);
      if (row) rows.set(row.path, there ? sharePath(there, row) : row);
    }
  }
  return [...rows.values()].sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
}

export function changesView(saved: LeadChanges): LeadChangesView {
  const rows = mergedRows(saved);
  const totals = { files: rows.length, additions: 0, deletions: 0 };
  for (const row of rows) {
    totals.additions += row.additions;
    totals.deletions += row.deletions;
  }
  return {
    files: rows.slice(0, CHANGES_LIST_MAX).map(({ touches: _, ...file }) => ({ id: fileId(file.path), ...file })),
    totals,
    notListed: Math.max(rows.length - CHANGES_LIST_MAX, 0),
  };
}

/** Undefined for an id the bridge never issues, so none can name a path. */
export function changesPath(abDir: string, projectId: string, taskId: string): string | undefined {
  if (!/^[A-Za-z0-9_-]+$/.test(taskId)) return undefined;
  return join(dirname(leadStorePath(abDir, projectId)), "lead-changes", `${taskId}.json`);
}

/** Undefined when nothing is kept; throws when the file is there and cannot be read. */
export function readChanges(abDir: string, projectId: string, taskId: string): LeadChanges | undefined {
  const path = changesPath(abDir, projectId, taskId);
  if (path === undefined) return undefined;
  let text: string;
  try {
    text = readFileSync(path, "utf8");
  } catch (err) {
    // With a file where the folder should be, Windows says ENOENT and POSIX says ENOTDIR.
    const code = (err as NodeJS.ErrnoException).code;
    if (code === "ENOENT" || code === "ENOTDIR") return undefined;
    throw err;
  }
  try {
    return LeadChangesSchema.safeParse(JSON.parse(text)).data;
  } catch {
    return undefined;
  }
}

/** Replaces what was kept for this copy, or forgets it, leaving the other copies. Throws when it could not be written. */
export function saveCopyChanges(
  abDir: string,
  projectId: string,
  taskId: string,
  copyKey: string,
  changes: LeadCopyChanges | undefined,
): void {
  const path = changesPath(abDir, projectId, taskId);
  if (path === undefined) return;
  // An undefined value is not written.
  const copies = { ...readChanges(abDir, projectId, taskId)?.copies, [copyKey]: changes };
  atomicWriteFile(path, JSON.stringify({ copies }), { fileMode: 0o600 });
}

/** A git read that stops at `maxBytes`, so a huge diff is never held whole. */
export type LeadPatch = (cwd: string, args: string[], maxBytes: number) => Promise<{ exitCode: number; stdout: Uint8Array; truncated: boolean }>;

export const defaultLeadPatch: LeadPatch = async (cwd, args, maxBytes) => {
  const proc = spawnGit(cwd, args);
  const stderr = new Response(proc.stderr).arrayBuffer();
  const reader = proc.stdout.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  while (size <= maxBytes) {
    const { done, value } = await reader.read();
    if (done) break;
    chunks.push(value);
    size += value.byteLength;
  }
  const truncated = size > maxBytes;
  if (truncated) {
    proc.kill();
    await reader.cancel();
  }
  const [exitCode] = await Promise.all([proc.exited, stderr]);
  return { exitCode: truncated ? 0 : exitCode, stdout: Buffer.concat(chunks).subarray(0, maxBytes), truncated };
};

export type LeadChangeDiff =
  | { kind: "ok"; path: string; oldPath?: string; diff: string; truncated: boolean }
  /** Git no longer has a commit the change was made in. */
  | { kind: "gone" }
  | { kind: "failed" };

/**
 * The patches of every range that touched one file of [changesView], run in `projectDir` because the
 * copy may be gone. Undefined for an id the list does not hold.
 */
export async function fileDiff(
  git: LeadGit,
  projectDir: string,
  saved: LeadChanges,
  id: string,
  patch: LeadPatch = defaultLeadPatch,
): Promise<LeadChangeDiff | undefined> {
  const row = mergedRows(saved).slice(0, CHANGES_LIST_MAX).find((r) => fileId(r.path) === id);
  if (!row) return undefined;
  for (const sha of new Set(row.touches.flatMap(({ range }) => (range.from === null ? [range.to] : [range.from, range.to])))) {
    const { exitCode } = await git(projectDir, ["cat-file", "-e", sha]);
    if (exitCode !== 0) return { kind: exitCode === 1 ? "gone" : "failed" };
  }
  const parts: Uint8Array[] = [];
  let room = CHANGE_DIFF_MAX_BYTES;
  let truncated = false;
  for (const touch of row.touches) {
    const paths = [touch.path, ...(touch.oldPath === undefined ? [] : [touch.oldPath])];
    const holds = (p: string) => touch.range.files.some((f) => f.path.startsWith(`${p}/`) || f.oldPath?.startsWith(`${p}/`));
    const args = [
      ...diffArgs(touch.range, ["-p", "--no-color", "--src-prefix=a/", "--dst-prefix=b/"]),
      "--",
      ...paths.map((p) => `:(literal)${p}`),
      // A path also matches what is below it, when a folder took the file's name or gave it up. Only
      // then, as the exclusion matches a submodule itself.
      ...paths.filter((p) => holds(p) && !paths.some((q) => q.startsWith(`${p}/`))).map((p) => `:(exclude,literal)${p}/`),
    ];
    const run = await patch(projectDir, args, room);
    if (run.exitCode !== 0) return { kind: "failed" };
    parts.push(run.stdout);
    room -= run.stdout.byteLength;
    truncated = run.truncated;
    if (truncated) break;
  }
  let bytes = Buffer.concat(parts);
  // A newline byte is never inside a UTF-8 character, so a cut after one splits none.
  if (truncated) bytes = bytes.subarray(0, bytes.lastIndexOf(10) + 1);
  return {
    kind: "ok",
    path: row.path,
    ...(row.oldPath === undefined ? {} : { oldPath: row.oldPath }),
    diff: bytes.toString("utf8"),
    truncated,
  };
}
