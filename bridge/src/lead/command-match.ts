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

export type CommandShell = "posix" | "powershell";

export const MAX_CHAIN_PARTS = 8;

/** Splits only where bash and PowerShell split the same way: top-level `&&` and
 *  `;`. Windows PowerShell 5.1 has no `&&`, but it then fails to parse and runs
 *  nothing, and PowerShell 7 short-circuits like bash, so accepting it is safe
 *  under either edition. Parts keep their quotes so matching sees what the shell
 *  sees. Anything that could run something the split does not show (pipes,
 *  `||`, redirection, substitution, grouping, comments, line breaks) is `null`. */
export function splitChain(
  command: string,
  shell?: CommandShell,
): { parts: string[]; separators: Array<"&&" | ";"> } | null {
  if (!isSingleLineCommandText(command) || !/^[\x20-\x7e\t]*$/.test(command)) return null;
  const parts: string[] = [];
  const separators: Array<"&&" | ";"> = [];
  let start = 0;
  let i = 0;
  const n = command.length;
  const push = (end: number): boolean => {
    const part = command.slice(start, end).trim();
    if (part.length === 0) return false;
    parts.push(part);
    return true;
  };
  while (i < n) {
    const ch = command[i]!;
    if (ch === "'" || ch === '"') {
      const end = command.indexOf(ch, i + 1);
      if (end < 0) return null;
      if (ch === '"' && /[$`\\]/.test(command.slice(i + 1, end))) return null;
      i = end + 1;
      continue;
    }
    if (ch === "&") {
      if (command[i + 1] !== "&") return null;
      if (!push(i)) return null;
      separators.push("&&");
      i += 2;
      start = i;
      continue;
    }
    if (ch === ";") {
      if (!push(i)) return null;
      separators.push(";");
      i++;
      start = i;
      continue;
    }
    if ("|<>(){}$`#".includes(ch)) return null;
    if (ch === "\\") {
      const next = command[i + 1];
      if (shell !== "powershell" || next === "'" || next === '"') return null;
    }
    i++;
  }
  if (!push(n)) return null;
  if (parts.length > MAX_CHAIN_PARTS) return null;
  if (parts.some((p) => p.split(/[ \t]+/).includes("--%"))) return null;
  return { parts, separators };
}
