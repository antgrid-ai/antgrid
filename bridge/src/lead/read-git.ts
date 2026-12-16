// The Lead's `read_git` tool: one read-only git command, from an allowlist, in the
// project folder or one worker's copy. The Lead agent decides what the output
// means; nothing here judges it.
//
// Worker copies share the project's `.git/config`, and a worker can write its
// own git admin directory, so any config-driven program (fsmonitor, an external
// diff, textconv, clean/smudge filters, gpg, credential and ssh helpers) would
// run as the user, outside the vendor's sandbox. Every such vector is switched
// off here. Containment beyond that is the vendors' job, not ours.

import { spawnGit } from "../git-spawn";
import {
  LeadRefusal,
  READ_GIT_OUTPUT_MAX,
  READ_GIT_REMOTE_TIMEOUT_MS,
  READ_GIT_STDERR_MAX,
  READ_GIT_TIMEOUT_MS,
} from "./contracts";
import { resolveLeadRoot, type LeadReadRoots } from "./read-tools";

export interface ReadGitResult {
  exitCode: number | null;
  stdout: string;
  stderr: string;
  truncated: boolean;
  timedOut: boolean;
}

const NO_HOOKS = process.platform === "win32" ? "NUL" : "/dev/null";

/** Global config that cannot execute or write. The Lead's arguments always come
 *  after the subcommand, so no global option (`-C`, `--git-dir`, `-c`,
 *  `--exec-path`) can be smuggled in ahead of these. */
const HARDEN = [
  "-c", "core.fsmonitor=false",
  "-c", `core.hooksPath=${NO_HOOKS}`,
  "-c", "diff.external=",
  "-c", "core.pager=cat",
  "-c", "color.ui=never",
  "-c", "log.showSignature=false",
  // An empty program cannot be spawned ("cannot spawn"), so a signature check fails instead of
  // running whatever the repository's config names.
  "-c", "gpg.program=",
  "-c", "gpg.ssh.program=",
  "-c", "gpg.x509.program=",
  // Config can default a format or sort to one that verifies signatures.
  "-c", "format.pretty=medium",
  "-c", "branch.sort=refname",
  // A submodule is its own repository with its own config, which none of the overrides above reach.
  "-c", "diff.submodule=short",
  "-c", "submodule.recurse=false",
  "--no-pager",
];

/** A remote is reached only through a named remote's own URL, never a transport that runs a program. */
const REMOTE_HARDEN = [
  "-c", "protocol.file.allow=never",
  "-c", "protocol.ext.allow=never",
  // `core.gitProxy` runs a program for a git:// remote; only the transports ls-remote needs stay open.
  "-c", "protocol.allow=never",
  "-c", "protocol.https.allow=always",
  "-c", "protocol.http.allow=always",
  "-c", "protocol.ssh.allow=always",
  "-c", "core.askPass=",
  "-c", "core.sshCommand=ssh",
  "-c", "credential.helper=",
];

const FORCED_DIFF = ["--no-ext-diff", "--no-textconv", "--no-color"];
/** Git recurses into a gitlink and runs that repository's own config (filters, textconv). */
const NO_SUBMODULES = ["--ignore-submodules=all"];
const SUBMODULE_SUBCOMMANDS: ReadonlySet<string> = new Set(["status", "diff", "log", "show"]);

const refuse = (message: string): never => {
  throw new LeadRefusal("GIT_COMMAND_REFUSED", message);
};

const SIGNATURE_FORMAT = /%G|%\(signature/i;
const isDigits = (v: string) => /^\d{1,6}$/.test(v);
const anyValue = (v: string) => v.length > 0;
const BUILTIN_PRETTY = new Set(["oneline", "short", "medium", "full", "fuller", "reference", "email", "raw"]);
/** An alias name (`pretty.<alias>` in config) cannot contain `%`, so a value with one, or an explicit
 *  `format:`/`tformat:` prefix, is a literal format; anything else must be a built-in name. */
const formatValue = (v: string) =>
  v.length > 0 &&
  !SIGNATURE_FORMAT.test(v) &&
  (BUILTIN_PRETTY.has(v) || /^t?format:/.test(v) || v.includes("%"));
const sortValue = (v: string) => v.length > 0 && !/signature/i.test(v);

interface Rules {
  /** Flags that take no value, matched exactly. */
  bare: readonly string[];
  /** Flags that take one value, as `--name=value` or `--name value`. */
  valued: Readonly<Record<string, (v: string) => boolean>>;
  /** Flags with a value glued on (`-U3`, `-5`), matched whole. */
  glued: readonly RegExp[];
  /** Refused with a reason of their own, so the Lead learns why. */
  named: Readonly<Record<string, string>>;
}

const LOG_BARE = [
  "--oneline", "--graph", "--decorate", "--stat", "--name-only", "--name-status", "-p", "--patch", "--first-parent",
  "--merges", "--no-merges", "--all", "--branches", "--left-right", "--reverse", "--abbrev-commit",
];
const LOG_VALUED: Rules["valued"] = {
  "-n": isDigits,
  "--max-count": isDigits,
  "--format": formatValue,
  "--pretty": formatValue,
  "--since": anyValue,
  "--until": anyValue,
  "--author": anyValue,
  "--grep": anyValue,
  "--date": anyValue,
};
const DIFF_NAMED = {
  "--output": "read_git never writes a file.",
  "--ext-diff": "read_git never runs an external diff program.",
  "--textconv": "read_git never runs a text conversion program.",
  "--no-index": "read_git compares git objects and the work tree, not arbitrary files.",
};

const RULES: Readonly<Record<string, Rules>> = {
  log: { bare: LOG_BARE, valued: LOG_VALUED, glued: [/^-\d{1,6}$/, /^-n\d{1,6}$/], named: DIFF_NAMED },
  show: { bare: LOG_BARE, valued: LOG_VALUED, glued: [/^-\d{1,6}$/, /^-n\d{1,6}$/], named: DIFF_NAMED },
  branch: {
    bare: ["--list", "-a", "-r", "-v", "-vv", "--show-current"],
    valued: {
      "--contains": anyValue,
      "--no-contains": anyValue,
      "--merged": anyValue,
      "--no-merged": anyValue,
      "--points-at": anyValue,
      "--sort": sortValue,
      "--format": formatValue,
    },
    glued: [],
    named: {},
  },
  "rev-parse": {
    bare: ["--verify", "-q", "--quiet", "--short", "--abbrev-ref", "--symbolic-full-name", "--show-toplevel", "--is-inside-work-tree"],
    valued: {},
    glued: [/^--short=\d{1,2}$/],
    named: {},
  },
  "merge-base": {
    bare: ["--is-ancestor", "--all", "--fork-point", "--octopus"],
    valued: {},
    glued: [],
    named: {},
  },
  status: {
    bare: ["--porcelain", "-s", "--short", "-b", "--branch", "-z"],
    valued: {},
    glued: [/^--porcelain=v[12]$/, /^-u(no|normal|all)?$/, /^--untracked-files=(no|normal|all)$/],
    named: {},
  },
  diff: {
    bare: ["--stat", "--shortstat", "--numstat", "--name-only", "--name-status", "--cached", "--staged", "--merge-base", "-M"],
    valued: { "--unified": isDigits, "--diff-filter": anyValue },
    glued: [/^-U\d{1,4}$/, /^-M\d{1,3}%?$/],
    named: DIFF_NAMED,
  },
  "ls-remote": {
    bare: ["--heads", "--tags", "--refs", "-q"],
    valued: {},
    glued: [],
    named: {
      "--upload-pack": "read_git never runs a program on the remote.",
      "--exec": "read_git never runs a program on the remote.",
      "-u": "read_git never runs a program on the remote.",
      "--get-url": "read_git does not print remote URLs.",
      "-o": "read_git sends no server options.",
      "--server-option": "read_git sends no server options.",
    },
  },
};

/** Subcommands run with the shorter network deadline and the extra hardening. */
const REMOTE_SUBCOMMANDS: ReadonlySet<string> = new Set(["ls-remote"]);
/** Subcommands that print patches and so can reach diff drivers. */
const DIFF_SUBCOMMANDS: ReadonlySet<string> = new Set(["log", "show", "diff"]);

/** A path that leaves the repository: `git diff a b` falls back to comparing two files on disk when one is outside it. */
function leavesRepository(arg: string): boolean {
  if (/^([a-zA-Z]:[\\/]|[\\/]|~)/.test(arg)) return true;
  // Git for Windows reads `C:x` and `C:../x` as outside the work tree too, whatever the separator.
  if (process.platform === "win32" && /^[a-zA-Z]:/.test(arg)) return true;
  return arg.split(/[\\/]/).some((seg) => seg === "..");
}

interface Parsed {
  flags: string[];
  positionals: string[];
}

function parseArgs(sub: string, rules: Rules, args: readonly string[]): Parsed {
  const flags: string[] = [];
  const positionals: string[] = [];
  let afterDashes = false;
  for (let i = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg.includes("\0")) refuse("An argument contains a NUL character.");
    if (afterDashes || !arg.startsWith("-") || arg === "-") {
      positionals.push(arg);
      continue;
    }
    if (arg === "--") {
      afterDashes = true;
      flags.push(arg);
      continue;
    }
    const named = rules.named[arg.split("=")[0]!];
    if (named !== undefined) refuse(`${arg.split("=")[0]} is not allowed in git ${sub}: ${named}`);
    if (rules.bare.includes(arg)) {
      flags.push(arg);
      continue;
    }
    if (rules.glued.some((re) => re.test(arg))) {
      flags.push(arg);
      continue;
    }
    const eq = arg.indexOf("=");
    const name = eq < 0 ? arg : arg.slice(0, eq);
    const check = Object.hasOwn(rules.valued, name) ? rules.valued[name] : undefined;
    if (check === undefined) refuse(`${name} is not allowed in git ${sub}.`);
    if (eq >= 0) {
      if (!check!(arg.slice(eq + 1))) refuse(`The value of ${name} is not allowed in git ${sub}.`);
      flags.push(arg);
      continue;
    }
    // `branch --contains` may stand alone (it defaults to HEAD), so a following flag is not its value.
    const next = args[i + 1];
    if (next !== undefined && !next.startsWith("-")) {
      if (!check!(next)) refuse(`The value of ${name} is not allowed in git ${sub}.`);
      flags.push(arg, next);
      i++;
    } else if (name === "-n" || name === "--max-count" || name === "--format" || name === "--pretty" || name === "--unified") {
      refuse(`${name} needs a value.`);
    } else {
      flags.push(arg);
    }
  }
  for (const p of positionals) {
    if (leavesRepository(p) && sub !== "ls-remote") refuse("A path outside the repository is not allowed.");
  }
  return { flags, positionals };
}

/** Runs git with both streams capped; a stream past its cap, or a run past its deadline, is cut off and reported, never awaited. */
async function runBounded(cwd: string, args: string[], timeoutMs: number): Promise<ReadGitResult> {
  const proc = spawnGit(cwd, args);
  const out: Uint8Array[] = [];
  const err: Uint8Array[] = [];
  let truncated = false;
  let timedOut = false;

  const drain = async (stream: ReadableStream<Uint8Array>, sink: Uint8Array[], cap: number): Promise<void> => {
    const reader = stream.getReader();
    let total = 0;
    try {
      for (;;) {
        const { done, value } = await reader.read();
        if (done) return;
        const room = cap - total;
        if (value.byteLength > room) {
          if (room > 0) sink.push(value.subarray(0, room));
          truncated = true;
          proc.kill();
          return;
        }
        sink.push(value);
        total += value.byteLength;
      }
    } finally {
      reader.cancel().catch(() => undefined);
    }
  };

  const finished = Promise.all([
    drain(proc.stdout, out, READ_GIT_OUTPUT_MAX),
    drain(proc.stderr, err, READ_GIT_STDERR_MAX),
    proc.exited,
  ]).then(([, , code]) => code as number | null);
  finished.catch(() => undefined);

  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<"deadline">((resolve) => {
    timer = setTimeout(() => {
      timedOut = true;
      proc.kill();
      resolve("deadline");
    }, timeoutMs);
  });
  const won = await Promise.race([finished, deadline]);
  clearTimeout(timer);
  const decode = (chunks: Uint8Array[]) => new TextDecoder().decode(Buffer.concat(chunks));
  return {
    exitCode: won === "deadline" ? null : won,
    stdout: decode(out),
    stderr: decode(err),
    truncated,
    timedOut,
  };
}

/** Each filter driver the repository configures, switched off by name: an empty command is a no-op, and `required=false` keeps git from failing on it. */
async function filterOverrides(cwd: string): Promise<string[]> {
  const r = await runBounded(cwd, [...HARDEN, "config", "--name-only", "--get-regexp", "^filter\\."], READ_GIT_TIMEOUT_MS);
  if (r.timedOut || r.truncated) refuse("The repository's filter settings could not be read.");
  const names = new Set<string>();
  for (const line of r.stdout.split("\n")) {
    const m = /^filter\.(.+)\.(clean|smudge|process|required)$/i.exec(line.trim());
    if (m) names.add(m[1]!);
  }
  const out: string[] = [];
  for (const name of names) {
    if (/[=\r\n]/.test(name)) refuse("A configured filter driver cannot be switched off, so git will not run here.");
    out.push(
      "-c", `filter.${name}.clean=`,
      "-c", `filter.${name}.smudge=`,
      "-c", `filter.${name}.process=`,
      "-c", `filter.${name}.required=false`,
    );
  }
  return out;
}

async function remoteNames(cwd: string): Promise<string[]> {
  const r = await runBounded(cwd, [...HARDEN, "remote"], READ_GIT_TIMEOUT_MS);
  return r.stdout.split("\n").map((l) => l.trim()).filter((l) => l.length > 0);
}

export async function readGit(
  roots: LeadReadRoots,
  input: { args: string[]; workerId?: string },
): Promise<ReadGitResult> {
  const [sub, ...rest] = input.args;
  const rules = sub === undefined ? undefined : Object.hasOwn(RULES, sub) ? RULES[sub] : undefined;
  if (sub === undefined || rules === undefined) {
    return refuse(`git ${sub?.slice(0, 40) ?? ""} is not available. read_git runs log, show, branch, rev-parse, merge-base, status, diff and ls-remote.`);
  }
  const { flags, positionals } = parseArgs(sub, rules, rest);
  if (sub === "branch" && positionals.length > 0 && !flags.includes("--list")) {
    refuse("git branch with a name creates a branch. Add --list to match branches by pattern.");
  }

  const root = await resolveLeadRoot(roots, input.workerId);
  const cwd = root.real;

  if (sub === "ls-remote" && positionals.length > 0) {
    const remotes = await remoteNames(cwd);
    if (!remotes.includes(positionals[0]!)) refuse("ls-remote takes the name of a configured remote, not an address.");
  }

  // Known limit of best-effort containment: a worker writing the shared config between this
  // listing and the command below is not caught.
  const filters = await filterOverrides(cwd);
  const remote = REMOTE_SUBCOMMANDS.has(sub);
  const argv = [
    ...HARDEN,
    ...filters,
    ...(remote ? REMOTE_HARDEN : []),
    sub,
    ...(DIFF_SUBCOMMANDS.has(sub) ? FORCED_DIFF : []),
    ...(SUBMODULE_SUBCOMMANDS.has(sub) ? NO_SUBMODULES : []),
    ...rest,
  ];
  return runBounded(cwd, argv, remote ? READ_GIT_REMOTE_TIMEOUT_MS : READ_GIT_TIMEOUT_MS);
}
