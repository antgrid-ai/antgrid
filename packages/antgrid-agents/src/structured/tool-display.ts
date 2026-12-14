// What a tool call DID, as data the app words itself ("Read src/a.ts"). Every
// backend funnels its tool inputs through here so one strict shell classifier
// decides what counts as exploration; the app groups on `action`, never on a
// backend's toolKind or on a model-written description.

import { homedir } from "node:os";

/** Mirrored by hand as `kToolVerbs` in app/lib/widgets/transcript/tool_display.dart;
 *  keep the two vocabularies in lockstep. */
export type ToolAction =
  | "read" | "list" | "search" | "edit" | "write" | "create" | "delete" | "move"
  | "run" | "fetch" | "web" | "call" | "task" | "view" | "output" | "stop"
  | "todo" | "ask" | "plan";

export interface ToolDisplay {
  action: ToolAction;
  target?: string;
  scope?: string;
  summary?: string;
  /** Further targets the same call touched beyond `target`, kept out of the
   *  path text so the app can count them ("Explored 3 files"). */
  more?: number;
}

/** Actions the app folds into an "Explored" group. Mirrored by hand as
 *  `kExploreActions` in app/lib/widgets/transcript/explore_items.dart. */
export const EXPLORE_ACTIONS: ReadonlySet<string> = new Set(["read", "list", "search"]);

function normalizeSlashes(p: string): string {
  return p.replace(/^\\\\\?\\/, "").replace(/\\/g, "/");
}

function stripTrailingSlash(p: string): string {
  return p.length > 1 ? p.replace(/\/+$/, "") : p;
}

function under(p: string, base: string, fold: boolean): string | undefined {
  if (!base) return undefined;
  const a = fold ? p.toLowerCase() : p;
  const b = fold ? base.toLowerCase() : base;
  if (a === b) return "";
  return a.startsWith(b + "/") ? p.slice(base.length + 1) : undefined;
}

/** Shortest honest path: relative to the project, else `~/`-relative, else the
 *  normalized original. Drive-letter bases compare case-insensitively because
 *  Windows paths arrive with arbitrary drive/folder casing. */
export function displayPath(p: string, cwd?: string, home: string = homedir()): string {
  const path = stripTrailingSlash(normalizeSlashes(p));
  for (const [raw, mode] of [[cwd, "cwd"], [home, "home"]] as const) {
    if (!raw) continue;
    const base = stripTrailingSlash(normalizeSlashes(raw));
    const rest = under(path, base, /^[A-Za-z]:\//.test(base));
    if (rest === undefined) continue;
    if (mode === "cwd") return rest === "" ? "." : rest;
    return rest === "" ? "~" : "~/" + rest;
  }
  return path;
}

/** First non-blank line, whitespace collapsed, marked when more lines follow. */
export function firstLine(s: string, max = 120): string {
  const lines = s.split(/\r?\n/).map((l) => l.trim()).filter((l) => l !== "");
  let out = (lines[0] ?? "").replace(/\s+/g, " ");
  if (lines.length > 1) out += " …";
  return out.length > max ? out.slice(0, max - 1) + "…" : out;
}

const POSIX_WRAP = /^\s*(?:\S*\/)?(?:ba|z)?sh\s+-l?c\s+(['"])([\s\S]*)\1\s*$/;
const PS_WRAP =
  /^\s*(?:"[^"]*?(?:powershell|pwsh)(?:\.exe)?"|\S*?(?:powershell|pwsh)(?:\.exe)?)\s+(?:-(?:NoProfile|NoLogo|NonInteractive|ExecutionPolicy\s+\S+)\s+)*-Command\s+(['"])([\s\S]*)\1\s*$/i;

/** The wrapper regexes are greedy, so they also match `bash -c 'a' && rm b && echo 'c'`.
 *  The body is one quoted word only when its quote character appears solely in
 *  the shell's escaped form; a double-quoted body additionally must not hold an
 *  unescaped `$` or backtick, which the outer shell expands before the inner
 *  one runs. */
function isSingleQuotedWord(body: string, escapedQuote: RegExp): boolean {
  return !body.replace(escapedQuote, "").includes("'");
}

function isDoubleQuotedWord(body: string): boolean {
  return !/(?:^|[^\\])(?:\\\\)*["$`]/.test(body);
}

/** `unwrapShell` plus whether the script came out of a PowerShell wrapper. A
 *  command that only looks like a wrapper is returned unchanged. */
export function unwrapShellDetailed(command: string): { script: string; powershell: boolean } {
  const posix = POSIX_WRAP.exec(command);
  if (posix) {
    const body = posix[2]!;
    if (posix[1] === '"') {
      if (isDoubleQuotedWord(body)) {
        return { script: body.replace(/\\(["\\$`])/g, "$1"), powershell: false };
      }
    } else if (isSingleQuotedWord(body, /'\\''/g)) {
      return { script: body.replace(/'\\''/g, "'"), powershell: false };
    }
    return { script: command, powershell: false };
  }
  const ps = PS_WRAP.exec(command);
  if (ps) {
    const body = ps[2]!;
    if (ps[1] === "'") {
      if (isSingleQuotedWord(body, /''/g)) return { script: body.replace(/''/g, "'"), powershell: true };
    } else if (isDoubleQuotedWord(body)) {
      return { script: body.replace(/\\"/g, '"'), powershell: true };
    }
  }
  return { script: command, powershell: false };
}

/** The script inside `bash -lc '…'` / `powershell -Command '…'`, or the input
 *  unchanged when it is not such a wrapper. */
export function unwrapShell(command: string): string {
  return unwrapShellDetailed(command).script;
}

type Segment = string[];

/** Splits on unquoted `|`. Returns undefined for anything a strict read-only
 *  classifier cannot reason about: substitution (even inside double quotes,
 *  where the shell still expands it), redirection, chaining, grouping, newlines. */
function tokenize(script: string, windows: boolean): Segment[] | undefined {
  const chains = tokenizeChains(script, windows, false);
  return chains?.length === 1 ? chains[0] : undefined;
}

/** `tokenize`, optionally also splitting on unquoted `&&`, `||` and `;` into
 *  chains of pipelines. A lone `&` and every other metacharacter stay refused. */
function tokenizeChains(script: string, windows: boolean, allowChains: boolean): Segment[][] | undefined {
  if (/[\r\n]/.test(script)) return undefined;
  const chains: Segment[][] = [];
  let segments: Segment[] = [[]];
  chains.push(segments);
  let cur = "";
  let has = false;
  let quote: "'" | '"' | undefined;
  const flush = () => {
    if (has) segments[segments.length - 1]!.push(cur);
    cur = "";
    has = false;
  };
  for (let i = 0; i < script.length; i++) {
    const c = script[i]!;
    if (quote === "'") {
      if (c === "'") quote = undefined;
      else cur += c;
      continue;
    }
    if (c === "$" || c === "`") return undefined;
    if (c === "\\") {
      // POSIX: a backslash can hide a quote from this tokenizer and flip what
      // the shell sees as quoted. Windows paths use it literally, except
      // before a quote.
      const next = script[i + 1];
      if (!windows || next === undefined || next === '"' || next === "'") return undefined;
    }
    if (quote === '"') {
      if (c === '"') quote = undefined;
      else cur += c;
      continue;
    }
    if (c === "'" || c === '"') {
      quote = c;
      has = true;
      continue;
    }
    const next = script[i + 1];
    if (allowChains && (c === ";" || (c === "&" && next === "&") || (c === "|" && next === "|"))) {
      flush();
      if (c !== ";") i++;
      segments = [[]];
      chains.push(segments);
      continue;
    }
    if (";&><{}()".includes(c)) return undefined;
    if (c === "|") {
      flush();
      segments.push([]);
      continue;
    }
    if (c === " " || c === "\t") {
      flush();
      continue;
    }
    cur += c;
    has = true;
  }
  if (quote) return undefined;
  flush();
  return chains.every((ch) => ch.every((s) => s.length > 0)) ? chains : undefined;
}

const PIPE_SINK = new Set([
  "head", "tail", "sort", "uniq", "wc", "cut", "more", "select-object", "select",
  "sort-object", "measure-object", "measure", "select-string", "sls", "grep", "rg",
  "out-string", "format-table", "ft", "format-list", "fl",
]);

function cmdName(t: string): string {
  return t.toLowerCase().replace(/\.exe$/, "");
}

const isFlag = (t: string) => t.length > 1 && t.startsWith("-");
const isPositional = (t: string) => !isFlag(t) && !/^\d+$/.test(t);

const FIND_MUTATORS = new Set([
  "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls",
]);

/** Flags that can make an otherwise read-only command write or execute. */
function hasUnsafeFlag(cmd: string, args: string[]): boolean {
  const shortCluster = (t: string, ch: string) => /^-[^-]/.test(t) && t.slice(1).includes(ch);
  switch (cmd) {
    case "sort":
      return args.some((t) =>
        shortCluster(t, "o") || t.startsWith("--output") || t.startsWith("--compress-program"));
    case "uniq":
      return args.some((t) => !isFlag(t));
    case "tree":
      // -R re-runs tree with -o in every subdirectory, writing a file in each.
      return args.some((t) => shortCluster(t, "o") || shortCluster(t, "R") || t.startsWith("--output"));
    case "bat":
      return args.some((t) => t.startsWith("--pager")) || args.find((t) => !isFlag(t)) === "cache";
    case "find":
      return args.some((t) => FIND_MUTATORS.has(t));
    case "fd": case "fdfind":
      return args.some((t) => t === "-x" || t === "-X" || t.startsWith("--exec"));
    case "rg":
      return args.some((t) =>
        t === "--pre" || t.startsWith("--pre=") || t.startsWith("--hostname-bin")
        || t.startsWith("--hyperlink-format"));
    case "grep": case "egrep": case "select-string": case "sls":
      return args.some((t) => t === "--pre" || t.startsWith("--pre="));
    default:
      return false;
  }
}

interface Parsed {
  flags: Map<string, string>;
  positionals: string[];
  bools: Set<string>;
}

/** `exact` flags match case-sensitively (POSIX), `ps` flags case-insensitively
 *  (PowerShell parameters). A `--flag=value` token never consumes the next one. */
function parseArgs(args: string[], exact: ReadonlySet<string>, ps: ReadonlySet<string>): Parsed {
  const flags = new Map<string, string>();
  const bools = new Set<string>();
  const positionals: string[] = [];
  for (let i = 0; i < args.length; i++) {
    const t = args[i]!;
    if (!isFlag(t)) {
      if (isPositional(t)) positionals.push(t);
      continue;
    }
    const eq = t.startsWith("--") ? t.indexOf("=") : -1;
    if (eq > 0) {
      flags.set(t.slice(0, eq), t.slice(eq + 1));
      continue;
    }
    if (exact.has(t) || ps.has(t.toLowerCase())) {
      const key = ps.has(t.toLowerCase()) ? t.toLowerCase() : t;
      const v = args[i + 1];
      if (v !== undefined) {
        if (!flags.has(key)) flags.set(key, v);
        i++;
      }
      continue;
    }
    bools.add(t.toLowerCase());
    bools.add(t);
  }
  return { flags, positionals, bools };
}

const set = (...xs: string[]) => new Set(xs);
const NONE = set();
const HEAD_FLAGS = set("-n", "-c");
const PS_READ = set("-totalcount", "-tail", "-head", "-first", "-last", "-encoding", "-readcount", "-delimiter", "-path", "-literalpath");
const LIST_EXACT = set("-I", "--ignore", "-L");
const PS_LIST = set("-path", "-literalpath", "-filter", "-include", "-exclude", "-depth", "-attributes");
const SEARCH_EXACT = set(
  "-g", "--glob", "-t", "--type", "-T", "--type-not", "-m", "--max-count", "-A", "-B", "-C",
  "--context", "-M", "--max-columns", "--sort", "-j", "--include", "--exclude", "-e", "--regexp",
  "-f", "--file", "--pre-glob", "--hostname-bin",
);
const PS_SEARCH = set("-encoding", "-context", "-include", "-exclude", "-pattern", "-path", "-literalpath");

const READ_CMDS = new Set(["cat", "get-content", "gc", "head", "tail", "bat", "nl"]);
const LIST_CMDS = new Set(["ls", "dir", "get-childitem", "gci", "tree"]);
const SEARCH_CMDS = new Set(["rg", "grep", "egrep", "select-string", "sls"]);

/** Strict read-only classifier. Undefined whenever in doubt: a wrong "Read"
 *  would hide a command that mutates, so unrecognised shapes stay "Ran …".
 *  Paths in the result are as written; see {@link relativizeDisplay}. */
export function classifyShellCommand(
  script: string,
  opts: { windows?: boolean } = {},
): ToolDisplay | undefined {
  const windows = opts.windows === true;
  const segments = tokenize(script, windows);
  if (!segments) return undefined;

  for (let s = 0; s < segments.length; s++) {
    const seg = segments[s]!;
    const name = cmdName(seg[0]!);
    if (s > 0 && !PIPE_SINK.has(name)) return undefined;
    if (hasUnsafeFlag(name, seg.slice(1))) return undefined;
  }

  const first = segments[0]!;
  const cmd = cmdName(first[0]!);
  const args = first.slice(1);

  if (cmd === "sed") {
    if (args.length === 3 && args[0] === "-n" && /^\d+(,(\d+|\$))?p$/.test(args[1]!)) {
      return { action: "read", target: args[2]! };
    }
    return undefined;
  }

  if (READ_CMDS.has(cmd) || (cmd === "type" && windows)) {
    const p = parseArgs(args, cmd === "head" || cmd === "tail" ? HEAD_FLAGS : NONE, PS_READ);
    const flagPath = p.flags.get("-path") ?? p.flags.get("-literalpath");
    if (flagPath) return { action: "read", target: flagPath };
    // bat's value flags are not modelled, so its last positional is the only
    // one known to be a file; the others read every positional as a file.
    if (cmd === "bat") {
      const last = p.positionals.at(-1);
      return last ? { action: "read", target: last } : undefined;
    }
    const [first, ...rest] = p.positionals;
    if (!first) return undefined;
    return { action: "read", target: first, ...(rest.length > 0 ? { more: rest.length } : {}) };
  }

  if (LIST_CMDS.has(cmd)) {
    const p = parseArgs(args, LIST_EXACT, PS_LIST);
    const path = p.flags.get("-path") ?? p.flags.get("-literalpath") ?? p.positionals[0] ?? ".";
    return { action: "list", target: path };
  }

  if (SEARCH_CMDS.has(cmd)) {
    const p = parseArgs(args, SEARCH_EXACT, PS_SEARCH);
    const pathFlag = p.flags.get("-path") ?? p.flags.get("-literalpath");
    if (p.bools.has("--files")) {
      return { action: "list", target: pathFlag ?? p.positionals[0] ?? "." };
    }
    const queryFlag = p.flags.get("-e") ?? p.flags.get("--regexp") ?? p.flags.get("-pattern");
    const query = queryFlag ?? p.positionals[0];
    if (!query) return undefined;
    const path = pathFlag ?? p.positionals[queryFlag !== undefined ? 0 : 1];
    return { action: "search", target: query, ...(path ? { scope: path } : {}) };
  }

  return undefined;
}

const CHAIN_HEADS = new Set([
  ...READ_CMDS, ...LIST_CMDS, ...SEARCH_CMDS, "type", "sed", "find", "fd", "fdfind", "cd", "pwd",
  "set-location", "sl",
]);

/** Whether every command in a script, across `&&` / `||` / `;` chains and pipes,
 *  is read-only. For vetting a backend's own parse, which drops helpers such
 *  as `xargs rm` or `tee` from a pipeline it summarises as a single read. */
export function isReadOnlyScript(script: string, opts: { windows?: boolean } = {}): boolean {
  const chains = tokenizeChains(script, opts.windows === true, true);
  if (!chains) return false;
  for (const segments of chains) {
    for (let s = 0; s < segments.length; s++) {
      const seg = segments[s]!;
      const name = cmdName(seg[0]!);
      if (s === 0 ? !CHAIN_HEADS.has(name) : !PIPE_SINK.has(name)) return false;
      if (hasUnsafeFlag(name, seg.slice(1))) return false;
      if (name === "sed" && seg.some((t) => /^-[^-]*i/.test(t) || /^--in-place/.test(t))) return false;
    }
  }
  return true;
}

/** Runs path-valued parts of a classifier result through {@link displayPath};
 *  a search query is not a path and is left alone. */
export function relativizeDisplay(d: ToolDisplay, cwd?: string): ToolDisplay {
  const out: ToolDisplay = { ...d };
  if (d.action === "read" || d.action === "list") {
    if (d.target !== undefined) out.target = displayPath(d.target, cwd);
  }
  if (d.scope !== undefined) out.scope = displayPath(d.scope, cwd);
  return out;
}

/** Display for a shell call. Grouping follows the command, never the model's
 *  description: a background command is always a run, and a classified
 *  exploration keeps its read/list/search action whatever the description says. */
export function shellDisplay(
  command: unknown,
  description: unknown,
  cwd?: string,
  opts: { background?: boolean; windows?: boolean } = {},
): ToolDisplay | undefined {
  const { script, powershell } = unwrapShellDetailed(String(command ?? ""));
  if (script.trim() === "") return undefined;
  if (opts.background !== true) {
    const hit = classifyShellCommand(script, { windows: powershell || opts.windows === true });
    if (hit) return relativizeDisplay(hit, cwd);
  }
  const target = firstLine(script);
  if (typeof description === "string" && description.trim() !== "") {
    return { action: "run", target, summary: firstLine(description) };
  }
  return { action: "run", target };
}

/** Deep copy with long strings truncated, for replay frames that would
 *  otherwise carry whole file bodies. Once one item's strings total past
 *  `itemBudget`, later strings shrink to the marker alone. */
export function clipStrings<T>(v: T, max = 1024, itemBudget = 8192): T {
  let total = 0;
  const walk = (x: unknown): unknown => {
    if (typeof x === "string") {
      if (total > itemBudget) return `… [${x.length} more chars]`;
      const out = x.length > max ? `${x.slice(0, max)}… [${x.length - max} more chars]` : x;
      total += out.length;
      return out;
    }
    if (Array.isArray(x)) return x.map(walk);
    if (x !== null && typeof x === "object") {
      const o: Record<string, unknown> = {};
      for (const [k, val] of Object.entries(x)) o[k] = walk(val);
      return o;
    }
    return x;
  };
  return walk(v) as T;
}
