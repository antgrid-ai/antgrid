// New branches the Lead's tasks land on, and the pull request a finished one
// can open. A landing is the bridge's own record of a branch it cut: it is
// proposed with the first task, cut when that task starts, ready when every
// member has finished, and published only on the owner's Create PR tap.

import { randomUUID } from "node:crypto";
import { resolvePushTarget } from "../../git-branches";
import {
  LEAD_MAX_LANDINGS,
  LeadRefusal,
  shortTitle,
  TITLE_MAX,
  type LeadLanding,
  type LeadStoreState,
  type LeadTask,
} from "../contracts";
import { taskSlug } from "../branch-names";
import { isAncestor, revParse } from "../git-integrate";
import type { LeadCtx } from "../service";
import { hist, requireLeadOpen, requireUser, type Actor, type Result } from "./tasks";
import { recordTapForUser } from "./user-text";

const SAFE_NAME = /^[A-Za-z0-9_.][A-Za-z0-9_.\/-]*$/;
const ABSENT = "0";

const owning = (l: LeadLanding): boolean => l.state !== "published" && l.state !== "publishing";

function findLanding(state: Pick<LeadStoreState, "landings">, id: string): LeadLanding {
  const l = state.landings.find((x) => x.id === id);
  if (!l) throw new LeadRefusal("UNKNOWN_LANDING", `There is no new branch ${id}. Call get_state to see the current ones.`);
  return l;
}

/** Tasks that land on this branch; the pull request task is not one of them. */
export function landingMembers(d: Pick<LeadStoreState, "tasks">, id: string): LeadTask[] {
  return d.tasks.filter((t) => t.base?.landingId === id && t.publishes === undefined);
}

/** Runs inside the caller's mutate. A name already owned by a proposed, open or
 *  ready landing is shared, so several tasks can ship as one pull request. */
export function proposeLanding(d: LeadStoreState, a: { name: string; from: string; at: number }): string {
  const same = d.landings.find((l) => l.branch === a.name);
  if (same && (same.state === "publishing" || same.state === "published")) {
    throw new LeadRefusal("LANDING_PUBLISHED", `${a.name} already has a pull request. Pick another name.`);
  }
  if (same) return same.id;
  if (d.landings.length >= LEAD_MAX_LANDINGS) {
    const old = d.landings.findIndex((l) => l.state === "published");
    if (old === -1) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Too many new branches are in flight. Finish or drop one first.");
    }
    d.landings.splice(old, 1);
  }
  const l: LeadLanding = { id: randomUUID(), branch: a.name, from: a.from, state: "proposed", proposedAt: a.at };
  d.landings.push(l);
  return l.id;
}

/** A discarded or re-based draft leaves its proposed landing behind; nothing was cut, so it just goes. */
export function dropEmptyProposedLanding(d: LeadStoreState, id: string | undefined): void {
  if (id === undefined) return;
  const l = d.landings.find((x) => x.id === id);
  if (!l || l.state !== "proposed") return;
  if (landingMembers(d, id).some((t) => t.closedAt === undefined && t.state !== "cancelled")) return;
  d.landings = d.landings.filter((x) => x.id !== id);
}

async function localRefs(ctx: LeadCtx): Promise<string[]> {
  const r = await ctx.git(ctx.projectPath, ["for-each-ref", "--format=%(refname)", "refs/heads"]);
  if (r.exitCode !== 0) throw new LeadRefusal("INVALID_ARGUMENT", "Antgrid could not list the project's branches.");
  return r.stdout
    .split("\n")
    .map((x) => x.trim())
    .filter((x) => x.startsWith("refs/heads/"))
    .map((x) => x.slice("refs/heads/".length));
}

const clashes = (existing: string, name: string): boolean => {
  const a = existing.toLowerCase();
  const b = name.toLowerCase();
  return a === b || a.startsWith(`${b}/`) || b.startsWith(`${a}/`);
};

/** Makes the branch for a landing, once. The ref is only ever created, never
 *  moved or deleted, so a branch the user already has can never be touched. */
export async function cutLanding(ctx: LeadCtx, id: string): Promise<{ branch: string; from: string; created: boolean }> {
  const start = findLanding(ctx.read(), id);
  const done = { branch: start.branch, from: start.from, created: false };
  if (start.state !== "proposed" && start.state !== "cutting") return done;

  const check = await ctx.git(ctx.projectPath, ["check-ref-format", "--branch", start.branch]);
  if (check.exitCode !== 0 || !SAFE_NAME.test(start.branch)) {
    throw new LeadRefusal("BRANCH_NAME_INVALID", `${start.branch} is not a usable branch name.`);
  }
  const fromSha = start.state === "cutting" && start.fromSha ? start.fromSha : await revParse(ctx.git, ctx.projectPath, start.from);
  if (fromSha === null) {
    throw new LeadRefusal("BASE_NOT_FOUND", `There is no local branch ${start.from} to cut ${start.branch} from.`);
  }

  const names = await localRefs(ctx);
  const exact = names.includes(start.branch);
  const atFrom = exact && (await revParse(ctx.git, ctx.projectPath, `refs/heads/${start.branch}`)) === fromSha;
  if (names.some((n) => clashes(n, start.branch) && !(n === start.branch && atFrom))) {
    throw new LeadRefusal("BRANCH_EXISTS", `${start.branch} already exists. Pick another name, or use it as the base.`);
  }

  await ctx.mutate(
    (d) => {
      const l = findLanding(d, id);
      if (l.state === "proposed") {
        l.state = "cutting";
        l.fromSha = fromSha;
      }
    },
    { durable: true },
  );

  let created = !exact || start.state === "cutting";
  if (!exact) {
    const failure = await ctx.proof.withProjectLock(async () => {
      const r = await ctx.git(ctx.projectPath, [
        "update-ref",
        "-m",
        "antgrid: new branch",
        `refs/heads/${start.branch}`,
        fromSha,
        ABSENT.repeat(fromSha.length),
      ]);
      if (r.exitCode === 0) return null;
      // Two tasks on one branch can start together; the other start's cut is this one's too.
      return (await revParse(ctx.git, ctx.projectPath, `refs/heads/${start.branch}`)) === fromSha ? "adopted" : r.stderr.trim();
    });
    if (failure !== null && failure !== "adopted") {
      await ctx.mutate((d) => {
        const l = d.landings.find((x) => x.id === id);
        if (l?.state === "cutting") l.state = "proposed";
      });
      throw new LeadRefusal("BRANCH_EXISTS", `${start.branch} could not be created. Pick another name.`);
    }
    created = failure === null;
  }

  await ctx.mutate(
    (d) => {
      const l = findLanding(d, id);
      if (l.state === "open" || l.state === "ready") return;
      l.cutSha = fromSha;
      l.cutAt = ctx.now();
      l.state = "open";
    },
    { durable: true },
  );
  return { branch: start.branch, from: start.from, created };
}

/** Runs inside the caller's mutate; the caller emits `landing_ready` after the
 *  write for the branch this returns. */
export function settleLanding(d: LeadStoreState, id: string | undefined, now: number): { ready?: string } {
  if (id === undefined) return {};
  const l = d.landings.find((x) => x.id === id);
  if (!l || (l.state !== "open" && l.state !== "ready")) return {};
  const members = landingMembers(d, id);
  const unfinished = members.some((t) => t.state !== "done" && t.state !== "cancelled");
  const merged = members.some((t) => t.state === "done" && t.integration?.mergedSha !== undefined);
  if (l.state === "ready") {
    if (unfinished || !merged) {
      l.state = "open";
      delete l.readyAt;
    }
    return {};
  }
  if (unfinished || !merged) return {};
  l.state = "ready";
  l.readyAt = now;
  return { ready: l.branch };
}

/** Which remote a pull request would push to; null when there is none to trust. */
export async function noteLandingRemote(ctx: LeadCtx, id: string): Promise<void> {
  const l = ctx.read().landings.find((x) => x.id === id);
  if (!l) return;
  const target = SAFE_NAME.test(l.branch) ? await resolvePushTarget(ctx.projectPath, l.branch).catch(() => null) : null;
  const remote = target && target.remote !== "." && SAFE_NAME.test(target.remote) ? target.remote : null;
  if (l.remote === remote) return;
  await ctx.mutate((d) => {
    const x = d.landings.find((y) => y.id === id);
    if (x) x.remote = remote;
  });
}

/** After a restart: remotes for landings waiting on Create PR, and a cut a crash interrupted. */
export async function recoverLandings(ctx: LeadCtx): Promise<void> {
  for (const l of ctx.read().landings) {
    if (l.state === "ready") await noteLandingRemote(ctx, l.id);
    if (l.state !== "cutting") continue;
    const sha = await revParse(ctx.git, ctx.projectPath, `refs/heads/${l.branch}`);
    if (sha !== null && sha === l.fromSha) {
      await ctx.mutate(
        (d) => {
          const x = d.landings.find((y) => y.id === l.id);
          if (!x || x.state !== "cutting") return;
          x.cutSha = l.fromSha;
          x.cutAt = ctx.now();
          x.state = "open";
        },
        { durable: true },
      );
    } else {
      await ctx.mutate((d) => {
        const x = d.landings.find((y) => y.id === l.id);
        if (x?.state === "cutting") x.state = "proposed";
      });
    }
  }
}

export function finishPublish(d: LeadStoreState, id: string, prUrl: string, now: number): void {
  const l = findLanding(d, id);
  l.state = "published";
  if (l.publish) {
    l.publish.prUrl = prUrl;
    l.publish.pushedAt = now;
  }
}

/** The task the pull request tap creates. It is not a slot's worth of work: it
 *  exists so one agent can push and open the request under the usual gates. */
function createPublishTask(d: LeadStoreState, l: LeadLanding, messageId: string, text: string, at: number): LeadTask {
  const title = `Open pull request for ${l.branch}`.slice(0, TITLE_MAX);
  const task: LeadTask = {
    id: randomUUID(),
    title,
    short: shortTitle(title),
    slug: taskSlug(undefined, title),
    areas: [],
    state: "working",
    order: d.tasks.reduce((m, t) => Math.max(m, t.order), -1) + 1,
    createdAt: at,
    startedAt: at,
    firstMessageId: messageId,
    goals: [
      {
        id: randomUUID(),
        title: `The pull request for ${l.branch} is open`.slice(0, TITLE_MAX),
        ref: "G1",
        quote: text.slice(0, 500),
        sourceMessageId: messageId,
        addedAt: at,
        addedAfterStart: false,
        dependsOn: [],
        proof: { kind: "report" },
        state: "open",
        evidence: [],
      },
    ],
    allowedCommands: [],
    approvedCommands: [],
    afterTaskIds: [],
    publishes: l.id,
    base: { branch: l.branch, by: "user", at },
    stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
    history: [],
    safeguards: [],
  };
  hist(task, at, "task_created", "Pull request requested.");
  hist(task, at, "task_started", "Task started.");
  d.tasks.push(task);
  return task;
}

export async function createPr(ctx: LeadCtx, actor: Actor, input: { landingId: string }): Promise<Result> {
  requireUser(actor, "create a pull request");
  const first = ctx.read();
  requireLeadOpen(first);
  const seen = findLanding(first, input.landingId);
  if (seen.state === "published") {
    throw new LeadRefusal("LANDING_PUBLISHED", `${seen.branch} already has a pull request.`);
  }
  if (seen.state === "publishing" && seen.publish) return { taskId: seen.publish.taskId, state: "publishing", branch: seen.branch };
  if (seen.state !== "ready") {
    throw new LeadRefusal("LANDING_NOT_READY", `${seen.branch} is not finished yet. Every task on it must be done first.`);
  }

  const target = await resolvePushTarget(ctx.projectPath, seen.branch).catch(() => null);
  if (!target || target.remote === "." || !SAFE_NAME.test(target.remote)) {
    throw new LeadRefusal("NO_REMOTE", "This project has no remote to push to.");
  }
  const tip = await revParse(ctx.git, ctx.projectPath, `refs/heads/${seen.branch}`);
  if (tip === null || !seen.cutSha || !(await isAncestor(ctx.git, ctx.projectPath, seen.cutSha, tip))) {
    throw new LeadRefusal("LANDING_MOVED", `${seen.branch} changed since it was cut. Check it before opening a pull request.`);
  }

  const out = await ctx.mutate(
    (d) => {
      const l = findLanding(d, input.landingId);
      requireLeadOpen(d);
      if (l.state === "published") throw new LeadRefusal("LANDING_PUBLISHED", `${l.branch} already has a pull request.`);
      if (l.state === "publishing" && l.publish) {
        return { result: { taskId: l.publish.taskId, state: "publishing", branch: l.branch }, title: undefined };
      }
      if (l.state !== "ready") {
        throw new LeadRefusal("LANDING_NOT_READY", `${l.branch} is not finished yet. Every task on it must be done first.`);
      }
      if (l.cutSha !== seen.cutSha) {
        throw new LeadRefusal("LANDING_MOVED", `${l.branch} changed since it was cut. Check it before opening a pull request.`);
      }
      const at = ctx.now();
      const text = `Create a pull request for ${l.branch} into ${l.from}.`;
      const messageId = recordTapForUser(actor, d, at, text, null);
      const task = createPublishTask(d, l, messageId, text, at);
      const m = d.userMessages.find((x) => x.id === messageId);
      if (m) {
        m.taskId = task.id;
        m.binding = "explicit";
      }
      l.publish = { taskId: task.id, messageId, remote: target.remote, tipSha: tip, requestedAt: at };
      l.state = "publishing";
      return { result: { taskId: task.id, state: "publishing", branch: l.branch }, title: task.title };
    },
    { durable: true },
  );
  if (out.title !== undefined) ctx.event("pr_requested", { t: out.title, branch: seen.branch }, [out.result.taskId]);
  return out.result;
}
