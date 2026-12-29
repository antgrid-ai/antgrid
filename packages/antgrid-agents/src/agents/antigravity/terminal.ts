import { realpathSync } from "node:fs";
import { isAbsolute, relative, sep } from "node:path";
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
    if (!offersSessionSettings(await readHelp(command, request).catch(() => ""))) return prepareCliTerminalLaunch(request);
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

async function runHelp(command: string, request: TerminalLaunchRequest): Promise<string> {
  const launch = toolSpawnArgs(command, ["--help"], process.env);
  const proc = Bun.spawn(launch.cmd, {
    cwd: request.cwd, env: launch.env, signal: request.signal, timeout: 10_000,
    stdin: "ignore", stdout: "pipe", stderr: "pipe",
  });
  // agy prints its usage on stderr.
  const [stdout, stderr] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
  return `${stdout}\n${stderr}`;
}
