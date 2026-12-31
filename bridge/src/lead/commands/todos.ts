// The to-do list: plans the Lead proposes and the owner confirms, the changes the
// Lead may make on its own, and what the owner does from the panel. Nothing here
// widens what a task may run: authority comes only from a plan_ok the owner
// confirmed, or from the owner's own words in a message the Lead cites.

import { randomUUID } from "node:crypto";
import type { z } from "zod";
import {
  LeadRefusal,
  MAX_OPEN_TODOS,
  MAX_LEAD_SUGGESTIONS,
  MAX_TASK_DEPS,
  USER_TEXT_MAX,
  authorizes,
  citeMessage,
  citesTask,
  heldByOwnerElsewhere,
  inUsersPlace,
  isAnswered,
  isAnswerNew,
  keepRecentImports,
  uncite,
  type TodosChange,
  type TodosChangeSet,
  type TodosPlan,
  type LandsOn,
  type LeadTodosMeta,
  type LeadGoal,
  type LeadNeedsYou,
  type LeadStopKind,
  type LeadStoreState,
  type LeadTask,
  type LeadTaskBase,
  type LeadToolName,
  type LeadToolSpec,
  type ProofSpec,
  type UserMessage,
} from "../contracts";
import { itemReady, keepGoingCandidates, openTodoItems, positionOf } from "../todo-order";
import { waitReaches } from "../slots";
import { taskSlug } from "../branch-names";
import { assertTaskRoom, makeTaskRoom } from "../store";
import { draftDigest } from "../draft-digest";
import { readLeadFile, type LeadReadRoots } from "../read-tools";
import type { LeadCtx } from "../service";
import { adoptDecisions, releaseTaskDecisions } from "./decisions";
import { answerLeadQuestion } from "./ask-user";
import {
  assignSlots,
  checkGoalTargets,
  claimedNewBranches,
  coversLostStop,
  lostStops,
  liveWriterFact,
  findTask,
  GOAL_EXPECTS_DEFAULT,
  currentBranch,
  gitOut,
  hist,
  messageById,
  quoteIn,
  requireLeadOpen,
  requireUser,
  startTaskAs,
  type Actor,
  type Result,
} from "./tasks";
import { recordPlanOk } from "./user-text";

type ToolInput<N extends LeadToolName> = z.infer<Extract<LeadToolSpec, { name: N }>["input"]>;
type TodosOp = ToolInput<"update_todos">["changes"][number];
type GoalIn = {
  title: string;
  quote: string;
  userMessageId?: string | undefined;
  proof: ProofSpec;
  expects: string;
  needsEvidence?: true | undefined;
  fromIssue?: true | undefined;
  stop?: LeadStopKind | undefined;
};
type TodoLink = NonNullable<LeadTodosMeta["link"]>;
type ItemBody = { title: string; short: string; goals: readonly GoalIn[] };

const FILE_PAGES_MAX = 20;
const MAX_CHANGES_KEPT = 30;
const MAX_CHANGE_SETS = 20;
const DISMISSED_WINDOW = 20;

/** Given to the Lead with every plan so it never promises more than the OK does. */
const PLAN_OK_FACT =
  "The user's OK confirms the plan and starts the first item now. The others start by themselves only while Keep going is on; otherwise the user presses Start on each, or asks you in chat to start it.";

function leadOnly(actor: Actor, what: string): void {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", `Only the orchestrator ${what}.`);
}

const nextOrder = (d: Pick<LeadStoreState, "tasks">): number => d.tasks.reduce((m, t) => Math.max(m, t.order), -1) + 1;
const isSuggestion = (t: LeadTask): boolean => t.todos?.suggested !== undefined && t.todos.confirmed === undefined;
const placedItems = (d: Pick<LeadStoreState, "tasks">): LeadTask[] => openTodoItems(d).filter((t) => !isSuggestion(t));

// ---------------------------------------------------------------------------
// Pure helpers
// ---------------------------------------------------------------------------

/** The card text the owner OKs: title and each goal. */
export function renderOkText(item: { title: string; goals: readonly { title: string }[] }): string {
  return [item.title, ...item.goals.map((g) => `- ${g.title}`)].join("\n");
}

const isWordChar = (c: string | undefined): boolean => c !== undefined && /[\p{L}\p{N}_]/u.test(c);

/** A case-insensitive token match: "do the parser first" names "parser", "reparse" does not. */
function namesToken(quote: string, token: string): boolean {
  const q = quote.toLowerCase();
  const t = token.toLowerCase();
  if (t.length === 0) return false;
  let from = 0;
  for (;;) {
    const i = q.indexOf(t, from);
    if (i < 0) return false;
    const before = i === 0 ? undefined : q[i - 1];
    const after = q[i + t.length];
    const startOk = before === undefined || !(isWordChar(before) || before === "/" || before === "-");
    const endOk = after === undefined || !(isWordChar(after) || after === "/" || after === "-");
    if (startOk && endOk) return true;
    from = i + 1;
  }
}

export function namesItem(quote: string, item: Pick<LeadTask, "title" | "short">, position: number): boolean {
  return namesToken(quote, item.title) || namesToken(quote, item.short) || (position > 0 && namesToken(quote, `#${position}`));
}

const boundTo = (m: UserMessage, t: LeadTask): boolean =>
  m.taskId === t.id && (m.binding === "explicit" || m.binding === "user_rebind");

const leadChangedSince = (t: LeadTask, kinds: readonly TodosChange["kind"][], at: number): boolean =>
  (t.todos?.changes ?? []).some((c) => c.actor === "lead" && c.at >= at && kinds.includes(c.kind));

/** Names as the owner saw them when they wrote: a title the Lead reworded, or a
 *  position its own moves or drops shifted, since then cannot be what they meant. */
/** "#344" for an item linked to …/issues/344: the name the owner and the tracker both give it. */
function issueToken(t: LeadTask): string | undefined {
  const url = t.todos?.link?.url;
  if (url === undefined) return undefined;
  try {
    const n = /\/(\d+)\/?$/.exec(new URL(url).pathname)?.[1];
    return n === undefined ? undefined : `#${n}`;
  } catch {
    return undefined;
  }
}

/** An issue number names one item only while no other open item answers to it, by its own issue or by position. */
function namesByIssue(d: LeadStoreState, quote: string, t: LeadTask): boolean {
  const token = issueToken(t);
  if (token === undefined || !namesToken(quote, token)) return false;
  return !openTodoItems(d).some((x) => x.id !== t.id && (issueToken(x) === token || `#${positionOf(d, x.id)}` === token));
}

function namesItemNow(d: LeadStoreState, m: UserMessage, quote: string, t: LeadTask): boolean {
  if (!leadChangedSince(t, ["reworded"], m.at) && (namesToken(quote, t.title) || namesToken(quote, t.short) || namesByIssue(d, quote, t))) return true;
  const position = positionOf(d, t.id);
  if (position <= 0 || !namesToken(quote, `#${position}`)) return false;
  return !d.tasks.some((x) => leadChangedSince(x, ["moved", "dropped", "added"], m.at));
}

function importKey(path: string): string {
  const p = path.replace(/\\/g, "/");
  return process.platform === "win32" ? p.toLowerCase() : p;
}

/** One issue is one key however the Lead spells its address: host case, a trailing slash and a fragment do not make a new issue. */
export function linkKey(url: string): string {
  const u = new URL(url);
  return `${u.origin}${u.pathname.replace(/\/+$/, "")}${u.search}`;
}

/** The issues the user already has: on an open item, or imported before. A link that no longer parses never matches. */
function linksTaken(d: LeadStoreState, except?: string): Set<string> {
  const keys = new Set<string>();
  const add = (url: string | undefined): void => {
    if (url === undefined) return;
    try {
      keys.add(linkKey(url));
    } catch {
      // Stored links were validated on the way in.
    }
  };
  for (const t of openTodoItems(d)) if (t.id !== except) add(t.todos?.link?.url);
  for (const x of d.todos.imports) add(x.url);
  return keys;
}

/** `forUser` words the refusal for the owner's OK, which can find the issue taken since the Lead proposed it. */
function refuseTakenLinks(d: LeadStoreState, links: readonly (TodoLink | undefined)[], except?: string, forUser = false): void {
  const taken = linksTaken(d, except);
  for (const l of links) {
    if (!l) continue;
    const key = linkKey(l.url);
    if (taken.has(key)) {
      throw new LeadRefusal(
        "ALREADY_IMPORTED",
        forUser
          ? `${l.url} is already on the to-do list or was imported before. Ask the orchestrator to propose this again without it.`
          : `${l.url} is already on the to-do list or was imported before. Import it again only when the user asks.`,
      );
    }
    taken.add(key);
  }
}

function note(
  t: LeadTask,
  at: number,
  actor: TodosChange["actor"],
  kind: TodosChange["kind"],
  detail: string,
  extra: { userMessageId?: string | undefined; reason?: string | undefined } = {},
): string {
  const meta = t.todos;
  const id = randomUUID();
  if (!meta) return id;
  meta.changes.push({
    id,
    at,
    actor,
    kind,
    detail: detail.slice(0, 120),
    ...(extra.reason ? { reason: extra.reason.slice(0, 200) } : {}),
    ...(extra.userMessageId ? { userMessageId: extra.userMessageId } : {}),
  });
  if (meta.changes.length > MAX_CHANGES_KEPT) meta.changes.splice(0, meta.changes.length - MAX_CHANGES_KEPT);
  return id;
}

function todosDraft(d: LeadStoreState, taskId: string): LeadTask {
  const t = findTask(d, taskId);
  if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has started. To-do changes only apply to items that have not.");
  if (!t.todos) throw new LeadRefusal("INVALID_ARGUMENT", "That task is not a to-do item.");
  // A task in the user's own folder or session is never a to-do item: a scope change could hand
  // it a merge goal, and an OK would put it where keep going starts it unasked.
  if (inUsersPlace(t)) {
    throw new LeadRefusal(
      t.noBranch ? "NO_BRANCH_TASK" : "INVALID_ARGUMENT",
      `This task works in the user's own ${t.noBranch ? "project folder" : "session"} and is not a to-do item. Rewrite it with create_task and replaceDraftId.`,
    );
  }
  return t;
}



function checkDependency(d: LeadStoreState, taskId: string, afterId: string): void {
  if (afterId === taskId) throw new LeadRefusal("BAD_DEPENDENCY", "An item cannot wait on itself.");
  if (!d.tasks.some((t) => t.id === afterId)) throw new LeadRefusal("BAD_DEPENDENCY", `There is no task ${afterId} to wait on.`);
  if (waitReaches(d, afterId, taskId)) throw new LeadRefusal("BAD_DEPENDENCY", "That would make the items wait on each other.");
}

/** Hands the order slots the placed items already hold to them in the new sequence, so no other task's order moves. */
function placeAt(d: LeadStoreState, taskId: string, position: number): number {
  const list = placedItems(d);
  const from = list.findIndex((t) => t.id === taskId);
  if (from < 0) throw new LeadRefusal("INVALID_ARGUMENT", "Only an item in the to-do list can be moved.");
  const slots = list.map((t) => t.order);
  const [moved] = list.splice(from, 1);
  const to = Math.min(Math.max(position, 1), list.length + 1) - 1;
  list.splice(to, 0, moved!);
  list.forEach((t, i) => {
    t.order = slots[i]!;
  });
  return to + 1;
}

function checkBody(d: LeadStoreState, body: ItemBody): void {
  checkGoalTargets(d, body.goals);
}

function makeGoals(at: number, goals: readonly GoalIn[], sourceMessageId: string): LeadGoal[] {
  return goals.map((g, i) => ({
    id: randomUUID(),
    title: g.title,
    ref: `G${i + 1}`,
    quote: g.quote.slice(0, 500),
    sourceMessageId,
    addedAt: at,
    addedAfterStart: false,
    dependsOn: [],
    proof: g.proof,
    state: "open" as const,
    expects: g.expects,
    ...(g.needsEvidence ? { needsEvidence: true as const } : {}),
    ...(g.fromIssue ? { fromIssue: true as const } : {}),
    ...(g.stop ? { stop: { kind: g.stop, setAt: at } } : {}),
  }));
}

const storedStop = (stop: LeadStopKind | undefined) => (stop ? { stop: { kind: stop } } : {});

function newDraft(
  d: LeadStoreState,
  at: number,
  a: {
    title: string;
    short: string;
    firstMessageId: string;
    goals: LeadGoal[];
    afterTaskIds?: readonly string[];
    todos: LeadTodosMeta;
    base?: LeadTaskBase | undefined;
  },
): LeadTask {
  makeTaskRoom(d, 1, a.afterTaskIds ?? []);
  const task: LeadTask = {
    id: randomUUID(),
    title: a.title,
    short: a.short,
    slug: taskSlug(undefined, a.title),
    areas: [],
    state: "draft",
    order: nextOrder(d),
    createdAt: at,
    firstMessageId: a.firstMessageId,
    goals: a.goals,
    afterTaskIds: [...(a.afterTaskIds ?? [])],
    todos: a.todos,
    ...(a.base ? { base: a.base } : {}),
    stall: { noProgressTurnEnds: 0, recentProgressKeys: [] },
    history: [],
    safeguards: [],
  };
  hist(task, at, "task_created", "To-do item added.");
  d.tasks.push(task);
  return task;
}

/** A dropped item keeps its row, closed, so the panel can list it and the Lead is told not to bring it back. */
function dropItem(
  d: LeadStoreState,
  t: LeadTask,
  at: number,
  o: {
    actor: TodosChange["actor"];
    kind: TodosChange["kind"];
    by: "user" | "bridge";
    userMessageId?: string | undefined;
    reason?: string | undefined;
    leadSuggested?: string | undefined;
  },
): void {
  t.state = "cancelled";
  t.finishedAt = at;
  t.closedAt = at;
  if (t.todos) {
    t.todos.dropped = {
      at,
      by: o.by,
      ...(o.userMessageId ? { userMessageId: o.userMessageId } : {}),
      ...(o.reason ? { reason: o.reason.slice(0, 120) } : {}),
      ...(o.leadSuggested ? { leadSuggested: o.leadSuggested.slice(0, 120) } : {}),
    };
    delete t.todos.pending;
    delete t.todos.needsOk;
  }
  for (const m of d.userMessages) {
    if (m.via !== "plan_ok" && citesTask(m, t.id)) uncite(m, t.id);
  }
  releaseTaskDecisions(d, t.id);
  hist(t, at, "task_cancelled", "Dropped from the to-do list.");
  note(t, at, o.actor, o.kind, `Dropped ${t.title}`, { userMessageId: o.userMessageId, reason: o.reason });
}

async function readWhole(roots: LeadReadRoots, path: string): Promise<{ path: string; text: string }> {
  let offset = 0;
  let rel = path;
  const parts: string[] = [];
  for (let page = 0; page < FILE_PAGES_MAX; page++) {
    const r = await readLeadFile(roots, { path, offset });
    rel = r.path;
    parts.push(r.text);
    if (!r.truncated || r.lines === 0) break;
    offset += r.lines;
  }
  return { path: rel, text: parts.join("\n") };
}

function rootsOf(ctx: LeadCtx): LeadReadRoots {
  return { projectPath: ctx.projectPath, workerPath: () => undefined };
}

// ---------------------------------------------------------------------------
// Git reads kept local so this file never reaches into tasks.ts internals
// ---------------------------------------------------------------------------

async function localBranches(ctx: LeadCtx): Promise<string[]> {
  const out = await gitOut(ctx, ctx.projectPath, ["for-each-ref", "--format=%(refname)", "refs/heads"]);
  return (out ?? "")
    .split("\n")
    .map((l) => l.trim())
    .filter((l) => l.startsWith("refs/heads/"))
    .map((l) => l.slice("refs/heads/".length));
}

async function defaultBase(ctx: LeadCtx, branches: readonly string[]): Promise<string | null> {
  if (branches.includes("development")) return "development";
  const head = await currentBranch(ctx, ctx.projectPath);
  return head !== null && /^[^-\s][^\s]{0,199}$/.test(head) && !head.includes("..") ? head : null;
}

const NEW_BRANCH_NAME = /^[A-Za-z0-9_.][A-Za-z0-9_.\/-]{0,99}$/;
function newBranchNameOk(name: string): boolean {
  return (
    NEW_BRANCH_NAME.test(name) &&
    !name.includes("..") &&
    !name.endsWith("/") &&
    !name.endsWith(".lock") &&
    name !== "HEAD" &&
    name !== "orchestrator" &&
    name !== "antgrid-orchestrator" &&
    !name.startsWith("antgrid/") &&
    !name.startsWith("orchestrator/") &&
    !name.startsWith("antgrid-orchestrator/")
  );
}

// ---------------------------------------------------------------------------
// propose_todos / confirm_plan / get_plan
// ---------------------------------------------------------------------------

/** The Lead's open chat questions about the messages this plan comes from, less those it
 *  listed. A plan that names no message may rest on any of them. A question on a plan
 *  already confirmed stays with that plan, whose item index would not fit this one. */
function unlistedQuestions(d: LeadStoreState, i: ToolInput<"propose_todos">): string[] {
  const from = new Set<string>([
    ...(i.askedBy !== undefined ? [i.askedBy] : []),
    ...(i.source.kind === "chat" ? i.source.userMessageIds : []),
    ...i.items.flatMap((it) => it.goals.flatMap((g) => (g.userMessageId !== undefined ? [g.userMessageId] : []))),
  ]);
  const taken = new Set([...(i.questionIds ?? []), ...d.todos.plans.flatMap((p) => (p.status === "confirmed" ? p.questionIds : []))]);
  return d.needsYou
    .filter((n) => n.kind === "lead_question" && n.taskId === null && n.resolvedAt === undefined && n.ask !== undefined && !taken.has(n.id))
    .filter((n) => from.size === 0 || n.ask!.aboutMessageIds.some((id) => from.has(id)))
    .map((n) => n.id);
}

export async function proposeTodos(
  ctx: LeadCtx,
  roots: LeadReadRoots,
  actor: Actor,
  i: ToolInput<"propose_todos">,
): Promise<Result> {
  leadOnly(actor, "proposes a to-do list");
  requireLeadOpen(ctx.read());
  let file: { path: string; text: string } | undefined;
  if (i.source.kind === "file") {
    file = await readWhole(roots, i.source.path);
    if (ctx.read().todos.imports.some((x) => x.path !== undefined && importKey(x.path) === importKey(file!.path))) {
      throw new LeadRefusal(
        "ALREADY_IMPORTED",
        `${file.path} was already imported. When the user asks for it to be read again, use update_todos with fromFile.`,
      );
    }
  }

  return ctx.mutate((d) => {
    requireLeadOpen(d);
    const at = ctx.now();
    if (openTodoItems(d).length + i.items.length > MAX_OPEN_TODOS) {
      throw new LeadRefusal("TODOS_FULL", "The to-do list is full. Ask the user to drop or finish items first.");
    }
    // Only a check: a plan makes no task until the user confirms it, so nothing is dropped for it yet.
    assertTaskRoom(d, i.items.length);
    const waiting = d.todos.plans.filter((p) => p.status === "waiting");
    if (i.replacesPlanId !== undefined) {
      const old = d.todos.plans.find((p) => p.id === i.replacesPlanId);
      if (!old || old.status !== "waiting") throw new LeadRefusal("PLAN_NOT_WAITING", "That plan is not waiting for the user.");
    }
    if (i.askedBy !== undefined) messageById(d, i.askedBy);
    const tracker = i.source.kind === "tracker";
    if (tracker) {
      // The bridge never sees the issue text, so the one thing it can hold the Lead to is
      // that the user's own typed words asked for an import at all.
      const asked = i.askedBy === undefined ? undefined : messageById(d, i.askedBy);
      if (
        !asked ||
        i.askedQuote === undefined ||
        asked.trimmed ||
        (asked.via !== "chat" && asked.via !== "add_to_task") ||
        !authorizes(asked) ||
        !quoteIn(i.askedQuote, asked.text)
      ) {
        throw new LeadRefusal("NOT_ASKED", "Import from a tracker only when the user asks, and pass askedBy and askedQuote naming the message and the words that asked.");
      }
      if (i.items.some((it) => it.link === undefined)) {
        throw new LeadRefusal("INVALID_ARGUMENT", "Every item imported from a tracker carries the link of its issue.");
      }
    }
    refuseTakenLinks(d, i.items.map((it) => it.link));

    const sources = new Map<string, UserMessage>();
    if (i.source.kind === "chat") {
      for (const id of i.source.userMessageIds) sources.set(id, messageById(d, id));
    }
    // Stored on the plan so the confirm binds the message and carries its decisions.
    // An issue's words are unchecked, but a goal quoting the user's own message keeps that message so it is told as theirs.
    const userQuote = (g: { quote: string; userMessageId?: string | undefined }): string | undefined => {
      const m = g.userMessageId === undefined ? undefined : d.userMessages.find((x) => x.id === g.userMessageId);
      return m && authorizes(m) && quoteIn(g.quote, m.text) ? m.id : undefined;
    };
    const goalSource = (g: { quote: string; userMessageId?: string | undefined }): string | undefined =>
      file ? undefined : tracker ? userQuote(g) : (g.userMessageId ?? (sources.size === 1 ? [...sources.keys()][0] : undefined));

    i.items.forEach((item, idx) => {
      for (const n of item.after) {
        if (n < 1 || n > idx) throw new LeadRefusal("BAD_DEPENDENCY", `Item ${idx + 1} can only wait on an earlier item.`);
      }
      checkBody(d, item);
      if (renderOkText(item).length > USER_TEXT_MAX) {
        throw new LeadRefusal("INVALID_ARGUMENT", `"${item.title}" is too long for one card. Split it into smaller items.`);
      }
      for (const g of item.goals) {
        // An issue's words live in a connector's reply the bridge cannot read: the user's OK of the plan, which shows each link, is the gate.
        if (tracker) continue;
        if (file) {
          if (!quoteIn(g.quote, file.text)) {
            throw new LeadRefusal("QUOTE_NOT_IN_FILE", `The quote for "${g.title}" is not in ${file.path}. Quote the file's own words.`);
          }
          continue;
        }
        const id = goalSource(g);
        const m = id === undefined ? undefined : sources.get(id);
        if (!m) throw new LeadRefusal("INVALID_ARGUMENT", `Goal "${g.title}" must name one of the plan's messages in userMessageId.`);
        if (!authorizes(m) || !quoteIn(g.quote, m.text)) {
          throw new LeadRefusal("QUOTE_NOT_FOUND", `The quote for "${g.title}" is not a verbatim part of the user's own message.`);
        }
      }
      const nb = item.landsOn && "newBranch" in item.landsOn ? item.landsOn.newBranch : undefined;
      if (nb && !newBranchNameOk(nb.name)) {
        throw new LeadRefusal("BRANCH_NAME_INVALID", `${nb.name} is not a usable branch name.`);
      }
      if (nb) {
        const lower = nb.name.toLowerCase();
        const twin = i.items.findIndex((other, at) => {
          const o = at < idx && other.landsOn && "newBranch" in other.landsOn ? other.landsOn.newBranch.name.toLowerCase() : undefined;
          return o !== undefined && (o === lower || o.startsWith(`${lower}/`) || lower.startsWith(`${o}/`));
        });
        if (twin >= 0) {
          throw new LeadRefusal("INVALID_ARGUMENT", `Items ${twin + 1} and ${idx + 1} name the same new branch, ${nb.name}. One branch belongs to one item; give each its own name, or put both pieces of work in one item.`);
        }
      }
      const base = item.landsOn && "base" in item.landsOn ? item.landsOn.base : undefined;
      if (base) {
        const m = messageById(d, base.userMessageId);
        if (!authorizes(m) || !quoteIn(base.quote, m.text) || !namesToken(base.quote, base.branch)) {
          throw new LeadRefusal("QUOTE_NOT_FOUND", "landsOn.base must quote the user's own words that name the branch.");
        }
      }
    });
    const cited = new Set([...sources.keys(), ...i.items.flatMap((it) => it.goals.map(goalSource))]);
    for (const id of cited) {
      const held = id === undefined ? undefined : heldByOwnerElsewhere(d, messageById(d, id), undefined);
      if (held) {
        throw new LeadRefusal("MESSAGE_NOT_BOUND", `The user put message ${id} on task "${held.title}"; quote it only there, or ask the user.`);
      }
    }

    for (const id of i.questionIds ?? []) {
      const row = d.needsYou.find((n) => n.id === id);
      if (!row || row.kind !== "lead_question" || row.resolvedAt !== undefined) {
        throw new LeadRefusal("INVALID_ARGUMENT", `There is no open question ${id}. Ask it with ask_user first.`);
      }
    }
    const itemOf = new Map<string, number>();
    for (const q of i.questionItems ?? []) {
      if (!(i.questionIds ?? []).includes(q.questionId)) {
        throw new LeadRefusal("INVALID_ARGUMENT", `Question ${q.questionId} is not one of the plan's questionIds.`);
      }
      if (itemOf.has(q.questionId)) throw new LeadRefusal("INVALID_ARGUMENT", `Question ${q.questionId} is named twice in questionItems.`);
      if (q.itemIndex >= i.items.length) {
        throw new LeadRefusal("INVALID_ARGUMENT", `The plan has ${i.items.length} items, numbered from 0; there is no item ${q.itemIndex}.`);
      }
      itemOf.set(q.questionId, q.itemIndex);
    }

    const added = unlistedQuestions(d, i);
    const questionIds = [...new Set([...(i.questionIds ?? []), ...added])];

    // The user answers whichever plan card is open, so a new plan supersedes every waiting one
    // whether or not the Lead named it; leaving two open would let an OK land on stale items.
    for (const p of waiting) p.status = "replaced";
    // An index from a plan this one replaces would point into the wrong item list,
    // including on a card the new plan no longer lists.
    for (const id of new Set([...waiting.flatMap((p) => p.questionIds), ...questionIds])) {
      const ask = d.needsYou.find((n) => n.id === id)?.ask;
      if (!ask) continue;
      const idx = itemOf.get(id);
      if (idx === undefined) delete ask.itemIndex;
      else ask.itemIndex = idx;
    }
    const plan: TodosPlan = {
      id: randomUUID(),
      at,
      status: "waiting",
      source:
        i.source.kind === "file"
          ? { kind: "file", path: file!.path }
          : i.source.kind === "tracker"
            ? { kind: "tracker", name: i.source.name }
            : { kind: "chat", userMessageIds: i.source.userMessageIds },
      ...(i.askedBy ? { askedBy: i.askedBy } : {}),
      intro: i.intro,
      items: i.items.map((it) => ({
        title: it.title,
        short: it.short,
        ...(it.why ? { why: it.why } : {}),
        orderNote: it.orderNote,
        after: [...new Set(it.after)],
        goals: it.goals.map((g) => {
          const from = goalSource(g);
          return {
            title: g.title,
            quote: g.quote,
            ...(from ? { userMessageId: from } : {}),
            proof: g.proof,
            expects: g.expects,
            ...(g.needsEvidence ? { needsEvidence: true as const } : {}),
            ...storedStop(g.stop),
          };
        }),
        ...(it.link ? { link: it.link } : {}),
        ...(it.landsOn ? { landsOn: it.landsOn as LandsOn } : {}),
        ...(it.decisionIds ? { decisionIds: [...it.decisionIds] } : {}),
      })),
      leftOut: i.leftOut.map((l) => ({ text: l.text, why: l.why })),
      questionIds,
    };
    const plans = d.todos.plans;
    while (plans.length >= 10) {
      const gone = plans.findIndex((p) => p.status !== "waiting");
      if (gone < 0) throw new LeadRefusal("TODOS_FULL", "Too many plans are waiting for the user.");
      plans.splice(gone, 1);
    }
    plans.push(plan);
    return {
      planId: plan.id,
      whatOkDoes: PLAN_OK_FACT,
      keepGoing: d.todos.keepGoing,
      ...(added.length > 0
        ? { addedQuestionIds: added, addedQuestions: "These open questions are about the same messages, or this plan names no message, so they are on its card too and hold its items until they are answered." }
        : {}),
      ...(waiting.length > 0
        ? { replacedPlanIds: waiting.map((p) => p.id), replaced: `This plan replaced the plan that was waiting for the user (${waiting.length}); only this one is open now.` }
        : {}),
    };
  });
}

export function getPlan(ctx: LeadCtx, actor: Actor, input: { planId: string }): Result {
  requireUser(actor, "read a plan");
  const plan = ctx.read().todos.plans.find((p) => p.id === input.planId);
  if (!plan) throw new LeadRefusal("PLAN_NOT_WAITING", "There is no such plan.");
  return { plan };
}

type PlanAnswer = { questionId: string; needsYouId?: string | undefined; optionId?: string | undefined; text?: string | undefined };

export async function confirmPlan(
  ctx: LeadCtx,
  actor: Actor,
  input: { planId: string; answers?: readonly PlanAnswer[] | undefined },
): Promise<Result> {
  requireUser(actor, "confirm a plan");
  const before = ctx.read();
  requireLeadOpen(before);
  const waiting = before.todos.plans.find((p) => p.id === input.planId);
  if (!waiting || waiting.status !== "waiting") throw new LeadRefusal("PLAN_NOT_WAITING", "That plan is no longer waiting.");
  if (openTodoItems(before).length + waiting.items.length > MAX_OPEN_TODOS) {
    throw new LeadRefusal("TODOS_FULL", "The to-do list is full. Drop or finish items first.");
  }
  assertTaskRoom(before, waiting.items.length);
  // Before the plan's questions are answered, so a plan that cannot land records nothing.
  refuseTakenLinks(before, waiting.items.map((it) => it.link), undefined, true);

  const rows = waiting.questionIds
    .map((id) => before.needsYou.find((n) => n.id === id))
    .filter((n): n is LeadNeedsYou => n !== undefined && n.kind === "lead_question" && n.resolvedAt === undefined && n.ask !== undefined);
  const answers = input.answers ?? [];
  const forRow = (row: LeadNeedsYou) =>
    answers.filter((a) => (a.needsYouId ?? row.id) === row.id && row.ask!.questions.some((q) => q.id === a.questionId));
  // A card is answered only when every question on it has an answer; any other stays open
  // untouched, because an unanswered question is never an answer.
  const answeredRows = rows.filter((row) => row.ask!.questions.every((q) => forRow(row).some((a) => a.questionId === q.id)));
  const openRows = rows.filter((row) => !answeredRows.includes(row));
  const partialRows = openRows.filter((row) => forRow(row).length > 0);

  // Git reads stay outside the store lock.
  const branches = await localBranches(ctx);
  const fallback = await defaultBase(ctx, branches).catch(() => null);
  // A branch another item's agent will create is a valid base before it exists.
  const planned = [
    ...claimedNewBranches(before),
    ...waiting.items.flatMap((it) => (it.landsOn && "newBranch" in it.landsOn ? [it.landsOn.newBranch.name] : [])),
  ];
  const named = new Set<string>();
  for (const item of waiting.items) {
    const nb = item.landsOn && "newBranch" in item.landsOn ? item.landsOn.newBranch : undefined;
    if (nb) {
      const lower = nb.name.toLowerCase();
      const related = (other: string): boolean => other === lower || other.startsWith(`${lower}/`) || lower.startsWith(`${other}/`);
      const taken =
        [...named].some(related) ||
        claimedNewBranches(before).some((n) => related(n.toLowerCase())) ||
        branches.some((b) => related(b.toLowerCase()));
      if (taken) throw new LeadRefusal("BRANCH_EXISTS", `The branch ${nb.name} already exists or belongs to another task. Ask the user for another name.`);
      named.add(lower);
      const from = nb.from ?? fallback;
      if (from !== null && from !== undefined && from.toLowerCase() === lower) {
        throw new LeadRefusal("INVALID_ARGUMENT", `${nb.name} cannot start from itself. Ask the user which existing branch to start from.`);
      }
      if (from === null || from === undefined || !(branches.includes(from) || planned.includes(from))) {
        throw new LeadRefusal("BASE_NOT_FOUND", `There is no local branch ${from ?? "to start from"} for ${nb.name}.`);
      }
    }
    const base = item.landsOn && "base" in item.landsOn ? item.landsOn.base : undefined;
    if (base && !branches.includes(base.branch) && !planned.includes(base.branch)) {
      throw new LeadRefusal("BASE_NOT_FOUND", `There is no local branch ${base.branch}.`);
    }
  }

  for (const row of answeredRows) {
    const mine = forRow(row).map(({ needsYouId: _card, ...a }) => a);
    await answerLeadQuestion(ctx, actor, { needsYouId: row.id, answers: mine });
  }

  const out = await ctx.mutate(
    (d) => {
      requireLeadOpen(d);
      const plan = d.todos.plans.find((p) => p.id === input.planId);
      if (!plan || plan.status !== "waiting") throw new LeadRefusal("PLAN_NOT_WAITING", "That plan is no longer waiting.");
      // An issue can land on the list between the proposal and this OK.
      refuseTakenLinks(d, plan.items.map((it) => it.link), undefined, true);
      const at = ctx.now();
      const ids: string[] = [];
      const writerFacts: string[] = [];
      const fromFile = plan.source.kind === "file" ? plan.source.path : undefined;
      plan.items.forEach((item, idx) => {
        const taskId = randomUUID();
        const okId = recordPlanOk(d, at, renderOkText(item), taskId);
        const nb = item.landsOn && "newBranch" in item.landsOn ? item.landsOn.newBranch : undefined;
        const lb = item.landsOn && "base" in item.landsOn ? item.landsOn.base : undefined;
        let base: LeadTaskBase | undefined;
        if (nb) {
          base = { branch: nb.from ?? fallback!, by: "lead", at };
        } else if (lb) {
          base = { branch: lb.branch, by: "lead", at, quote: lb.quote.slice(0, 500), sourceMessageId: lb.userMessageId };
        } else if (fallback !== null) {
          base = { branch: fallback, by: "default", at };
        }
        const writerFact = base ? liveWriterFact(d, base.branch) : undefined;
        if (writerFact !== undefined && !writerFacts.includes(writerFact)) writerFacts.push(writerFact);
        const sources = new Set(item.goals.map((g) => g.userMessageId).filter((x): x is string => x !== undefined));
        let whyMessageId: string | undefined;
        if (item.why && plan.source.kind === "chat") {
          whyMessageId = plan.source.userMessageIds.find((id) => {
            const m = d.userMessages.find((x) => x.id === id);
            return m !== undefined && authorizes(m) && quoteIn(item.why!, m.text);
          });
        }
        const task = newDraft(d, at, {
          title: item.title,
          short: item.short,
          firstMessageId: okId,
          // A quote the bridge can find in the user's own message is theirs; only the rest is taken to be the issue's.
          goals: makeGoals(
            at,
            item.goals.map((stored) => {
              const g: GoalIn = { ...stored, stop: stored.stop?.kind };
              if (plan.source.kind !== "tracker") return g;
              const m = g.userMessageId === undefined ? undefined : d.userMessages.find((x) => x.id === g.userMessageId);
              return m && authorizes(m) && quoteIn(g.quote, m.text) ? g : { ...g, fromIssue: true as const };
            }),
            okId,
          ),
          afterTaskIds: item.after.map((n) => ids[n - 1]).filter((x): x is string => x !== undefined),
          base,
          todos: {
            source: "user",
            ...(fromFile ? { fromFile } : {}),
            ...(item.link ? { link: item.link } : {}),
            ...(item.why ? { why: item.why } : {}),
            ...(whyMessageId ? { whyQuoted: true, whyMessageId } : {}),
            confirmed: { at, by: "plan", planId: plan.id, okMessageId: okId },
            handPlaced: false,
            ...(item.orderNote ? { orderNote: item.orderNote } : {}),
            changes: [],
          },
        });
        task.id = taskId;
        if (nb) task.newBranch = { name: nb.name, at };
        note(task, at, "lead", "added", `Planned item ${idx + 1}`, { reason: item.why });
        note(task, at, "user_panel", "confirmed", "Confirmed with the plan");
        for (const mid of sources) {
          const m = d.userMessages.find((x) => x.id === mid);
          // The user may have put it on another task while the plan waited.
          if (m && !heldByOwnerElsewhere(d, m, taskId)) citeMessage(d, m, taskId);
        }
        adoptDecisions(d, taskId, [...sources], item.decisionIds);
        ids.push(taskId);
      });

      // An answer belongs to the item its question names; one that names none stays on the chat.
      for (const row of answeredRows) {
        const live = d.needsYou.find((n) => n.id === row.id);
        for (const mid of live?.ask?.answerMessageIds ?? []) {
          const m = d.userMessages.find((x) => x.id === mid);
          if (!m || m.taskId !== null) continue;
          const named = plan.items
            .map((item, idx) => ({ item, idx }))
            .filter(({ item, idx }) => namesItem(m.answerTo?.question ?? "", item, idx + 1));
          if (named.length === 1) {
            m.taskId = ids[named[0]!.idx]!;
            m.binding = "explicit";
          }
        }
      }

      plan.status = "confirmed";
      plan.confirmedAt = at;
      plan.taskIds = ids;
      if (plan.source.kind === "file") {
        d.todos.imports.push({ path: plan.source.path, at, planId: plan.id });
      }
      for (const item of plan.items) if (item.link) d.todos.imports.push({ url: item.link.url, at, planId: plan.id });
      d.todos.imports = keepRecentImports(d.todos.imports);
      for (const l of plan.leftOut) d.todos.leftOut.push({ id: randomUUID(), text: l.text, why: l.why, planId: plan.id, at });
      if (d.todos.leftOut.length > 50) d.todos.leftOut.splice(0, d.todos.leftOut.length - 50);
      return { ids, firstTitle: plan.items[0]!.title, writerFacts };
    },
    { durable: true },
  );

  const [first, ...rest] = out.ids as [string, ...string[]];
  ctx.event("plan_confirmed", { t: out.firstTitle, n: out.ids.length }, [first, ...rest]);
  // The OK starts item 1 only when no open question is about it: a card naming another item
  // leaves item 1 free, a card about the whole plan (no item) holds all of it.
  const firstWaits = openRows.some((row) => row.ask!.itemIndex === undefined || row.ask!.itemIndex === 0);
  let started: string | undefined;
  if (!firstWaits) {
    try {
      await startTaskAs(ctx, actor, first, { kind: "user" });
      started = first;
    } catch (err) {
      if (!(err instanceof LeadRefusal)) throw err;
    }
  }
  return {
    taskIds: out.ids,
    ...(started ? { started } : {}),
    ...(out.writerFacts.length > 0 ? { note: out.writerFacts.join(" ") } : {}),
    ...(partialRows.length > 0
      ? { partialAnswersNotRecorded: partialRows.map((row) => row.id) }
      : {}),
    ...(openRows.length > 0
      ? {
          openQuestions: openRows.map((row) => ({
            needsYouId: row.id,
            questions: row.ask!.questions.map((q) => q.text),
            ...(row.ask!.itemIndex !== undefined ? { aboutItem: row.ask!.itemIndex } : {}),
          })),
          ...(firstWaits ? { notStarted: "Item 1 was not started: a question that is still open is about it." } : {}),
        }
      : {}),
  };
}

// ---------------------------------------------------------------------------
// update_todos
// ---------------------------------------------------------------------------

interface Citation {
  message: UserMessage;
  quote: string;
}

function resolveCitation(d: LeadStoreState, i: ToolInput<"update_todos">): Citation | undefined {
  if (i.userMessageId === undefined) return undefined;
  if (i.quote === undefined) throw new LeadRefusal("INVALID_ARGUMENT", "Pass the quote of the words that asked, with userMessageId.");
  const m = messageById(d, i.userMessageId);
  if (!authorizes(m)) {
    throw new LeadRefusal("MESSAGE_NOT_ASKING", "Only the user's own message, typed in the chat or given as an answer to your question, can ask for a to-do change.");
  }
  if (!quoteIn(i.quote, m.text)) throw new LeadRefusal("QUOTE_NOT_FOUND", "The quote is not a verbatim part of that message.");
  return { message: m, quote: i.quote };
}

/** A message asks for a change to a confirmed item only if it came after the owner confirmed it. */
function citeFor(cite: Citation | undefined, t: LeadTask): Citation | undefined {
  if (!cite) return undefined;
  const confirmedAt = t.todos?.confirmed?.at;
  if (confirmedAt !== undefined && cite.message.at <= confirmedAt) {
    throw new LeadRefusal("MESSAGE_NOT_ASKING", "That message is older than the user's OK for this item. Cite a newer one.");
  }
  return cite;
}

const guarded = (t: LeadTask): boolean => t.todos?.confirmed !== undefined || t.todos?.source === "user";

interface ScopeGoal {
  title: string;
  ref?: string | undefined;
  text: string;
  proof: ProofSpec;
  expects: string;
  needsEvidence?: true | undefined;
  fromIssue?: true | undefined;
  stop?: { kind: LeadStopKind } | undefined;
}

interface ScopeResult {
  title?: string;
  short?: string;
  goals?: ScopeGoal[];
  link?: TodoLink;
  drop?: { why: string };
}

const goalInOf = (g: ScopeGoal): GoalIn => ({
  title: g.title,
  quote: g.text,
  proof: g.proof,
  expects: g.expects,
  needsEvidence: g.needsEvidence,
  fromIssue: g.fromIssue,
  stop: g.stop?.kind,
});

/** Any newer chat line would otherwise do: the owner's words must name the item, or be bound to it. */
function askedAbout(d: LeadStoreState, c: Citation, t: LeadTask): boolean {
  return boundTo(c.message, t) || namesItemNow(d, c.message, c.quote, t);
}

function ownerVerbatim(cite: Citation | undefined, goals: readonly GoalIn[]): boolean {
  if (!cite) return false;
  return goals.every((g) => quoteIn(g.quote, cite.message.text));
}

function applyScope(t: LeadTask, at: number, scope: ScopeResult, sourceMessageId: string): void {
  if (scope.title) t.title = scope.title;
  if (scope.short) t.short = scope.short;
  if (scope.goals) t.goals = makeGoals(at, scope.goals.map(goalInOf), sourceMessageId);
  if (scope.link && t.todos) t.todos.link = scope.link;
}

function propose(t: LeadTask, at: number, scope: ScopeResult, kind: TodosChange["kind"], why: string): string {
  const meta = t.todos!;
  const id = note(t, at, "lead", kind, `Proposed a change to ${t.title}`, { reason: why });
  meta.pending = { ...scope };
  meta.needsOk = { at, reason: why.slice(0, 120), changeId: id };
  return id;
}

export async function updateTodos(ctx: LeadCtx, actor: Actor, i: ToolInput<"update_todos">): Promise<Result> {
  leadOnly(actor, "changes the to-do list");
  requireLeadOpen(ctx.read());

  const roots = rootsOf(ctx);
  const files = new Map<string, { path: string; text: string }>();
  for (const op of i.changes) {
    if ((op.op === "change_scope" || op.op === "add") && op.fromFile !== undefined && !files.has(importKey(op.fromFile))) {
      files.set(importKey(op.fromFile), await readWhole(roots, op.fromFile));
    }
  }

  const out = await ctx.mutate(
    (d) => {
      requireLeadOpen(d);
      const at = ctx.now();
      const cite = resolveCitation(d, i);
      const changeIds: string[] = [];
      const proposed = new Set<string>();
      const stopNotes: string[] = [];
      // False when a user stop goes and the cited words are older than it: the change then waits for the user's OK.
      const stopsCovered = (old: readonly LeadGoal[], ...next: (readonly GoalIn[])[]): boolean => {
        const lost = lostStops(old, next);
        if (lost !== undefined) stopNotes.push(lost.note);
        return coversLostStop(lost, cite?.message.at ?? 0);
      };
      let applied = 0;

      const record = (t: LeadTask, actorOf: TodosChange["actor"], kind: TodosChange["kind"], detail: string, why: string | undefined, c?: Citation) => {
        const id = note(t, at, actorOf, kind, detail, {
          reason: actorOf === "lead" ? why : undefined,
          userMessageId: actorOf === "user_chat" ? c?.message.id : undefined,
        });
        changeIds.push(id);
        applied++;
      };
      const fileFor = (path: string | undefined) => (path === undefined ? undefined : files.get(importKey(path)));

      const scopeFor = (
        t: LeadTask | undefined,
        goals: readonly GoalIn[] | undefined,
        fileText: { path: string; text: string } | undefined,
        c: Citation | undefined,
        linked: boolean,
      ): { scope: ScopeResult; verbatim: boolean } => {
        const body: ItemBody = {
          title: "",
          short: "",
          goals: goals ?? (t?.goals.map((g) => ({ title: g.title, quote: g.quote, proof: g.proof, expects: g.expects })) ?? []),
        };
        checkBody(d, body);
        for (const g of goals ?? []) {
          if (fileText) {
            if (!quoteIn(g.quote, fileText.text)) {
              throw new LeadRefusal("QUOTE_NOT_IN_FILE", `The quote for "${g.title}" is not in ${fileText.path}.`);
            }
          } else if (g.userMessageId !== undefined) {
            const m = messageById(d, g.userMessageId);
            if (!authorizes(m) || !quoteIn(g.quote, m.text)) {
              throw new LeadRefusal("QUOTE_NOT_FOUND", `The quote for "${g.title}" is not a verbatim part of the user's own message.`);
            }
          }
        }
        // On a linked item, a quote found in neither the file nor the user's words is taken to be the issue's.
        const checked = (g: GoalIn): boolean => fileText !== undefined || g.userMessageId !== undefined || (c !== undefined && quoteIn(g.quote, c.message.text));
        const scope: ScopeResult = {
          ...(goals
            ? {
                goals: goals.map((g) => ({
                  title: g.title,
                  text: g.quote,
                  proof: g.proof,
                  expects: g.expects,
                  ...(g.needsEvidence ? { needsEvidence: true as const } : {}),
                  ...(linked && !checked(g) ? { fromIssue: true as const } : {}),
                  ...storedStop(g.stop),
                })),
              }
            : {}),
        };
        return { scope, verbatim: !fileText && ownerVerbatim(c, goals ?? []) };
      };

      for (const op of i.changes) {
        switch (op.op) {
          case "move": {
            const t = todosDraft(d, op.taskId);
            const c = citeFor(cite, t);
            if (t.todos!.handPlaced && !c) {
              throw new LeadRefusal("HAND_PLACED", "The user placed this item. Move it only when they ask, and cite their message.");
            }
            const pos = placeAt(d, t.id, op.toPosition);
            if (c) t.todos!.handPlaced = true;
            record(t, c ? "user_chat" : "lead", "moved", `Moved to #${pos}`, op.why, c);
            break;
          }
          case "add_dep":
          case "remove_dep": {
            const t = todosDraft(d, op.taskId);
            if (op.op === "add_dep") {
              checkDependency(d, t.id, op.afterTaskId);
              if (t.afterTaskIds.includes(op.afterTaskId)) break;
              if (t.afterTaskIds.length >= MAX_TASK_DEPS) throw new LeadRefusal("BAD_DEPENDENCY", "An item can wait on at most ten others.");
              t.afterTaskIds.push(op.afterTaskId);
              record(t, "lead", "dep_added", `Now waits on ${d.tasks.find((x) => x.id === op.afterTaskId)?.title ?? "another item"}`, op.why);
            } else {
              if (!t.afterTaskIds.includes(op.afterTaskId)) throw new LeadRefusal("BAD_DEPENDENCY", "The item does not wait on that task.");
              t.afterTaskIds = t.afterTaskIds.filter((x) => x !== op.afterTaskId);
              record(t, "lead", "dep_removed", "No longer waits on it", op.why);
            }
            break;
          }
          case "reword": {
            const t = todosDraft(d, op.taskId);
            if (op.title === undefined && op.short === undefined) throw new LeadRefusal("INVALID_ARGUMENT", "Pass a title or a short title.");
            if (op.title !== undefined) t.title = op.title;
            if (op.short !== undefined) t.short = op.short;
            record(t, "lead", "reworded", `Reworded to ${t.title}`, op.why);
            break;
          }
          case "change_scope": {
            const t = todosDraft(d, op.taskId);
            if (op.goals === undefined) throw new LeadRefusal("INVALID_ARGUMENT", "Pass goals.");
            const c = citeFor(cite, t);
            const fileText = fileFor(op.fromFile);
            const covered = stopsCovered(t.goals, op.goals);
            const { scope, verbatim } = scopeFor(t, op.goals, fileText, c, (op.link ?? t.todos!.link) !== undefined);
            if (op.link) {
              refuseTakenLinks(d, [op.link], t.id);
              scope.link = op.link;
            }
            if (fileText) t.todos!.fromFile = fileText.path;
            const asked = c !== undefined && askedAbout(d, c, t) ? c : undefined;
            if (!guarded(t) || (asked && verbatim && covered)) {
              applyScope(t, at, scope, asked?.message.id ?? t.firstMessageId);
              record(t, asked ? "user_chat" : "lead", "reworded", `Changed the scope of ${t.title}`, op.why, asked);
            } else {
              changeIds.push(propose(t, at, scope, "scope_proposed", op.why));
              proposed.add(t.id);
            }
            break;
          }
          case "drop": {
            const t = todosDraft(d, op.taskId);
            const c = citeFor(cite, t);
            const asked = c !== undefined && askedAbout(d, c, t);
            if (!guarded(t) || asked) {
              const leadSuggested = isSuggestion(t) ? (t.todos!.why ?? t.title) : undefined;
              dropItem(d, t, at, {
                actor: asked ? "user_chat" : "lead",
                kind: "dropped",
                by: asked ? "user" : "bridge",
                userMessageId: asked ? c.message.id : undefined,
                reason: op.why,
                leadSuggested,
              });
              changeIds.push(t.todos!.changes.at(-1)!.id);
              applied++;
            } else {
              changeIds.push(propose(t, at, { drop: { why: op.why.slice(0, 120) } }, "drop_proposed", op.why));
              proposed.add(t.id);
            }
            break;
          }
          case "split": {
            const t = todosDraft(d, op.taskId);
            const c = citeFor(cite, t);
            for (const b of op.into) checkBody(d, b);
            const covered = stopsCovered(t.goals, ...op.into.map((b) => b.goals));
            const parts = op.into.map((b) => scopeFor(undefined, b.goals, undefined, c, t.todos!.link !== undefined));
            const asked = c !== undefined && askedAbout(d, c, t) ? c : undefined;
            if (!guarded(t) || (asked && covered && parts.every((p) => p.verbatim))) {
              const at0 = placedItems(d).findIndex((x) => x.id === t.id);
              const [head, ...tail] = op.into;
              const from = asked?.message.id ?? t.firstMessageId;
              applyScope(t, at, { title: head!.title, short: head!.short, ...parts[0]!.scope }, from);
              const made = tail.map((b, k) => {
                const n = newDraft(d, at, {
                  title: b.title,
                  short: b.short,
                  firstMessageId: t.firstMessageId,
                  goals: makeGoals(at, parts[k + 1]!.scope.goals!.map(goalInOf), from),
                  afterTaskIds: t.afterTaskIds,
                  // A part keeps the source of its whole: a part of an item the owner has not OK'd
                  // still needs their OK, and is placed in the to-do list beside it.
                  todos: {
                    source: t.todos!.source,
                    ...(t.todos!.foundInTaskId ? { foundInTaskId: t.todos!.foundInTaskId } : {}),
                    ...(t.todos!.fromFile ? { fromFile: t.todos!.fromFile } : {}),
                    ...(t.todos!.link ? { link: t.todos!.link } : {}),
                    ...(t.todos!.confirmed ? { confirmed: { ...t.todos!.confirmed } } : {}),
                    handPlaced: false,
                    changes: [],
                  },
                  base: t.base,
                });
                if (at0 >= 0) placeAt(d, n.id, at0 + 2 + k);
                return n;
              });
              record(t, asked ? "user_chat" : "lead", "reworded", `Split into ${op.into.length} items`, op.why, asked);
              for (const n of made) note(n, at, asked ? "user_chat" : "lead", "added", `Split from ${t.title}`, { userMessageId: asked?.message.id });
            } else {
              // The remaining parts wait as suggestions; the first part waits as a change to this item.
              const [head, ...tail] = op.into;
              const room = MAX_LEAD_SUGGESTIONS - waitingSuggestions(d).length;
              if (tail.length > room) throw new LeadRefusal("SUGGESTIONS_FULL", "Too many suggestions are waiting for the user.");
              const id = propose(t, at, { title: head!.title, short: head!.short, ...parts[0]!.scope }, "split_proposed", op.why);
              changeIds.push(id);
              proposed.add(t.id);
              tail.forEach((b) => {
                const n = suggestionDraft(d, at, {
                  title: b.title,
                  short: b.short,
                  why: `Split from ${t.title}`,
                  goals: b.goals.map((g) => ({ title: g.title, text: g.quote, stop: g.stop })),
                  after: [...t.afterTaskIds],
                  foundInTaskId: undefined,
                });
                changeIds.push(n.todos!.changes.at(-1)!.id);
                proposed.add(n.id);
              });
            }
            break;
          }
          case "merge": {
            const tasks = op.taskIds.map((id) => todosDraft(d, id));
            const lead = tasks[0]!;
            const c = cite;
            if (c) for (const t of tasks) citeFor(c, t);
            checkBody(d, op.into);
            const covered = stopsCovered(tasks.flatMap((t) => t.goals), op.into.goals);
            const part = scopeFor(undefined, op.into.goals, undefined, c, lead.todos!.link !== undefined);
            const askedOf = (t: LeadTask): boolean => c !== undefined && askedAbout(d, c, t);
            const asked = tasks.some(askedOf) ? c : undefined;
            if (!tasks.some(guarded) || (asked && covered && part.verbatim && tasks.every((t) => !guarded(t) || askedOf(t)))) {
              applyScope(lead, at, { title: op.into.title, short: op.into.short, ...part.scope }, asked?.message.id ?? lead.firstMessageId);
              const gone = new Set(tasks.slice(1).map((t) => t.id));
              for (const other of d.tasks) {
                if (!gone.has(other.id) && other.afterTaskIds.some((x) => gone.has(x))) {
                  other.afterTaskIds = [...new Set(other.afterTaskIds.map((x) => (gone.has(x) ? lead.id : x)))].filter((x) => x !== other.id);
                }
              }
              for (const t of tasks.slice(1)) {
                const mine = askedOf(t);
                dropItem(d, t, at, {
                  actor: mine ? "user_chat" : "lead",
                  kind: "dropped",
                  by: mine ? "user" : "bridge",
                  userMessageId: mine ? c?.message.id : undefined,
                  reason: `Merged into ${lead.title}`,
                });
              }
              record(lead, asked ? "user_chat" : "lead", "reworded", `Merged ${tasks.length} items`, op.why, asked);
            } else {
              changeIds.push(propose(lead, at, { title: op.into.title, short: op.into.short, ...part.scope }, "merge_proposed", op.why));
              proposed.add(lead.id);
              for (const t of tasks.slice(1)) {
                changeIds.push(propose(t, at, { drop: { why: `Merged into ${op.into.title}`.slice(0, 120) } }, "merge_proposed", op.why));
                proposed.add(t.id);
              }
            }
            break;
          }
          case "add": {
            if (!cite) throw new LeadRefusal("NOT_ASKED", "Add an item only when the user asks, and cite their message.");
            if (openTodoItems(d).length >= MAX_OPEN_TODOS) throw new LeadRefusal("TODOS_FULL", "The to-do list is full.");
            checkBody(d, op);
            const fileText = fileFor(op.fromFile);
            for (const g of op.goals) {
              const ok = fileText ? quoteIn(g.quote, fileText.text) : quoteIn(g.quote, cite.message.text);
              if (!ok) {
                throw new LeadRefusal(
                  fileText ? "QUOTE_NOT_IN_FILE" : "QUOTE_NOT_FOUND",
                  `The quote for "${g.title}" is not a verbatim part of ${fileText ? fileText.path : "the user's message"}.`,
                );
              }
            }
            for (const dep of op.after ?? []) if (!d.tasks.some((x) => x.id === dep)) throw new LeadRefusal("BAD_DEPENDENCY", `There is no task ${dep}.`);
            if (op.foundInTaskId !== undefined && !d.tasks.some((x) => x.id === op.foundInTaskId)) {
              throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${op.foundInTaskId}.`);
            }
            refuseTakenLinks(d, [op.link]);
            const n = newDraft(d, at, {
              title: op.title,
              short: op.short,
              firstMessageId: cite.message.id,
              goals: makeGoals(at, op.goals, cite.message.id),
              afterTaskIds: [...new Set(op.after ?? [])],
              todos: {
                source: op.foundInTaskId ? "agent" : "lead",
                ...(fileText ? { fromFile: fileText.path } : {}),
                ...(op.link ? { link: op.link } : {}),
                ...(op.foundInTaskId ? { foundInTaskId: op.foundInTaskId } : {}),
                why: op.why,
                handPlaced: false,
                changes: [],
              },
            });
            record(n, "user_chat", "added", `Added ${n.title}`, op.why, cite);
            break;
          }
          case "suggest": {
            if (waitingSuggestions(d).length >= MAX_LEAD_SUGGESTIONS) {
              throw new LeadRefusal("SUGGESTIONS_FULL", "Three suggestions are already waiting for the user.");
            }
            if (openTodoItems(d).length >= MAX_OPEN_TODOS) throw new LeadRefusal("TODOS_FULL", "The to-do list is full.");
            if (dismissedTitles(d).has(op.title.trim().toLowerCase())) {
              throw new LeadRefusal("INVALID_ARGUMENT", "The user dismissed that suggestion. Do not suggest it again.");
            }
            for (const dep of op.after ?? []) checkDependency(d, "", dep);
            if (op.foundInTaskId !== undefined && !d.tasks.some((x) => x.id === op.foundInTaskId)) {
              throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${op.foundInTaskId}.`);
            }
            const n = suggestionDraft(d, at, op);
            changeIds.push(n.todos!.changes.at(-1)!.id);
            applied++;
            break;
          }
        }
      }

      if (i.finishedTaskId !== undefined && d.todos.replanPending?.taskId === i.finishedTaskId) delete d.todos.replanPending;

      let nextUp: TodosChangeSet["nextUp"] = "none";
      if (i.nextUpTaskId !== undefined) {
        const t = d.tasks.find((x) => x.id === i.nextUpTaskId && x.closedAt === undefined);
        if (!t || t.state !== "draft" || !t.todos) throw new LeadRefusal("TASK_NOT_DRAFT", "That item is not waiting in the to-do list.");
        if (t.todos.confirmed === undefined) throw new LeadRefusal("NOT_CONFIRMED", "The user has not confirmed that item.");
        if (t.todos.needsOk) throw new LeadRefusal("NEEDS_OK", "A change to that item waits for the user's OK.");
        if (!itemReady(d, t)) throw new LeadRefusal("INVALID_ARGUMENT", "That item still waits on another one.");
        nextUp = d.todos.keepGoing ? "started" : "offered";
      }

      const set: TodosChangeSet = {
        id: randomUUID(),
        at,
        ...(i.finishedTaskId ? { finishedTaskId: i.finishedTaskId } : {}),
        changeIds: changeIds.slice(0, 20),
        ...(i.nextUpTaskId ? { nextUpTaskId: i.nextUpTaskId } : {}),
        nextUp,
      };
      d.todos.changeSets.push(set);
      if (d.todos.changeSets.length > MAX_CHANGE_SETS) d.todos.changeSets.splice(0, d.todos.changeSets.length - MAX_CHANGE_SETS);
      return { changeSetId: set.id, applied, proposed: [...proposed], nextUp, stopNotes };
    },
    { durable: true },
  );

  let started: string | undefined;
  if (out.nextUp === "started") {
    await assignSlots(ctx);
    const t = ctx.read().tasks.find((x) => x.id === i.nextUpTaskId);
    if (t && t.state !== "draft") started = t.id;
  } else if (i.finishedTaskId !== undefined) {
    await assignSlots(ctx);
  }
  return { changeSetId: out.changeSetId, applied: out.applied, proposed: out.proposed, ...(started ? { started } : {}), ...(out.stopNotes.length > 0 ? { note: out.stopNotes.join(" ") } : {}) };
}

function waitingSuggestions(d: LeadStoreState): LeadTask[] {
  return openTodoItems(d).filter(isSuggestion);
}

function dismissedTitles(d: LeadStoreState): Set<string> {
  return new Set(
    d.tasks
      .filter((t) => t.todos?.dropped?.leadSuggested !== undefined)
      .sort((a, b) => (b.todos!.dropped!.at ?? 0) - (a.todos!.dropped!.at ?? 0))
      .slice(0, DISMISSED_WINDOW)
      .map((t) => t.title.trim().toLowerCase()),
  );
}

function suggestionDraft(
  d: LeadStoreState,
  at: number,
  s: {
    title: string;
    short: string;
    why: string;
    goals: readonly { title: string; text: string; stop?: LeadStopKind | undefined }[];
    after?: readonly string[] | undefined;
    foundInTaskId?: string | undefined;
  },
): LeadTask {
  // No owner words stand behind a suggestion; confirming it records the text the owner saw.
  const first = randomUUID();
  const n = newDraft(d, at, {
    title: s.title,
    short: s.short,
    firstMessageId: first,
    goals: makeGoals(at, s.goals.map((g) => ({ title: g.title, quote: g.text, proof: { kind: "report" }, expects: GOAL_EXPECTS_DEFAULT, stop: g.stop })), first),
    afterTaskIds: [...new Set(s.after ?? [])],
    todos: {
      source: s.foundInTaskId ? "agent" : "lead",
      ...(s.foundInTaskId ? { foundInTaskId: s.foundInTaskId } : {}),
      why: s.why.slice(0, 200),
      suggested: { at },
      handPlaced: false,
      changes: [],
    },
  });
  note(n, at, "lead", "suggested", `Suggested ${n.title}`, { reason: s.why });
  return n;
}

// ---------------------------------------------------------------------------
// start_items
// ---------------------------------------------------------------------------

export async function startItems(ctx: LeadCtx, actor: Actor, i: ToolInput<"start_items">): Promise<Result> {
  leadOnly(actor, "starts to-do items");
  const s = ctx.read();
  requireLeadOpen(s);
  const m = messageById(s, i.userMessageId);
  if (!authorizes(m) || !quoteIn(i.quote, m.text)) {
    throw new LeadRefusal("MESSAGE_NOT_ASKING", "Start items only when the user's own message asks for it, typed in the chat or given as an answer to your question, and quote their words.");
  }
  for (const id of new Set(i.taskIds)) {
    const t = findTask(s, id);
    if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", `${t.title} has already started.`);
    const b = t.todos;
    if (!b || b.confirmed === undefined) throw new LeadRefusal("NOT_CONFIRMED", `The user has not confirmed ${t.title}.`);
    if (b.needsOk) throw new LeadRefusal("NEEDS_OK", `A change to ${t.title} waits for the user's OK.`);
    if (m.at <= b.confirmed.at) throw new LeadRefusal("MESSAGE_NOT_ASKING", "That message is older than the user's OK for this item.");
    if (!boundTo(m, t) && !namesItemNow(s, m, i.quote, t)) {
      throw new LeadRefusal("MESSAGE_NOT_ASKING", `That message does not name ${t.title}. Quote the words that do.`);
    }
  }
  const started: { taskId: string; state: string }[] = [];
  for (const id of new Set(i.taskIds)) {
    await startTaskAs(ctx, actor, id, { kind: "message", userMessageId: m.id });
    started.push({ taskId: id, state: findTask(ctx.read(), id).state });
  }
  return { started };
}

// ---------------------------------------------------------------------------
// Owner actions
// ---------------------------------------------------------------------------

export async function todoMove(ctx: LeadCtx, actor: Actor, i: { taskId: string; toPosition: number }): Promise<Result> {
  requireUser(actor, "move a to-do item");
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const t = todosDraft(d, i.taskId);
    const n = placeAt(d, t.id, i.toPosition);
    t.todos!.handPlaced = true;
    note(t, ctx.now(), "user_panel", "moved", `Moved to #${n}`);
    return { title: t.title, n };
  });
  ctx.event("todo_user_moved", { t: out.title, n: out.n }, [i.taskId]);
  return { position: out.n };
}

export async function todoDrop(ctx: LeadCtx, actor: Actor, i: { taskId: string }): Promise<Result> {
  requireUser(actor, "drop a to-do item");
  const out = await ctx.mutate((d) => {
    const t = todosDraft(d, i.taskId);
    const leadSuggested = isSuggestion(t) ? (t.todos!.why ?? t.title) : undefined;
    dropItem(d, t, ctx.now(), { actor: "user_panel", kind: "dropped", by: "user", leadSuggested });
    return { title: t.title };
  });
  ctx.event("todo_user_dropped", { t: out.title }, [i.taskId]);
  await assignSlots(ctx);
  return {};
}

export async function todoOk(ctx: LeadCtx, actor: Actor, i: { taskId: string; digest?: string }): Promise<Result> {
  requireUser(actor, "OK a to-do item");
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const t = todosDraft(d, i.taskId);
    if (i.digest !== undefined && i.digest !== draftDigest(t)) {
      throw new LeadRefusal("DRAFT_CHANGED", "This changed since you looked. Review it again.");
    }
    const b = t.todos!;
    const at = ctx.now();
    if (isSuggestion(t)) throw new LeadRefusal("INVALID_ARGUMENT", "Use Add on a suggestion.");
    if (b.pending?.drop) {
      dropItem(d, t, at, { actor: "user_panel", kind: "dropped", by: "user", reason: b.pending.drop.why });
      return { title: t.title, dropped: true };
    }
    if (b.confirmed !== undefined && !b.needsOk) throw new LeadRefusal("INVALID_ARGUMENT", "There is nothing waiting for an OK on this item.");
    if (b.pending) {
      const p = b.pending;
      if (p.link) refuseTakenLinks(d, [p.link], t.id, true);
      if (p.title) t.title = p.title;
      if (p.short) t.short = p.short;
      if (p.goals) t.goals = makeGoals(at, p.goals.map(goalInOf), t.firstMessageId);
      if (p.link) b.link = p.link;
    }
    const ok = recordPlanOk(d, at, renderOkText(t), t.id);
    for (const g of t.goals) g.sourceMessageId = ok;
    delete b.pending;
    delete b.needsOk;
    b.confirmed = { at, by: "panel", okMessageId: ok };
    note(t, at, "user_panel", "ok", "OK'd in the panel");
    return { title: t.title, dropped: false };
  });
  ctx.event(out.dropped ? "todo_user_dropped" : "todo_user_ok", { t: out.title }, [i.taskId]);
  // An OK can make the item ready, so keep going may now start it.
  await assignSlots(ctx);
  return {};
}

export async function todoKeep(ctx: LeadCtx, actor: Actor, i: { taskId: string }): Promise<Result> {
  requireUser(actor, "keep a to-do item as it was");
  const title = await ctx.mutate((d) => {
    const t = todosDraft(d, i.taskId);
    if (!t.todos!.pending && !t.todos!.needsOk) throw new LeadRefusal("INVALID_ARGUMENT", "There is no proposed change to turn down.");
    delete t.todos!.pending;
    delete t.todos!.needsOk;
    note(t, ctx.now(), "user_panel", "ok", "Kept as it was");
    return t.title;
  });
  ctx.event("todo_user_kept", { t: title }, [i.taskId]);
  await assignSlots(ctx);
  return {};
}

export async function suggestionAdd(ctx: LeadCtx, actor: Actor, i: { taskId: string }): Promise<Result> {
  requireUser(actor, "add a suggestion");
  const title = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const t = todosDraft(d, i.taskId);
    if (!isSuggestion(t)) throw new LeadRefusal("INVALID_ARGUMENT", "That item is not a suggestion.");
    const at = ctx.now();
    const ok = recordPlanOk(d, at, renderOkText({ title: t.title, goals: t.goals }), t.id);
    for (const g of t.goals) g.sourceMessageId = ok;
    t.todos!.confirmed = { at, by: "suggestion", okMessageId: ok };
    note(t, at, "user_panel", "suggestion_added", "Added to the to-do list");
    return t.title;
  });
  ctx.event("suggestion_added", { t: title }, [i.taskId]);
  await assignSlots(ctx);
  return {};
}

export async function suggestionDismiss(ctx: LeadCtx, actor: Actor, i: { taskId: string }): Promise<Result> {
  requireUser(actor, "dismiss a suggestion");
  const title = await ctx.mutate((d) => {
    const t = todosDraft(d, i.taskId);
    if (!isSuggestion(t)) throw new LeadRefusal("INVALID_ARGUMENT", "That item is not a suggestion.");
    dropItem(d, t, ctx.now(), {
      actor: "user_panel",
      kind: "suggestion_dismissed",
      by: "user",
      leadSuggested: t.todos!.why ?? t.title,
    });
    return t.title;
  });
  ctx.event("suggestion_dismissed", { t: title }, [i.taskId]);
  return {};
}

export async function setKeepGoing(ctx: LeadCtx, actor: Actor, i: { on: boolean }): Promise<Result> {
  requireUser(actor, "turn keep going on or off");
  await ctx.mutate((d) => {
    requireLeadOpen(d);
    d.todos.keepGoing = i.on;
    d.todos.keepGoingAt = ctx.now();
  });
  ctx.event("keep_going", { on: i.on ? "on" : "off" }, []);
  if (i.on) await assignSlots(ctx);
  return {};
}

export async function nextUpNotNow(ctx: LeadCtx, actor: Actor, i: { changeSetId: string }): Promise<Result> {
  requireUser(actor, "decline the next item");
  const out = await ctx.mutate((d) => {
    const cs = d.todos.changeSets.find((c) => c.id === i.changeSetId);
    if (!cs?.nextUpTaskId || cs.nextUp !== "offered") throw new LeadRefusal("INVALID_ARGUMENT", "There is no offered item to decline.");
    cs.nextUp = "declined";
    const t = d.tasks.find((x) => x.id === cs.nextUpTaskId);
    return { id: cs.nextUpTaskId, title: t?.title ?? "the next item" };
  });
  ctx.event("next_up_declined", { t: out.title }, [out.id]);
  return {};
}

// ---------------------------------------------------------------------------
// Keep going
// ---------------------------------------------------------------------------

export interface KeepGoingPick {
  taskId: string;
}

/** Chooses, never starts: slot assignment starts the picks inside its own write. */
export async function keepGoingPicks(ctx: LeadCtx): Promise<KeepGoingPick[]> {
  const s = ctx.read();
  if (!s.todos.keepGoing || !s.lead || s.lead.status !== "running" || !ctx.leadAvailable()) return [];
  if (s.todos.replanPending) return [];
  return keepGoingCandidates(s).map((t) => ({ taskId: t.id }));
}

/** Runs inside the finishing task's write. Keep going holds the next item until
 *  the Lead's turn that is handed the finished-task line has ended, so the Lead
 *  can change the list first. Any end of that turn releases it (finished,
 *  stopped or failed), and a restart finds no turn to wait for. A task
 *  reopened for its ending already had its list looked at once. */
export function onTaskFinishedForTodos(d: LeadStoreState, task: LeadTask): { args: Record<string, string | number> } {
  const open = openTodoItems(d).filter((t) => t.todos?.confirmed !== undefined);
  const waited = open.filter((t) => t.afterTaskIds.includes(task.id)).map((t) => `"${t.title}"`);
  const ending = task.goals.filter((g) => g.state !== "dropped" && g.proof.kind !== "report").map((g) => g.proof.kind);
  // A Lead that is paused, closed or down takes no turn that could end the hold.
  const leadUp = d.lead?.status === "running" && !(d.lead.unavailable && d.lead.unavailable.wokenAt === undefined);
  const hold = open.length > 0 && !task.reopenedAfterDone && leadUp;
  if (hold) d.todos.replanPending = { taskId: task.id, since: task.finishedAt ?? 0 };
  return {
    args: {
      t: task.title,
      ...(task.noBranch ? { noBranch: 1, id: task.id } : {}),
      ...(isAnswered(task) ? { answered: isAnswerNew(task) ? "now" : "before" } : {}),
      todos: open.length,
      hold: hold ? 1 : 0,
      waited: waited.join(", "),
      ending: [...new Set(ending)].join(", "),
    },
  };
}
