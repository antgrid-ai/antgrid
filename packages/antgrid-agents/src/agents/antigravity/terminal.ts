import { realpathSync } from "node:fs";
import { isAbsolute, relative, sep } from "node:path";
import { agentHost, processGroupSpawn } from "../../host";
import { prepareCliTerminalLaunch, type PreparedTerminalLaunch, type TerminalLaunchRequest } from "../terminal-launch";
import { toolSpawnArgs } from "../windows-argv";

type ReadHelp = (command: string, request: TerminalLaunchRequest) => Promise<string>;

/**
 * agy asks for workspace trust in every folder it has not seen, which is every
 * managed copy. `--settings` answers it for this process alone: agy never
 * writes the value to the user's settings.json, not even when the user saves
 * another setting from inside that session.
 *
 * Any other folder is the user's own to trust, so it launches untouched.
 */
export function prepareAntigravityTerminal(
  request: TerminalLaunchRequest,
  readHelp: ReadHelp = runHelp,
): PreparedTerminalLaunch | Promise<PreparedTerminalLaunch> {
  const folders = managedLaunchFolders(request);
  if (!folders) return prepareCliTerminalLaunch(request);
  return (async () => {
    const command = request.tool ? "agy" : request.configured.command;
    const help = await readHelp(command, request).catch(() => "");
    // Only a probe that failed by itself falls back to a plain launch.
    request.signal.throwIfAborted();
    if (!offersSessionSettings(help)) return prepareCliTerminalLaunch(request);
    // Leading, because agy honours only the last `--settings`: one the user
    // passes must win whole rather than be dropped for ours.
    return prepareCliTerminalLaunch(request, undefined, ["--settings", JSON.stringify({ trustedWorkspaces: folders })]);
  })();
}

/**
 * agy older than 1.4.12 has no such option and exits with its usage text when
 * given it. The binary's own answer is asked for on every launch instead of a
 * version being compared or cached: agy updates itself between launches.
 */
export function offersSessionSettings(help: string): boolean {
  return /^\s*--settings\s/m.test(help);
}

/**
 * agy compares trust with the exact folder it starts in, so a parent's entry
 * does not cover it, and on POSIX it may see that folder with links resolved.
 * A working directory whose real path leaves the copy, through a link the
 * repository carries, is not Antgrid's to trust.
 */
function managedLaunchFolders({ managedCopy, cwd }: TerminalLaunchRequest): string[] | undefined {
  if (!managedCopy) return undefined;
  try {
    const real = realpathSync.native(cwd);
    const inside = relative(realpathSync.native(managedCopy), real);
    if (inside === ".." || inside.startsWith(`..${sep}`) || isAbsolute(inside)) return undefined;
    return [...new Set([cwd, real])];
  } catch {
    return undefined;
  }
}

/** A wrapper script's child outlives the wrapper and keeps the output pipes
 *  open, so the read is raced against the stop signal and the whole process
 *  tree is killed, not only the process started here. */
export async function runHelp(command: string, request: TerminalLaunchRequest, timeoutMs = 10_000): Promise<string> {
  request.signal.throwIfAborted();
  const host = agentHost();
  // Only Windows needs the resolved path, for a .cmd shim. Elsewhere a version
  // manager's link picks the tool by the name it is called with.
  const launch = process.platform === "win32"
    ? toolSpawnArgs(command, ["--help"], process.env)
    : { cmd: [command, "--help"], env: process.env };
  const proc = Bun.spawn(launch.cmd, {
    cwd: request.cwd, env: launch.env, ...processGroupSpawn(),
    stdin: "ignore", stdout: "pipe", stderr: "pipe",
  });
  let finished = false;
  let termination: Promise<void> | undefined;
  const terminate = () => finished ? Promise.resolve() : termination ??= host.killChildTree(proc);
  request.scope.registerCleanup(terminate);
  const stop = AbortSignal.any([request.signal, AbortSignal.timeout(timeoutMs)]);
  let onStop!: () => void;
  const stopped = new Promise<never>((_, reject) => {
    onStop = () => reject(stop.reason);
    stop.addEventListener("abort", onStop, { once: true });
  });
  // agy prints its usage on stderr.
  const output = Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
  try {
    const [stdout, stderr] = await Promise.race([output, stopped]);
    finished = true;
    return `${stdout}\n${stderr}`;
  } finally {
    stop.removeEventListener("abort", onStop);
    output.catch(() => {});
    void terminate().catch(() => {});
  }
}
