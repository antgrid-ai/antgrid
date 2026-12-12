import {
  codexCommandText as agentCodexCommandText,
  isSingleLineCommandText,
} from "antgrid-agents/structured/permission-command";

// One predicate for "is this one command": the agents package owns it so the
// driver that reads a vendor's prompt and the bridge that matches it agree.
export { isSingleLineCommandText as isSingleLineCommand } from "antgrid-agents/structured/permission-command";

/** Trim and collapse runs of space/tab. Quotes are never stripped: `a "b"` and `a b` differ. */
export function normalizeCommand(s: string): string {
  return s.trim().replace(/[ \t]+/g, " ");
}

/** Exact equality after whitespace normalisation, never a prefix or a superset.
 *  A multi-line text equals nothing, or "git merge\ndevelopment" would match
 *  "git merge development" and run two commands. */
export function commandsEqual(a: string, b: string): boolean {
  return isSingleLineCommandText(a) && isSingleLineCommandText(b) && normalizeCommand(a) === normalizeCommand(b);
}

/** Joining an argv loses its quoting, so only an argv of plain words is exact. */
export function codexCommandText(argv: readonly string[]): { command: string; exact: boolean } {
  const text = agentCodexCommandText([...argv]);
  return text ? { command: text.command, exact: text.commandExact } : { command: "", exact: false };
}
