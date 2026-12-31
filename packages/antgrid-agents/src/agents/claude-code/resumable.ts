import { existsSync, realpathSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import type { ResumableArgs } from "../types";
import { resolveClaudeProjectsRoot } from "./handoff-snapshot";
import { CLAUDE_SLUG_MAX, claudeProjectSlug, isClaudeProjectFolder } from "./transcript-read";

function slugsOf(cwd: string): string[] {
  const path = resolve(cwd);
  let real = path;
  try {
    real = realpathSync(path);
  } catch {
    // A directory that is gone has no other name.
  }
  return [...new Set([claudeProjectSlug(path), claudeProjectSlug(real)])];
}

/** Claude Code looks for a conversation only in the folder named after the directory it runs in, and starts an empty
 *  one without an error when it is not there. */
export function claudeResumable({ agentSessionId, transcriptPath, cwd }: ResumableArgs): boolean | null {
  if (transcriptPath && !existsSync(transcriptPath)) return false;
  if (cwd === undefined) return true;
  const slugs = slugsOf(cwd);
  if (transcriptPath) {
    const folder = basename(dirname(transcriptPath));
    return slugs.some((slug) => isClaudeProjectFolder(folder, slug));
  }
  const root = resolveClaudeProjectsRoot(undefined);
  if (slugs.some((slug) => existsSync(join(root, slug, `${agentSessionId}.jsonl`)))) return true;
  return slugs.some((slug) => slug.length > CLAUDE_SLUG_MAX) ? null : false;
}
