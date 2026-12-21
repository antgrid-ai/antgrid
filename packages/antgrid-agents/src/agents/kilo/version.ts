import { toolSpawnArgs } from "../windows-argv";

export type KiloLine = "v1" | "v2";

/**
 * Kilo 7.x keeps OpenCode 1.x's store and flags; Kilo 2 is a rebase onto
 * OpenCode 2 (`--standalone`, `OPENCODE_DB`, its own `kilo2/` data dir). The
 * prerelease reports `0.0.0-v2-<build>`, which no `>=2.0.0` range accepts, so
 * the line comes from the tag; a stable 2.x number is the other spelling. Kilo
 * 7.x cannot collide with either.
 */
export function kiloLineOf(version: string | undefined): KiloLine {
  if (!version) return "v1";
  return /^0\.0\.0-v2-\d+/.test(version) || /^2\.\d+\.\d+/.test(version) ? "v2" : "v1";
}

/** `kilo2 v0.0.0-v2-393`, `kilo 7.8.27` or a bare `7.8.27`; banners above it are ignored. */
export function parseKiloVersion(output: string | undefined): string | undefined {
  const lines = (output ?? "").trim().split(/\r?\n/);
  for (let i = lines.length - 1; i >= 0; i--) {
    const match = lines[i]!.trim().match(/^(?:kilo2?\s+)?v?(\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?)$/i);
    if (match) return match[1];
  }
  return undefined;
}

export function requireKiloV2(version: string | undefined): void {
  if (kiloLineOf(version) !== "v2") {
    throw new Error(`Kilo 2 is required${version ? ` (found ${version})` : ""}.`);
  }
}

/**
 * The installed line, decided once per command and re-read every few minutes so
 * an upgrade reaches a running host. Synchronous because the headless argv
 * builder is: the answer chooses between `--standalone` (which Kilo 7.x
 * rejects) and none. An unreadable install counts as v1, today's behaviour.
 */
const LINE_TTL_MS = 10 * 60_000;
const lines = new Map<string, { at: number; line: KiloLine }>();
let probe: (command: string) => string | undefined = probeVersionSync;

export function installedKiloLine(command = "kilo"): KiloLine {
  const cached = lines.get(command);
  if (cached && Date.now() - cached.at < LINE_TTL_MS) return cached.line;
  const line = kiloLineOf(parseKiloVersion(probe(command)));
  lines.set(command, { at: Date.now(), line });
  return line;
}

/** Test seam; undefined restores the real probe. Always clears the cache. */
export function setKiloVersionProbe(next?: (command: string) => string | undefined): void {
  probe = next ?? probeVersionSync;
  lines.clear();
}

function probeVersionSync(command: string): string | undefined {
  try {
    const launch = toolSpawnArgs(command, ["--version"], process.env);
    const result = Bun.spawnSync(launch.cmd, {
      env: launch.env, stdin: "ignore", stdout: "pipe", stderr: "ignore", timeout: 10_000,
    });
    return result.exitCode === 0 ? result.stdout.toString() : undefined;
  } catch {
    return undefined;
  }
}
