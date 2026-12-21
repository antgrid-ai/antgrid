import { spawnSync } from "node:child_process";
import { statSync } from "node:fs";
import { resolveToolLaunchPath } from "../launch-path";
import { logger } from "../../host";
import { runningUnderTest } from "../test-runner";

const log = logger.child({ component: "agent-launch" });

// `--no-daemon` first appears in codex 0.156.0 (0.155.1's top-level, `resume`
// and `fork` --help all lack it; 0.156.0's all list it) — measured against the
// npm builds. An older CLI rejects the unknown flag and exits, so the flag is
// passed only when the binary's own --help names it instead of comparing
// versions: that also covers a build that drops it again.
//
// Unlike the cursor-agent probe, an inconclusive read means "unsupported": a
// missing flag only costs the "shared background server" banner, whereas a flag
// the CLI rejects kills every spawn.
const FLAG = "--no-daemon";

// Keyed by the binary's path and mtime: `codex update` replaces the file in
// place while the bridge keeps running, and the next launch must see the new build.
const cache = new Map<string, boolean>();
let override: string | null | undefined;

function supports(helpText: string | null): boolean {
  return helpText !== null && helpText.includes(FLAG);
}

function probe(): boolean {
  if (override !== undefined) return supports(override);
  // A real codex writes into ~/.codex even for --help; tests set the text with overrideCodexHelp.
  if (runningUnderTest()) return false;
  try {
    const bin = resolveToolLaunchPath("codex");
    let key = bin;
    try { key = `${bin}:${statSync(bin).mtimeMs}`; } catch { /* bare command name: key by name */ }
    const cached = cache.get(key);
    if (cached !== undefined) return cached;
    const res = spawnSync(bin, ["--help"], { timeout: 3000, encoding: "utf8" });
    const result = supports(`${res.stdout ?? ""}\n${res.stderr ?? ""}`);
    cache.set(key, result);
    return result;
  } catch (err) {
    log.warn("codex --help probe failed, omitting %s: %s", FLAG, err);
    return false;
  }
}

/** Test seam: a string stands in for `--help`, `null` for an inconclusive probe, `undefined` re-arms the real read. */
export function overrideCodexHelp(text: string | null | undefined): void {
  override = text;
}

/** `--no-daemon` when the installed codex lists it, else nothing. */
export function codexNoDaemonArgs(): string[] {
  return probe() ? [FLAG] : [];
}
