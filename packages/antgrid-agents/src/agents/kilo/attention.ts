import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { logger } from "../../host";
import { injectConfig } from "../config-inject";
import { isRecord } from "../opencode/mcp";

const log = logger.child({ component: "agent-launch" });

/**
 * Launch env that turns on Kilo's own alerts, which are off by default and are
 * the only ones a Kilo terminal has. Kilo loads this file OVER the user's
 * global tui config, so an opt-out saved there has to be read here first.
 */
export function kiloAttentionEnv(abDir: string): Record<string, string> {
  if (userTurnedAlertsOff()) return {};
  return injectConfig("KILO_TUI_CONFIG", abDir, "kilo-tui.json", { attention: { enabled: true } });
}

/**
 * The user-wide folders, in the order Kilo merges them. Those after the first
 * load over our file too, but `notifications: false` alone would still leave
 * the sounds that `enabled` turns on. Project settings are Kilo's to apply.
 */
function userConfigDirs(): string[] {
  const { XDG_CONFIG_HOME, KILO_CONFIG_DIR } = process.env;
  return [
    join(XDG_CONFIG_HOME || join(homedir(), ".config"), "kilo"),
    join(homedir(), ".kilocode"),
    join(homedir(), ".kilo"),
    ...(KILO_CONFIG_DIR ? [KILO_CONFIG_DIR] : []),
  ];
}

function userTurnedAlertsOff(): boolean {
  let attention: Record<string, unknown> = {};
  for (const dir of userConfigDirs()) {
    for (const name of ["tui.json", "tui.jsonc"]) {
      const saved = savedAttention(join(dir, name));
      if (saved === "unknown") return true;
      attention = { ...attention, ...saved };
    }
  }
  // Anything but `true` counts, so a mistyped "false" is still an opt-out.
  return [attention.enabled, attention.notifications].some((value) => value !== undefined && value !== true);
}

/** "unknown" is a choice we can see but not read: staying silent is the safer
 *  mistake than overriding an opt-out. */
function savedAttention(path: string): Record<string, unknown> | "unknown" | undefined {
  try {
    const text = readFileSync(path, "utf8");
    // A file that never names the setting makes no choice, even one we cannot
    // parse (Kilo also substitutes `{env:…}` before parsing).
    if (!text.includes("attention")) return undefined;
    const config: unknown = Bun.JSONC.parse(text);
    if (!isRecord(config)) return "unknown";
    // Kilo also accepts every setting nested under a "tui" key.
    const attention = config.attention ?? (isRecord(config.tui) ? config.tui.attention : undefined);
    if (attention === undefined) return undefined;
    return isRecord(attention) ? attention : "unknown";
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    log.warn("could not read %s; leaving Kilo alerts as configured: %s", path, err);
    return "unknown";
  }
}
