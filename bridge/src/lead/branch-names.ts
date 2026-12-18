import { branchSlug } from "../worktrees/checkout-names";
import { LeadRefusal, SLUG_MAX, type LeadGit } from "./contracts";

const PROPOSED_SLUG = /^[a-z0-9]+(-[a-z0-9]+){0,3}$/;

/** A short, stable name for a task's branches, fixed when the draft is created so
 *  a later rename of the task never moves its refs. */
export function taskSlug(proposed: string | undefined, title: string): string {
  if (proposed !== undefined && proposed.length <= SLUG_MAX && PROPOSED_SLUG.test(proposed)) return proposed;
  const full = branchSlug(title);
  let cut = full;
  if (full.length > SLUG_MAX) {
    const boundary = full.lastIndexOf("-", SLUG_MAX);
    // A single long word has no boundary to fall back to; a hard cut keeps it
    // recognisable where "task" would not.
    cut = boundary > 0 ? full.slice(0, boundary) : full.slice(0, SLUG_MAX);
  }
  cut = cut.replace(/^-+|-+$/g, "");
  return cut || "task";
}

async function refExists(git: LeadGit, repoPath: string, ref: string): Promise<boolean> {
  return (await git(repoPath, ["show-ref", "--verify", "--quiet", ref])).exitCode === 0;
}

/** `orchestrator` unless a branch of exactly that name exists: it would block
 *  every `orchestrator/<task>/<worker>` ref beneath it. */
export async function leadBranchStem(git: LeadGit, repoPath: string): Promise<"orchestrator" | "antgrid-orchestrator"> {
  return (await refExists(git, repoPath, "refs/heads/orchestrator")) ? "antgrid-orchestrator" : "orchestrator";
}

/** `<stem>/<taskSlug>/<workerSlug>`, never `<stem>/<taskSlug>` alone, because that
 *  ref would block its own children. */
export async function nextLeadBranch(
  git: LeadGit,
  repoPath: string,
  task: string,
  workerSlug: string,
): Promise<string> {
  const stem = await leadBranchStem(git, repoPath);
  const worker = taskSlug(workerSlug, workerSlug);
  for (let suffix = 1; suffix <= 9; suffix++) {
    const candidate = `${stem}/${task}/${suffix === 1 ? worker : `${worker}-${suffix}`}`;
    if (!(await refExists(git, repoPath, `refs/heads/${candidate}`))) return candidate;
  }
  throw new LeadRefusal("WORKER_LIMIT", "Could not choose a unique branch name.");
}
