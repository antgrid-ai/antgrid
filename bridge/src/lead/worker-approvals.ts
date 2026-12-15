import { spawnSync } from "node:child_process";
import { realpathSync } from "node:fs";
import { relative, resolve } from "node:path";
import { classifyDestructive } from "../safety/destructive-floor";
import { pathBelow } from "../worktrees/path-guard";
import { commandsEqual, isSingleLineCommand, normalizeCommand, splitChain, type CommandShell } from "./command-match";
import {
  COMMAND_MAX,
  LeadRefusal,
  type LeadApproval,
  type LeadTask,
  type WorkerPermissionInfo,
} from "./contracts";

export interface WorkerPromptFacts {
  command?: string;
  commandExact?: boolean;
  /** As the agent reported it; undefined means the session's own cwd. */
  cwd?: string;
  /** The worker's copy. */
  checkoutPath: string;
  /** True when the repository's hooks directory lives inside the worker's copy,
   *  where the worker can rewrite it without a prompt. */
  hooksInCheckout?: boolean;
  /** Which shell the agent runs the command in; decides how a `cd` path is read. */
  commandShell?: CommandShell;
}

export type PartReason = "allowed_command" | "approved_command" | "routine_git";

export type WorkerPromptDecision =
  | {
      answer: "allow";
      reason: PartReason | "cd_own_copy" | "publish" | "chain";
      parts?: ReadonlyArray<{ command: string; reason: PartReason | "cd_own_copy" }>;
    }
  | { answer: "ask" };

function realOrResolved(p: string): string {
  try {
    return realpathSync(p);
  } catch {
    return p;
  }
}

function insideCheckout(checkoutPath: string, cwd: string): boolean {
  const target = resolve(checkoutPath, cwd);
  // `relative` compares case-insensitively on Windows, where a drive letter
  // translated from `/c/` comes out upper case.
  if (relative(resolve(checkoutPath), target) === "") return true;
  if (!pathBelow(resolve(checkoutPath), target)) return false;
  // A link inside the copy can lead out of it, so compare the real locations too.
  const realRoot = realOrResolved(checkoutPath);
  const realTarget = realOrResolved(target);
  return relative(realRoot, realTarget) === "" || pathBelow(realRoot, realTarget);
}

/** Whether `dir` is the copy's root itself (compared by real location, so a link
 *  cannot stand in for it). */
function isCopyRoot(checkoutPath: string, dir: string): boolean {
  const target = resolve(checkoutPath, dir);
  if (relative(resolve(checkoutPath), target) === "") return true;
  return relative(realOrResolved(checkoutPath), realOrResolved(target)) === "";
}

/** What a pull request task may send: the landing branch to its remote, pinned
 *  to the tip the owner's tap saw. */
export interface PublishFacts {
  branch: string;
  from: string;
  remote: string;
  tipSha: string;
}

const HOOK_RUNNING_GIT = /^git[ \t]+(commit|merge)(\s|$)/;
const HOOK_OR_PUSH_GIT = /^git[ \t]+(commit|merge|push)(\s|$)/;

/** Whether the command, or any part of a chain, runs git hooks or pushes: the
 *  facts the caller must look up before asking {@link decideWorkerPrompt}. */
export function promptRunsGitHooks(command: string, shell?: CommandShell): boolean {
  if (HOOK_OR_PUSH_GIT.test(command)) return true;
  const chain = splitChain(command, shell);
  return chain !== null && chain.parts.some((p) => HOOK_OR_PUSH_GIT.test(p));
}

/** A command the task already covers on its own: allowed by the user's message,
 *  approved on a card, or routine git. A one-time approval is consumed by its
 *  first use in a chain. */
function decidePart(
  command: string,
  prompt: WorkerPromptFacts,
  task: LeadTask,
  base: string,
  onceUsed: Set<string>,
  gitAtRoot: boolean,
): PartReason | null {
  if (task.allowedCommands.some((c) => commandsEqual(command, c.command))) return "allowed_command";
  const approved = task.approvedCommands.filter((c) => commandsEqual(command, c.command));
  if (approved.length > 0) {
    if (approved.some((c) => c.once !== true)) return "approved_command";
    const key = normalizeCommand(command);
    if (!onceUsed.has(key)) {
      onceUsed.add(key);
      return "approved_command";
    }
  }
  // Git finds a repository from its working directory, and the worker can write
  // one into any subdirectory of its copy, including an implicit bare one whose
  // config runs commands (core.fsmonitor, diff textconv). Routine git is
  // therefore routine only at the copy root, whose repository the worker cannot
  // swap.
  if (gitAtRoot && isRoutineGit(command, { base })) {
    // Commit and merge run the repository's hooks; a hooks folder the worker
    // can edit would turn this auto-answer into arbitrary code execution.
    if (HOOK_RUNNING_GIT.test(command) && prompt.hooksInCheckout !== false) return null;
    return "routine_git";
  }
  return null;
}

/** The directory a `cd <dir>` names as an absolute path, or null for anything
 *  else: a relative or home path, `-`, flags, variables, UNC, or a form the
 *  shell would read differently from this reading. */
export function cdTarget(part: string, shell: CommandShell | undefined, platform: NodeJS.Platform): string | null {
  const m = /^cd[ \t]+(.+?)[ \t]*$/.exec(part);
  if (!m) return null;
  let arg = m[1]!;
  const quote = arg[0];
  if (quote === "'" || quote === '"') {
    if (arg.length < 2 || arg[arg.length - 1] !== quote) return null;
    arg = arg.slice(1, -1);
    // No glob characters: PowerShell's cd treats them as a wildcard and may pick another folder.
    if (!/^[\x20-\x7e]+$/.test(arg) || /[$`'"\[\]*?]/.test(arg)) return null;
    // A backslash is literal only inside single quotes.
    if (quote === '"' && arg.includes("\\")) return null;
  } else if (!/^[A-Za-z0-9_.\/:\\+=%^@,-]+$/.test(arg)) {
    return null;
  }
  if (arg.startsWith("-") || arg.startsWith("~") || arg.startsWith("\\\\") || arg.startsWith("//")) return null;
  if (platform !== "win32") return arg.startsWith("/") && !arg.includes("\\") ? arg : null;
  const drive = /^([A-Za-z]):([\\/].*|)$/.exec(arg);
  if (drive) {
    if (drive[2] === "") return null;
    if (arg.includes("\\") && shell !== "powershell") return null;
    return arg;
  }
  if (shell === "posix") {
    const msys = /^\/([A-Za-z])(\/.*)?$/.exec(arg);
    if (msys && !arg.includes("\\")) return `${msys[1]!.toUpperCase()}:${msys[2] ?? "/"}`;
  }
  return null;
}

/** The one auto-answer for a worker's shell prompt. It never answers on a
 *  command it cannot be sure the agent will run verbatim: a truncated or
 *  argv-joined display string is not that, whatever a tokenizer says of it. */
export function decideWorkerPrompt(
  prompt: WorkerPromptFacts,
  task: LeadTask,
  base: string,
  publish?: PublishFacts,
  platform: NodeJS.Platform = process.platform,
): WorkerPromptDecision {
  const ask: WorkerPromptDecision = { answer: "ask" };
  const { command } = prompt;
  if (command === undefined || prompt.commandExact !== true) return ask;
  if (!isSingleLineCommand(command)) return ask;
  if (prompt.cwd !== undefined && !insideCheckout(prompt.checkoutPath, prompt.cwd)) return ask;

  // Only the root: a cd into a subdirectory would leave later git in a
  // directory the worker may have turned into a repository.
  const cdToRoot = (part: string): boolean => {
    const target = cdTarget(part, prompt.commandShell, platform);
    return target !== null && isCopyRoot(prompt.checkoutPath, target);
  };
  const startsAtRoot = prompt.cwd === undefined || isCopyRoot(prompt.checkoutPath, prompt.cwd);

  const whole = decidePart(command, prompt, task, base, new Set(), startsAtRoot);
  if (whole !== null) return { answer: "allow", reason: whole };
  if (cdToRoot(command)) return { answer: "allow", reason: "cd_own_copy" };
  if (publish !== undefined && task.publishes !== undefined && task.hold === undefined && isPublishStep(command, prompt, publish)) {
    return { answer: "allow", reason: "publish" };
  }

  // A chain is judged before any part runs, so a part that moves the branch
  // would carry a later push past the tip check; publish is matched only as a
  // whole command.
  const chain = splitChain(command, prompt.commandShell);
  if (chain === null || chain.parts.length < 2) return ask;
  const onceUsed = new Set<string>();
  const parts: Array<{ command: string; reason: PartReason | "cd_own_copy" }> = [];
  let gitAtRoot = startsAtRoot;
  for (let i = 0; i < chain.parts.length; i++) {
    const part = chain.parts[i]!;
    if (/^cd([ \t]|$)/.test(part)) {
      if (i !== 0 || !cdToRoot(part)) return ask;
      gitAtRoot = true;
      parts.push({ command: part, reason: "cd_own_copy" });
      continue;
    }
    const reason = decidePart(part, prompt, task, base, onceUsed, gitAtRoot);
    if (reason === null) return ask;
    parts.push({ command: part, reason });
  }
  return { answer: "allow", reason: "chain", parts };
}

function branchTipIs(checkoutPath: string, branch: string, sha: string): boolean {
  try {
    const r = spawnSync("git", ["rev-parse", "--verify", "--quiet", `refs/heads/${branch}`], {
      cwd: checkoutPath, encoding: "utf8", timeout: 5000, windowsHide: true,
    });
    return !r.error && r.status === 0 && r.stdout.trim() === sha;
  } catch {
    return false;
  }
}

/** Exactly the push and the pull request the owner's tap asked for, and no
 *  variant: any extra flag, a quoted span, a refspec or another remote asks. */
function isPublishStep(command: string, prompt: WorkerPromptFacts, publish: PublishFacts): boolean {
  if (publish.branch.startsWith("-") || publish.from.startsWith("-") || publish.remote.startsWith("-")) return false;
  const toks = lex(command);
  if (toks === null || toks.some((t) => t.kind !== "word")) return false;
  const w = toks.map((t) => t.text);
  if (w[0] === "git") {
    if (w.length !== 4 || w[1] !== "push" || w[2] !== publish.remote || w[3] !== publish.branch) return false;
    if (prompt.hooksInCheckout !== false) return false;
    return branchTipIs(prompt.checkoutPath, publish.branch, publish.tipSha);
  }
  if (w[0] === "gh" && w[1] === "pr" && w[2] === "create") {
    let base = false;
    let head = false;
    let fill = false;
    let draft = false;
    for (let i = 3; i < w.length; i++) {
      const flag = w[i]!;
      if (flag === "--base" || flag === "--head") {
        const value = w[++i];
        if (flag === "--base") {
          if (base || value !== publish.from) return false;
          base = true;
        } else {
          if (head || value !== publish.branch) return false;
          head = true;
        }
      } else if (flag === "--fill") {
        if (fill) return false;
        fill = true;
      } else if (flag === "--draft") {
        if (draft) return false;
        draft = true;
      } else {
        return false;
      }
    }
    return base && head && fill;
  }
  return false;
}

/** Whether `core.hooksPath` resolves inside the worker's copy. Anything the
 *  lookup cannot settle counts as inside. */
export function hooksPathInsideCheckout(checkoutPath: string): boolean {
  try {
    const r = spawnSync("git", ["config", "--get", "core.hooksPath"], {
      cwd: checkoutPath, encoding: "utf8", timeout: 5000, windowsHide: true,
    });
    if (r.error) return true;
    if (r.status === 1) return false;
    if (r.status !== 0) return true;
    const value = r.stdout.trim();
    if (value.length === 0) return false;
    return insideCheckout(checkoutPath, value.startsWith("~") ? "." : value);
  } catch {
    return true;
  }
}

// ---------------------------------------------------------------------------
// isRoutineGit
// ---------------------------------------------------------------------------

// Every unquoted word must be made of these and nothing else. The same text may
// reach bash or PowerShell: a backslash unescapes a leading dash in bash,
// PowerShell evaluates `(...)`, `@(...)` and `{...}` as code and treats the
// Unicode quote marks as string delimiters. An allowlist leaves no such
// character to enumerate.
const SAFE_WORD = /^[A-Za-z0-9_.\/:=%+~^-]+$/;
// The commit message goes through quotes, so it must hold plain printable ASCII.
const SAFE_MESSAGE = /^[\x20-\x7e]+$/;

type Tok = { kind: "word" | "message"; text: string };

/** Unquoted words, and one single- or double-quoted span for the commit message
 *  only. `null` means the text holds something this lexer will not interpret. */
function lex(command: string): Tok[] | null {
  const out: Tok[] = [];
  let i = 0;
  const n = command.length;
  while (i < n) {
    const ch = command[i]!;
    if (ch === " " || ch === "\t") {
      i++;
      continue;
    }
    if (ch === "'" || ch === '"') {
      const prev = out[out.length - 1];
      if (prev?.kind !== "word" || prev.text !== "-m") return null;
      const end = command.indexOf(ch, i + 1);
      if (end < 0) return null;
      const body = command.slice(i + 1, end);
      if (!SAFE_MESSAGE.test(body)) return null;
      if (ch === '"' && /[$`\\]/.test(body)) return null;
      // Windows PowerShell 5.1 hands an embedded double quote to a native
      // program unescaped, so it would split the message into extra git arguments.
      if (ch === "'" && /["\\]/.test(body)) return null;
      const after = command[end + 1];
      if (after !== undefined && after !== " " && after !== "\t") return null;
      out.push({ kind: "message", text: body });
      i = end + 1;
      continue;
    }
    let j = i;
    while (j < n && command[j] !== " " && command[j] !== "\t") j++;
    const word = command.slice(i, j);
    if (!SAFE_WORD.test(word) || word === "--%") return null;
    out.push({ kind: "word", text: word });
    i = j;
  }
  return out;
}

const STATUS_FLAGS = new Set(["-s", "--short", "--porcelain", "-b"]);
const REV_PARSE_FLAGS = new Set([
  "--abbrev-ref", "--short", "--verify", "--show-toplevel", "--git-common-dir", "--is-inside-work-tree",
]);
// Git accepts any unambiguous prefix of a long option, so the blocked names are
// matched as prefixes too.
const BLOCKED_LONG = ["--output", "--ext-diff", "--open-files-in-pager", "--no-index"];

/** A positional argument that names something outside the worker's copy. */
function pathEscapes(w: string): boolean {
  if (w.startsWith("-")) return false;
  return w.startsWith("/") || w.startsWith("~") || /^[A-Za-z]:/.test(w) || w.split("/").includes("..");
}

function viewOptionBlocked(arg: string): boolean {
  if (arg.startsWith("--")) {
    const name = arg.split("=")[0]!;
    return name.length >= 3 && BLOCKED_LONG.some((b) => b.startsWith(name));
  }
  // A short cluster carrying `c` (combined diff) or `O` (pager) is out, however it is packed.
  return /^-[A-Za-z0-9]*[cO]/.test(arg);
}

export function isRoutineGit(command: string, opts: { base: string }): boolean {
  if (!isSingleLineCommand(command)) return false;
  const toks = lex(command);
  if (!toks || toks.length < 2) return false;
  if (toks[0]!.kind !== "word" || toks[0]!.text !== "git") return false;
  for (const t of toks) {
    if (t.kind !== "word") continue;
    const w = t.text;
    if (w === "-c" || w === "-C" || w.startsWith("--git-dir") || w.startsWith("--work-tree")) return false;
  }
  const sub = toks[1]!;
  if (sub.kind !== "word") return false;
  const rest = toks.slice(2);
  const words = rest.every((t) => t.kind === "word") ? rest.map((t) => t.text) : null;

  switch (sub.text) {
    case "status":
      return !!words && words.every((w) => STATUS_FLAGS.has(w));
    case "diff":
    case "log":
    case "show":
      return !!words && words.every((w) => !(w.startsWith("-") && viewOptionBlocked(w)) && !pathEscapes(w));
    case "add":
      return !!words && words.length > 0 && words.every((w) => !w.startsWith("-") && !pathEscapes(w));
    case "commit": {
      const flags = rest.length === 3 ? 1 : 0;
      if (rest.length !== 2 + flags) return false;
      if (flags === 1 && !(rest[0]!.kind === "word" && (rest[0]!.text === "-q" || rest[0]!.text === "--quiet"))) return false;
      return rest[flags]!.kind === "word" && rest[flags]!.text === "-m" && rest[flags + 1]!.kind === "message";
    }
    case "merge": {
      if (!words || opts.base.length === 0 || opts.base.startsWith("-")) return false;
      if (words.length === 1) return words[0] === opts.base;
      return words.length === 2 && words[0] === "--no-edit" && words[1] === opts.base;
    }
    case "rev-parse":
      return !!words && words.every((w) => (w.startsWith("-") ? REV_PARSE_FLAGS.has(w) : true));
    default:
      return false;
  }
}

// ---------------------------------------------------------------------------
// Approval records
// ---------------------------------------------------------------------------

export function approvalForPrompt(
  task: LeadTask,
  goalId: string | undefined,
  sessionId: string,
  req: WorkerPermissionInfo,
  checkoutPath: string,
  now: number,
): LeadApproval {
  const shown = (req.command ?? req.title).trim() || "(no command)";
  const floor = classifyDestructive(shown, checkoutPath);
  const hard = floor.hard.length > 0;
  const flagged = floor.hard[0] ?? floor.warnings[0];
  const allowOnce = req.options.find((o) => o.kind === "allow_once");
  const reject = req.options.find((o) => o.kind === "reject");
  return {
    id: crypto.randomUUID(),
    taskId: task.id,
    ...(goalId !== undefined ? { goalId } : {}),
    kind: "worker_prompt",
    command: shown.slice(0, COMMAND_MAX),
    commandExact: req.command !== undefined && req.commandExact === true && req.command.length <= COMMAND_MAX,
    hard,
    ...(flagged ? { risk: flagged.matched.slice(0, 200) } : {}),
    workerId: sessionId,
    ...(allowOnce && reject
      ? { permission: { permissionId: req.permissionId, allowOnceOptionId: allowOnce.optionId, rejectOptionId: reject.optionId } }
      : {}),
    createdAt: now,
    state: "open",
  };
}

export function answerWorkerPrompt(
  approval: LeadApproval,
  decision: "deny" | "approve_once" | "approve_task",
  options: WorkerPermissionInfo["options"],
): { optionId: string; addApproved?: string } {
  if (decision === "approve_task" && (!approval.commandExact || approval.hard)) {
    throw new LeadRefusal(
      "APPROVE_ONCE_ONLY",
      "This command can only be approved once: it is not a single exact command line, or it is destructive.",
    );
  }
  // Never `allow_always`: that rule would live in the agent's own settings and outlive the task.
  const wanted = decision === "deny" ? "reject" : "allow_once";
  const option = options.find((o) => o.kind === wanted);
  if (!option) throw new LeadRefusal("INTERNAL", `The prompt has no ${wanted} option to answer with.`);
  return decision === "approve_task"
    ? { optionId: option.optionId, addApproved: approval.command }
    : { optionId: option.optionId };
}
