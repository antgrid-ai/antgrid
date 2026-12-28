import { homedir } from "node:os";
import { isAbsolute, join } from "node:path";
import type { KiloLine } from "./version";

/**
 * Mirrors opencode's db-read.ts resolution with Kilo's names. Kilo 7.x: KILO_DB
 * is used as-is when absolute and resolves under the data dir when bare. Kilo 2
 * ignores KILO_DB; it reads KILO2_DB ahead of OPENCODE_DB and keeps
 * `kilo2-v2.db` under `kilo2/`.
 * `:memory:` has no file to read, so it resolves to undefined. Channel-suffixed
 * DBs are out of scope, as for opencode.
 */
export function resolveKiloDbPath(env: NodeJS.ProcessEnv = process.env, line: KiloLine = "v1"): string | undefined {
  const dataDir = join(env.XDG_DATA_HOME || join(homedir(), ".local", "share"), line === "v2" ? "kilo2" : "kilo");
  const override = line === "v2" ? env.KILO2_DB || env.OPENCODE_DB : env.KILO_DB;
  if (override === ":memory:") return undefined;
  if (override) return isAbsolute(override) ? override : join(dataDir, override);
  return join(dataDir, line === "v2" ? "kilo2-v2.db" : "kilo.db");
}
