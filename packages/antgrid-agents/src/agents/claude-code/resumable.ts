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

/** With a `cwd`, a conversation counts only when it is kept in the folder Claude Code names after that directory.
 *  Claude Code 2.1.358 also resumes one kept under another folder; that is not known of every version, so it is not relied on. */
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
