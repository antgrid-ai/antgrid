import { afterAll } from "bun:test";
import { mkdirSync, mkdtempSync, readdirSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

// A suite launched from an Antgrid terminal inherits that terminal's identity,
// which hooks and the MCP server stamp onto every payload a test asserts on.
for (const key of ["ANTGRID_RUN_ID", "ANTGRID_TERMINAL_ID", "ANTGRID_API_PORT"]) {
  delete process.env[key];
}

// A suite run from an agent's Bash tool inherits SHELL=bash, and every plain test
// terminal then opens Git Bash. Killed while it draws its prompt, that leaves a
// suspended git.exe holding a console host open for good. The desktop app starts
// the bridge without SHELL, so this is also the shell users get.
if (process.platform === "win32") delete process.env.SHELL;

const SUITE_PREFIX = "antgrid-bridge-tests-";
const ABANDONED_AFTER_MS = 24 * 60 * 60 * 1000;

const systemTemp = tmpdir();
const suiteDir = mkdtempSync(join(systemTemp, SUITE_PREFIX));

// Tests that need their own state dir set and restore ANTGRID_DIR themselves.
// Every other test falls through to this one, never to an inherited value or
// the home default: a dev bridge's terminal exports its own dir, and the
// default is the installed app's, and a test that starts the API server writes
// then deletes `api.port` in whichever it resolves.
process.env.ANTGRID_DIR = join(suiteDir, "ab");
mkdirSync(process.env.ANTGRID_DIR);

// Everything a test makes under tmpdir() lands here and goes with the run, so a
// fixture that is never removed, or that Windows would not release, does not
// pile up in the user's temp folder. A sibling of the state dir, not a child:
// a test project must not sit inside Antgrid's own directory.
const suiteTemp = join(suiteDir, "tmp");
mkdirSync(suiteTemp);
for (const key of ["TMPDIR", "TEMP", "TMP"]) process.env[key] = suiteTemp;

function remove(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch {
    // A handle still open on Windows must not fail the run; a later run sweeps it.
  }
}

/** A killed run never reaches afterAll, and a held handle can outlive it. */
function sweepAbandonedRuns(): void {
  for (const name of readdirSync(systemTemp)) {
    if (!name.startsWith(SUITE_PREFIX)) continue;
    const dir = join(systemTemp, name);
    try {
      if (Date.now() - statSync(dir).mtimeMs > ABANDONED_AFTER_MS) remove(dir);
    } catch {
      // Another run swept it first.
    }
  }
}
sweepAbandonedRuns();

// `bun test` never fires "exit"; in a preload, afterAll runs once, after the last file.
afterAll(() => remove(suiteDir));
