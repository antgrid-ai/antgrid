import { existsSync } from "node:fs";
import { readdir, rm, unlink, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { logger } from "../logger";
import type { SnapshotNamespace } from "../safety/snapshot";
import type { LeadGit } from "./contracts";

const log = logger.child({ component: "lead" });

// What the retired Handler wrote. Private: nothing else may name these paths again.
const HANDLER_SNAPSHOT_NAMESPACE: SnapshotNamespace = {
  refPrefix: "refs/antgrid/handler-snapshot",
  trashDirName: "handler-trash",
  storeFileName: "handler-snapshots.json",
};
const PROJECT_FILES = new Set([
  "handler-wrapups.json",
  HANDLER_SNAPSHOT_NAMESPACE.storeFileName,
  "handler-activity.jsonl",
  "handler-activity.1.jsonl",
]);
const SESSION_FILE = /^handler-session-.+\.json$/;
// An atomic write interrupted mid-way left "<name>.tmp" beside the store it was replacing.
const TMP_SUFFIX = ".tmp";
const REF_PREFIX = `${HANDLER_SNAPSHOT_NAMESPACE.refPrefix}/`;
// The trash directory is machine-wide, so one marker guards it across every project.
const TRASH_MARKER = ".handler-trash-swept";

export interface HandlerSweepResult {
  files: number;
  refs: number;
  dirs: number;
  failed: number;
}

const codeOf = (err: unknown): string => {
  const code = (err as { code?: unknown } | null)?.code;
  return typeof code === "string" ? code : "UNKNOWN";
};

/** Removes what the retired Handler left on disk and in the repo. Never throws. */
export async function sweepHandlerData(
  abDir: string,
  projectId: string,
  repoPath: string | undefined,
  git: LeadGit,
  deps: { rm?: typeof rm } = {},
): Promise<HandlerSweepResult> {
  const started = Date.now();
  const r: HandlerSweepResult = { files: 0, refs: 0, dirs: 0, failed: 0 };
  // Only a step name and an error code are logged: a file name carries a session id
  // and a path carries the user's home.
  const fail = (fields: Record<string, string | number>): void => {
    r.failed++;
    log.warn({ event: "handler_sweep_failed", ...fields }, "handler_sweep_failed");
  };

  try {
    const dir = join(abDir, "agents", projectId);
    let names: string[] = [];
    try {
      names = await readdir(dir);
    } catch (err) {
      if (codeOf(err) !== "ENOENT") fail({ step: "files", code: codeOf(err) });
    }
    for (const name of names) {
      const base = name.endsWith(TMP_SUFFIX) ? name.slice(0, -TMP_SUFFIX.length) : name;
      if (!PROJECT_FILES.has(base) && !SESSION_FILE.test(base)) continue;
      try {
        await unlink(join(dir, name));
        r.files++;
      } catch (err) {
        if (codeOf(err) !== "ENOENT") fail({ step: "file", code: codeOf(err) });
      }
    }
  } catch (err) {
    fail({ step: "files", code: codeOf(err) });
  }

  try {
    if (!existsSync(join(abDir, TRASH_MARKER))) {
      const trash = join(abDir, HANDLER_SNAPSHOT_NAMESPACE.trashDirName);
      const had = existsSync(trash);
      await (deps.rm ?? rm)(trash, { recursive: true, force: true });
      if (had) r.dirs++;
      await writeFile(join(abDir, TRASH_MARKER), "");
    }
  } catch (err) {
    fail({ step: "trash", code: codeOf(err) });
  }

  if (repoPath !== undefined) {
    try {
      const listed = await git(repoPath, ["for-each-ref", "--format=%(refname)", REF_PREFIX]);
      if (listed.exitCode !== 0) {
        fail({ step: "refs", exitCode: listed.exitCode });
      } else {
        for (const line of listed.stdout.split("\n")) {
          const ref = line.trim();
          // Defence in depth: never act on a ref outside the Handler's namespace.
          if (!ref || !ref.startsWith(REF_PREFIX)) continue;
          const del = await git(repoPath, ["update-ref", "-d", ref]);
          if (del.exitCode === 0) r.refs++;
          else fail({ step: "ref", exitCode: del.exitCode });
        }
      }
    } catch (err) {
      fail({ step: "refs", code: codeOf(err) });
    }
  }

  log.info({ event: "handler_sweep_done", ...r, ms: Date.now() - started }, "handler_sweep_done");
  return r;
}
