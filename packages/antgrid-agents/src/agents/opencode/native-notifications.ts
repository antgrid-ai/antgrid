import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { logger } from "../../host";
import { isRecord } from "./mcp";

const log = logger.child({ component: "agent-launch" });

const CLI_CONFIG_CONTENT = "OPENCODE_CLI_CONFIG_CONTENT";

/**
 * Launch env that turns on OpenCode's own terminal notifications (OSC 777,
 * sent while its terminal is unfocused), which are off by default.
 *
 * Only for a terminal running without the Antgrid plugin. With the plugin the
 * bridge drops these as duplicates of its `/notify`, so asking for them would
 * gain nothing and pin the switch in OpenCode's settings for that session.
 *
 * OpenCode merges this variable OVER the user's cli.json, so a choice made
 * there has to be read here: set blindly, it would override an opt-out.
 */
export function nativeNotificationsEnv(): Record<string, string> {
  const content = ownContent(process.env[CLI_CONFIG_CONTENT]);
  if (!content) {
    log.warn("%s is set but is not a JSON object; leaving OpenCode notifications as configured", CLI_CONFIG_CONTENT);
    return {};
  }
  if (choosesNotifications(content) || savedConfigChooses()) return {};
  const attention = isRecord(content.attention) ? content.attention : {};
  return { [CLI_CONFIG_CONTENT]: JSON.stringify({ ...content, attention: { ...attention, notifications: true } }) };
}

/** OpenCode reads this variable as leniently as cli.json: comments and a
 *  trailing comma are accepted. */
function ownContent(value: string | undefined): Record<string, unknown> | null {
  if (!value?.trim()) return {};
  try {
    const parsed: unknown = Bun.JSONC.parse(value);
    return isRecord(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

/** `enabled` is OpenCode 1's master switch. OpenCode 2 ignores it but carries it
 *  into cli.json when it migrates a tui.json, so it still records an opt-out.
 *  A value of the wrong type, such as `"attention": false`, is one too. */
function choosesNotifications({ attention }: Record<string, unknown>): boolean {
  if (attention === undefined) return false;
  if (!isRecord(attention)) return true;
  return attention.notifications !== undefined
    || (attention.enabled !== undefined && attention.enabled !== true);
}

/** A file that is there but cannot be read counts as a choice: what it says is
 *  unknown, and silence is the safer mistake than overriding an opt-out. */
function savedConfigChooses(): boolean {
  const dir = process.env.OPENCODE_CONFIG_DIR
    || join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "opencode");
  // With no cli.json yet, OpenCode builds one from tui.json as it starts.
  for (const name of ["cli.json", "tui.json"]) {
    const path = join(dir, name);
    try {
      const config: unknown = Bun.JSONC.parse(readFileSync(path, "utf8"));
      return !isRecord(config) || choosesNotifications(config);
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code === "ENOENT") continue;
      log.warn("could not read %s; leaving OpenCode notifications as configured: %s", path, err);
      return true;
    }
  }
  return false;
}
