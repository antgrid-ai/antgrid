import { prepareCliTerminalLaunch, type PreparedTerminalLaunch, type TerminalLaunchRequest } from "../terminal-launch";
import { OPENCODE_STANDALONE } from "../opencode/terminal";
import { installedKiloLine } from "./version";

/**
 * Kilo 7.x hands both the TUI and `kilo run` to a running `kilo daemon` unless
 * this is set. The daemon keeps its own environment, so an attached session
 * loses the identity plugin and the MCP servers, and a naming run ignores
 * `KILO_DB=:memory:` and lands in the user's real store. Kilo 2 does not read
 * it and takes `--standalone` instead.
 */
export const KILO_NO_DAEMON_ENV = { KILO_NO_DAEMON: "1" } as const;

/**
 * Kilo 2 starts or joins the user's shared background service unless told to
 * run `--standalone`, and that service would carry this terminal's MCP identity
 * to every later session. Kilo 7.x rejects the flag, so it is added only on the
 * 2.x line.
 */
export function prepareKiloTerminal(request: TerminalLaunchRequest): PreparedTerminalLaunch {
  const command = request.tool ? "kilo" : request.configured.command;
  const prepared = prepareCliTerminalLaunch(request);
  const launch = { ...prepared, env: { ...prepared.env, ...KILO_NO_DAEMON_ENV } };
  if (installedKiloLine(command) !== "v2") return launch;
  if (launch.invocationKind === "exec") return { ...launch, args: [OPENCODE_STANDALONE, ...launch.args] };
  // A shell line starts with the program; the flag goes right after it.
  if (launch.command.startsWith(command)) {
    return { ...launch, command: `${command} ${OPENCODE_STANDALONE}${launch.command.slice(command.length)}` };
  }
  throw new Error("Kilo 2 must run with --standalone, and it could not be added to this launch.");
}
