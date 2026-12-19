import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

// A suite launched from an Antgrid terminal inherits that terminal's identity,
// which hooks and the MCP server stamp onto every payload a test asserts on.
for (const key of ["ANTGRID_RUN_ID", "ANTGRID_TERMINAL_ID", "ANTGRID_API_PORT"]) {
  delete process.env[key];
}

// Tests that need their own state dir set and restore ANTGRID_DIR themselves.
// Every other test falls through to this one, never to an inherited value or
// the home default: a dev bridge's terminal exports its own dir, and the
// default is the installed app's, and a test that starts the API server writes
// then deletes `api.port` in whichever it resolves.
const suiteDir = mkdtempSync(join(tmpdir(), "antgrid-bridge-tests-"));
process.env.ANTGRID_DIR = suiteDir;
process.on("exit", () => {
  try {
    rmSync(suiteDir, { recursive: true, force: true });
  } catch {
    // A handle still open on Windows must not fail the run; the OS reclaims temp.
  }
});
