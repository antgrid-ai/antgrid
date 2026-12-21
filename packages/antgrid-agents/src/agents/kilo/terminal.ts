import { prepareCliTerminalLaunch, type PreparedTerminalLaunch, type TerminalLaunchRequest } from "../terminal-launch";
import { OPENCODE_STANDALONE } from "../opencode/terminal";
import { installedKiloLine } from "./version";

/**
 * Kilo 2 starts or joins the user's shared background service unless told to
 * run `--standalone`, and that service would carry this terminal's MCP identity
 * to every later session. Kilo 7.x rejects the flag, so it is added only on the
 * 2.x line.
 */
export function prepareKiloTerminal(request: TerminalLaunchRequest): PreparedTerminalLaunch {
  const command = request.tool ? "kilo" : request.configured.command;
  const launch = prepareCliTerminalLaunch(request);
  if (installedKiloLine(command) !== "v2") return launch;
  if (launch.invocationKind === "exec") return { ...launch, args: [OPENCODE_STANDALONE, ...launch.args] };
  // A shell line starts with the program; the flag goes right after it.
  if (launch.command.startsWith(command)) {
    return { ...launch, command: `${command} ${OPENCODE_STANDALONE}${launch.command.slice(command.length)}` };
  }
  throw new Error("Kilo 2 must run with --standalone, and it could not be added to this launch.");
}
