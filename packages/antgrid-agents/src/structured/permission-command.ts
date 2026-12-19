// SPDX-License-Identifier: MPL-2.0

/** = the bridge's COMMAND_MAX: the payload schema caps `command` at this. */
export const PERMISSION_COMMAND_MAX = 500;
/** The payload schema caps `cwd` at this. */
export const PERMISSION_CWD_MAX = 1000;
/** The longest reason the user may give with a Deny. */
export const PERMISSION_NOTE_MAX = 2000;

/** The refusal a vendor that takes text with a deny hands its model. */
export function denyMessage(note?: string): string {
  return note ? `The user denied this and said: ${note}` : "denied by user";
}

/** False for CR, LF and every other control character except TAB: a multi-line command
 *  never counts as one command. The bridge re-exports this as isSingleLineCommand. */
export function isSingleLineCommandText(s: string): boolean {
  return !/[\x00-\x08\x0a-\x1f\x7f]/.test(s);
}

const SAFE_ARGV = /^[A-Za-z0-9_.\/:=@%+,-]+$/;

export type PermissionCommand = { command: string; commandExact: boolean };

export function shellCommandText(text: unknown): PermissionCommand | undefined {
  if (typeof text !== "string" || text.trim() === "") return undefined;
  return {
    command: text.slice(0, PERMISSION_COMMAND_MAX),
    // A truncated command is never exact.
    commandExact: text.length <= PERMISSION_COMMAND_MAX && isSingleLineCommandText(text),
  };
}

/** Joining an argv loses its quoting, so only an argv of plain words is exact. */
export function codexCommandText(argv: unknown): PermissionCommand | undefined {
  if (!Array.isArray(argv) || argv.length === 0 || !argv.every((a) => typeof a === "string")) return undefined;
  const joined = argv.join(" ");
  return {
    command: joined.slice(0, PERMISSION_COMMAND_MAX),
    commandExact: joined.length <= PERMISSION_COMMAND_MAX && argv.every((a) => SAFE_ARGV.test(a)),
  };
}
