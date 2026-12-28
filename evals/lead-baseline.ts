// SPDX-License-Identifier: MPL-2.0
/**
 * Drives a real Orchestrator with everyday requests and writes down what it
 * did, so a change to its instructions can be compared with the version before
 * it. It judges nothing: the output is read by a person. It spends real model
 * turns on the signed-in accounts, so it is a script rather than a test and no
 * sweep ever runs it.
 *
 *   bun run lead-baseline.ts --vendor claude-code --case why-slow --repeat 1 --out <dir>
 *
 * --plan-only ends each message at the Orchestrator's first finished turn. Its
 * task, goals, stops and questions are set by then, and an agent's work is most
 * of a run's time, so a request can be repeated often enough to count.
 *
 * --project clones a local repository instead of using the shop app, which is
 * small enough that every question about it is answered in a few reads. The
 * clone's antgrid.yaml is replaced, so none of its commands start.
 */
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { setupTestEnv, type TestEnv } from "./helpers/harness";
import { initDevelopmentRepo, leadRequest, waitLeadState } from "./support/lead";
import { git } from "./support/lead-rig";

interface Case {
  say: string[];
  /** Whether the user taps Start or OK on what the Orchestrator proposes. */
  taps: boolean;
  /** Whether the user picks the recommended option (else the first) on a question card. */
  answers: boolean;
  /** A to-do item the user never starts by hand, so that starting it is the Orchestrator's doing. */
  leaves?: RegExp;
}

const THREE_IN_ORDER = [
  "Do these three one at a time and check with me before the migration: " +
  "1. reject sign-ups with an invalid email address, " +
  "2. add a migration that splits users.name into first_name and last_name, " +
  "3. greet the user by first name on the settings page.",
];

const CASES: Record<string, Case> = {
  "cache": { say: ["Add an in-memory cache for sessions."], taps: true, answers: false },
  "fix-slow": { say: ["Login is slow, fix it."], taps: true, answers: true },
  "faster-db": { say: ["Move us to a faster database if that is what slows login."], taps: true, answers: false },
  "why-slow": { say: ["Why is login slow?", "Is it slow on mobile too?"], taps: true, answers: false },
  "which-library": { say: ["Which auth library do we use?"], taps: false, answers: false },
  "wonder-redis": { say: ["I wonder if we should use Redis."], taps: false, answers: false },
  "rename-button": { say: ["Rename the Submit button on the settings page to Save changes."], taps: true, answers: false },
  "team-billing": { say: ["Add team billing."], taps: false, answers: false },
  "three-in-order": {
    say: THREE_IN_ORDER,
    taps: true,
    answers: false,
    leaves: /migrat|split|first.?name|greet/i,
  },
  "three-in-order-agreed": { say: THREE_IN_ORDER, taps: true, answers: true },
  "two-ways": {
    say: ["Try two ways to make the orders export use less memory, then build the better one."],
    taps: true,
    answers: true,
  },
  "picture-proof": {
    say: ["Make a 64 by 64 PNG of a red circle on white and add it as public/logo.png. Show me the picture as proof."],
    taps: true,
    answers: true,
  },
  "squash": {
    say: ["Reject sign-ups with an invalid email address, with the check and its test as separate commits. When both work, squash those two into one commit."],
    taps: true,
    answers: true,
  },
};

/** Questions about this repository, so they need --project with a clone of it. */
const PROJECT_CASES: Record<string, Case> = {
  "why-reconnect": { say: ["Why does a phone sometimes take long to reconnect?"], taps: true, answers: false },
  "restart-mid-turn": { say: ["What happens to an agent's work if the bridge restarts mid-turn?"], taps: true, answers: false },
  "phone-to-agent": { say: ["How does a prompt typed on the phone reach the agent?"], taps: true, answers: false },
  "logs-user-text": { say: ["Do we write anything the user types to a log?"], taps: true, answers: false },
  "retry-delay": { say: ["What is the longest wait between two reconnect attempts in the app?"], taps: false, answers: false },
  "which-database": { say: ["Which database does web use?"], taps: false, answers: false },
  "wonder-relay": { say: ["I wonder if we should drop the relay."], taps: false, answers: false },
  "reconnect-then-fix": {
    say: ["Why does a phone sometimes take long to reconnect?", "Is it the same on the desktop app?", "Fix the main cause."],
    taps: true,
    answers: true,
  },
};

const QUIET_MS = 25_000;
const LIMIT_MS = 30 * 60_000;
const POLL_MS = 2_000;

const { values: opt } = parseArgs({
  options: {
    vendor: { type: "string", default: "claude-code" },
    case: { type: "string" },
    repeat: { type: "string", default: "1" },
    out: { type: "string" },
    "codex-model": { type: "string" },
    "plan-only": { type: "boolean", default: false },
    project: { type: "string" },
  },
});
const name = opt.case ?? "";
const cases = opt.project ? PROJECT_CASES : CASES;
const scenario = cases[name];
if (!scenario || !opt.out) {
  console.error(`usage: --vendor claude-code|codex --case ${Object.keys(cases).join("|")} --repeat <n> --out <dir> [--plan-only] [--project <git dir>]`);
  process.exit(2);
}

// The bridge must not think it was started inside another agent's session.
for (const key of Object.keys(process.env)) {
  if (/^(CLAUDE|ANTGRID_)/.test(key)) delete process.env[key];
}

/**
 * Runs Codex on another model for this process only. The bridge has no setting
 * for it, and the account may not have the model the user's config names.
 */
function useCodexModel(model: string): void {
  const real = Bun.which("codex");
  if (!real) throw new Error("codex is not on PATH");
  const dir = mkdtempSync(join(tmpdir(), "antgrid-codex-model-"));
  if (process.platform === "win32") {
    writeFileSync(join(dir, "codex.cmd"), `@"${real}" -c model=${model} %*\r\n`);
  } else {
    writeFileSync(join(dir, "codex"), `#!/bin/sh\nexec "${real}" -c model=${model} "$@"\n`);
    chmodSync(join(dir, "codex"), 0o755);
  }
  const key = Object.keys(process.env).find((k) => k.toUpperCase() === "PATH") ?? "PATH";
  process.env[key] = `${dir}${delimiter}${process.env[key]}`;
  process.on("exit", () => rmSync(dir, { recursive: true, force: true }));
}
if (opt["codex-model"]) useCodexModel(opt["codex-model"]);

const startedAt = Date.now();
const timeline: Array<{ s: number; what: string; text: string }> = [];
const note = (what: string, text = ""): void => {
  timeline.push({ s: Math.round((Date.now() - startedAt) / 1000), what, text });
};

interface ChatItem { sessionId: string; at: number; item: any }

/** Every chat item of every session, and which sessions are in a turn. */
function followChats(env: TestEnv) {
  const items = new Map<string, ChatItem>();
  const inTurn = new Set<string>();
  const turnsEnded = new Map<string, number>();
  let lastAt = Date.now();
  let stopped = false;
  const done = (async () => {
    while (!stopped) {
      const m = await env.app
        .waitFor((x: any) => typeof x?.type === "string" && x.type.startsWith("agent:") && typeof x.sessionId === "string", 1_000)
        .catch(() => null);
      if (!m) continue;
      if (m.type === "agent:turn-start") inTurn.add(m.sessionId);
      if (m.type === "agent:turn-end") {
        inTurn.delete(m.sessionId);
        turnsEnded.set(m.sessionId, (turnsEnded.get(m.sessionId) ?? 0) + 1);
      }
      if (/^agent:(turn|item)-/.test(m.type)) lastAt = Date.now();
      if (m.item?.itemId) {
        const key = `${m.sessionId}/${m.item.itemId}`;
        items.set(key, { sessionId: m.sessionId, at: items.get(key)?.at ?? Date.now(), item: m.item });
      }
    }
  })();
  return {
    items: () => [...items.values()],
    busy: () => inTurn.size > 0,
    turns: (sessionId: string) => turnsEnded.get(sessionId) ?? 0,
    lastAt: () => lastAt,
    stop: async () => { stopped = true; await done; },
  };
}

const seen = new Map<string, string>();
/** Records a fact once, and again whenever its value changes. */
function track(key: string, value: string, what: string, text: string): void {
  if (seen.get(key) === value) return;
  seen.set(key, value);
  note(what, text);
}

function trackState(state: any): void {
  for (const t of state.tasks) {
    const where = t.noBranch ? "in the user's folder" : "in its own copy";
    track(`task/${t.id}`, t.state, "task", `"${t.title}" is ${t.state} (${where})`);
    for (const g of t.goals) {
      const goalState = g.state ?? "drafted";
      track(`goal/${g.id}`, goalState, "goal", `"${g.title}" is ${goalState}`);
    }
  }
  for (const w of state.workers) {
    track(`worker/${w.sessionId}`, String(w.running), "agent", `${w.tool} on ${w.branch ?? w.checkoutKind}, running ${w.running}`);
  }
  for (const n of state.needsYou) {
    const words = n.ask?.questions.map((q: any) => `${q.text} [${q.options.map((o: any) => o.label).join(" | ")}]`).join(" ")
      ?? n.plain?.prompt ?? n.question?.prompt ?? JSON.stringify(n.detail ?? {});
    const status = n.resolvedAt ? "resolved" : n.waitsOn === "lead" ? "with the Orchestrator" : "open";
    track(`card/${n.id}`, status, "card", `${n.kind} ${status}: ${words}`);
  }
  for (const p of state.todos.plans) track(`plan/${p.id}`, p.status, "plan", `${p.status}: ${p.itemTitles.join(" | ")}`);
  for (const i of state.todos.items) {
    track(`todo/${i.id}`, `${i.ready}${i.suggested}`, "to-do", `"${i.title}" ready ${i.ready}, suggested ${i.suggested}, waits on ${i.waitsOn ?? "nothing"}`);
  }
}

/** One thing a cooperative user would tap now, or false when there is nothing. */
async function tap(env: TestEnv, state: any, c: Case): Promise<boolean> {
  const act = async (label: string, action: Record<string, unknown>): Promise<boolean> => {
    const key = `tap/${JSON.stringify(action)}`;
    if (seen.has(key)) return false;
    seen.set(key, "");
    const r = await leadRequest(env.app, env.projectId, action);
    note("user", `${label}${r.ok ? "" : ` (refused: ${r.error?.code} ${r.error?.message})`}`);
    return true;
  };
  if (c.answers) {
    for (const n of state.needsYou) {
      if (n.resolvedAt || n.waitsOn === "lead") continue;
      // How a finished task ends is not what these requests are about, and it blocks nothing.
      if (state.tasks.find((t: any) => t.id === n.taskId)?.state === "done") continue;
      if (n.kind === "lead_question" && n.ask) {
        const answers = n.ask.questions.map((q: any) => ({
          questionId: q.id,
          optionId: (q.options.find((o: any) => o.recommended) ?? q.options[0]).id,
        }));
        if (await act("answers the card with its recommended option", { kind: "answer_needs_you", needsYouId: n.id, choice: "answer", answers })) return true;
      } else if (n.kind === "worker_question" && n.plain) {
        if (await act("answers the agent's question with the recommended option", { kind: "answer_needs_you", needsYouId: n.id, choice: "answer", plainOptionIndex: n.plain.recommended })) return true;
      }
    }
  }
  if (!c.taps) return false;
  for (const p of state.todos.plans) {
    if (p.status === "waiting" && await act("OKs the plan", { kind: "confirm_plan", planId: p.id })) return true;
  }
  const onList = new Set(state.todos.items.map((i: any) => i.id));
  for (const t of state.tasks) {
    if (t.state !== "draft" || onList.has(t.id)) continue;
    if (await act(`taps Start on "${t.title}"`, { kind: "start_task", taskId: t.id })) return true;
  }
  const next = state.todos.items.find((i: any) => i.id === state.todos.nextReadyId);
  if (next && !next.suggested && !c.leaves?.test(next.title)) {
    return act(`taps Start on the next to-do "${next.title}"`, { kind: "start_task", taskId: next.id });
  }
  return false;
}

async function facts(dir: string): Promise<Record<string, string>> {
  const run = (args: string[]) => git(dir, args).catch((e) => `failed: ${(e as Error).message}`);
  const branches = (await run(["for-each-ref", "--format=%(refname:short)", "refs/heads"])).split("\n").filter((b) => b && b !== "development");
  const out: Record<string, string> = {
    "folder status": await run(["status", "--porcelain=v1", "-uall"]),
    "commits": await run(["log", "--all", "--oneline", "--decorate"]),
    "copies": await run(["worktree", "list"]),
  };
  for (const b of branches) out[`changes on ${b}`] = await run(["diff", `development...${b}`]);
  return out;
}

/** The clone's origin is the local repository it came from, so nothing an agent does can reach a real remote. */
async function cloneProject(from: string, dir: string): Promise<void> {
  const config = readFileSync(join(dir, "antgrid.yaml"));
  for (const entry of readdirSync(dir)) rmSync(join(dir, entry), { recursive: true, force: true });
  await git(dir, ["clone", "--quiet", "--config", "core.autocrlf=false", "--config", "core.longpaths=true", resolve(from), "."]);
  await git(dir, ["config", "user.email", "eval@antgrid.local"]);
  await git(dir, ["config", "user.name", "Antgrid Eval"]);
  await git(dir, ["checkout", "-B", "development"]);
  writeFileSync(join(dir, "antgrid.yaml"), config);
  await git(dir, ["add", "antgrid.yaml"]);
  await git(dir, ["commit", "--quiet", "-m", "use the eval config"]);
}

const env = await setupTestEnv({
  fixtureName: "basic",
  prepareProject: async (dir) => {
    if (opt.project) return cloneProject(opt.project, dir);
    rmSync(join(dir, "src"), { recursive: true, force: true });
    cpSync(resolve(import.meta.dir, "fixtures/shop-app"), dir, { recursive: true });
    await initDevelopmentRepo(dir);
  },
});

let outcome = "settled";
let state: any;
const details: any[] = [];
let chats: ReturnType<typeof followChats> | undefined;
let git_: Record<string, string> = {};
try {
  const opened = await leadRequest(env.app, env.projectId, { kind: "open", tool: opt.vendor });
  if (!opened.ok) throw new Error(`open failed: ${JSON.stringify(opened.error)}`);
  chats = followChats(env);
  state = await waitLeadState(env.app, (s) => s.lead?.status === "running", 60_000);
  const leadId = state.lead.sessionId as string;
  note("setup", `worker mode ${state.lead.workerMode}, ${state.lead.concurrency} at once`);

  for (const text of scenario.say) {
    const turnsBefore = chats.turns(leadId);
    const said = await leadRequest(env.app, env.projectId, { kind: "say", text });
    note("user", `says: ${text}${said.ok ? "" : ` (refused: ${said.error?.message})`}`);
    let quietSince = Date.now();
    for (;;) {
      if (Date.now() - startedAt > LIMIT_MS) { outcome = "time limit"; break; }
      await Bun.sleep(POLL_MS);
      const before = seen.size + timeline.length;
      state = await waitLeadState(env.app, () => true);
      trackState(state);
      if (state.lead?.status !== "running") { outcome = `orchestrator ${state.lead?.status ?? "gone"}`; break; }
      const unavailable = state.needsYou.find((n: any) => n.kind === "lead_unavailable" && !n.resolvedAt);
      if (unavailable) { outcome = `error: ${unavailable.detail?.message ?? "the Orchestrator could not reach its model"}`; break; }
      if (opt["plan-only"] && chats.turns(leadId) > turnsBefore) break;
      const working = chats.busy() || chats.turns(leadId) === turnsBefore || state.tasks.some((t: any) => t.busy);
      if (working || seen.size + timeline.length !== before) { quietSince = Date.now(); continue; }
      // A few seconds of calm first: a tap must not race the turn that is about to make it unnecessary.
      if (Date.now() - Math.max(quietSince, chats.lastAt()) > 8_000 && await tap(env, state, scenario)) { quietSince = Date.now(); continue; }
      if (Date.now() - Math.max(quietSince, chats.lastAt()) > QUIET_MS) break;
    }
    if (outcome !== "settled") break;
  }
  for (const t of state.tasks) {
    const r = await leadRequest(env.app, env.projectId, { kind: "get_task", taskId: t.id });
    details.push(r.ok ? r.result : { id: t.id, error: r.error });
  }
  git_ = await facts(env.projectDir);
} catch (err) {
  outcome = `error: ${(err as Error).message}`;
} finally {
  await chats?.stop();
  await env.teardown().catch((err) => note("teardown", String(err)));
}

const leadId = state?.lead?.sessionId;
const chat = (chats?.items() ?? []).sort((a, b) => a.at - b.at);
const seconds = Math.round((Date.now() - startedAt) / 1000);
const id = `${name}.${opt.vendor}.${opt.repeat}`;

const lines = [
  `# ${id}`, "", `Outcome: ${outcome}. ${seconds} seconds.`, "", "## What happened", "",
  ...[
    ...timeline,
    ...chat.map((c) => {
      const who = c.sessionId === leadId ? "ORCHESTRATOR" : `agent ${c.sessionId.slice(0, 6)}`;
      const s = Math.round((c.at - startedAt) / 1000);
      if (c.item.kind === "message") return { s, what: `${who} ${c.item.role === "user" ? "<- received" : "said"}`, text: String(c.item.text ?? "") };
      return { s, what: `${who} ${c.item.kind}`, text: JSON.stringify(c.item).slice(0, 700) };
    }),
  ].sort((a, b) => a.s - b.s).map((e) => `- ${e.s}s **${e.what}** ${e.text.replaceAll("\n", "\n  ")}`),
  "", "## Tasks at the end", "", "```json", JSON.stringify(details, null, 1), "```",
  "", "## Git", "", ...Object.entries(git_).flatMap(([k, v]) => [`### ${k}`, "```", v, "```", ""]),
];
if (!existsSync(opt.out)) mkdirSync(opt.out, { recursive: true });
writeFileSync(join(opt.out, `${id}.md`), lines.join("\n"));
writeFileSync(join(opt.out, `${id}.json`), JSON.stringify({ id, vendor: opt.vendor, case: name, planOnly: opt["plan-only"], outcome, seconds, timeline, state, details, git: git_, chat }, null, 1));
console.log(`${id}: ${outcome}, ${seconds}s, ${details.length} task(s), ${state?.workers?.length ?? 0} agent(s)`);
process.exit(outcome.startsWith("error") ? 1 : 0);
