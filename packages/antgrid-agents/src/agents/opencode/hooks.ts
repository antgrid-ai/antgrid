import { basename, dirname, join } from "node:path";
import { pathToFileURL } from "node:url";
import { atomicWriteFile } from "../../atomic-file";
import { logger } from "../../host";
import { bundledPluginPath } from "../../plugin-root";
import { NO_INJECTION, NO_OBSERVATION } from "../launch-inject";
import type { HookPost } from "../hook-posts";
import type { HookInjectCtx, LaunchAugmentation } from "../types";
import { nativeNotificationsEnv } from "./native-notifications";

const log = logger.child({ component: "agent-launch" });

const PLUGIN_CONFIG = "opencode-session-namer.json";

function writeOpencodeConfig(abDir: string): string | null {
  let pluginUrl: string;
  try {
    // Resolved AND existence-checked before the write. A config naming a plugin
    // file that is not there writes fine, spawns fine, and simply never loads;
    // there is no later signal, so the missing asset has to be caught here.
    pluginUrl = pathToFileURL(dirname(bundledPluginPath(abDir, "opencode", "plugin.ts"))).href;
  } catch (err) {
    // Distinct from the write failure below, and at error level: this one is a
    // packaging bug in our own build, not a condition on the user's machine.
    log.error("bundled opencode plugin missing, skipping session-namer config: %s", err);
    return null;
  }
  try {
    const path = join(abDir, "agents", PLUGIN_CONFIG);
    atomicWriteFile(path, JSON.stringify({ plugins: [pluginUrl] }, null, 2));
    return path;
  } catch (err) {
    log.warn("failed to write opencode session-namer config: %s", err);
    return null;
  }
}

/** Chat draws no terminal, so it has nothing to notify through. */
function withoutPlugin(mode: HookInjectCtx["mode"]): LaunchAugmentation {
  return mode === "chat" ? NO_INJECTION : { ...NO_INJECTION, env: nativeNotificationsEnv() };
}

export function inject({ abDir, mode, memoryRegistered }: HookInjectCtx): LaunchAugmentation {
  const inherited = process.env.OPENCODE_CONFIG;
  // A bridge started from inside an Antgrid OpenCode terminal inherits that
  // terminal's config, so the plugin is loaded and already reports every turn.
  if (inherited && basename(inherited) === PLUGIN_CONFIG) return NO_INJECTION;
  if (inherited) return withoutPlugin(mode);
  // Chat observes the native stream directly, so the plugin loads only to
  // carry Memory's guidance and pre-approval and runs in a non-reporting mode.
  // With Memory off nothing is injected at all.
  if (mode === "chat" && !memoryRegistered) return NO_INJECTION;
  const cfgPath = writeOpencodeConfig(abDir);
  if (!cfgPath) return withoutPlugin(mode);
  // NO_OBSERVATION: the chat plugin posts no titles or turn events, so the
  // profile's terminal observation must not be claimed for it.
  return mode === "chat"
    ? { args: [], env: { OPENCODE_CONFIG: cfgPath, ANTGRID_OPENCODE_CHAT: "1" }, observation: NO_OBSERVATION }
    : { args: [], env: { OPENCODE_CONFIG: cfgPath } };
}

// Empty on purpose: the injected plugin runs inside opencode's own Bun runtime
// and POSTs to the loopback API itself, so opencode never shells out to
// `bridge hook` and has no event for the runner to allowlist.
export const events = [] as const;

// Empty for the same reason `events` is: the in-runtime plugin posts its own
// turn start (a root session going busy) and turn end (that session going idle)
// straight to /turn-start and /notify + /handler-event, never through
// `bridge hook`. Empty `start` with empty `end` also keeps opencode out of the
// keystroke inference, which the plugin's own start makes unnecessary.
export const turnBoundaryEvents = {
  start: [],
  end: [],
} as const;

// Posted by assets/opencode/plugin.ts from inside opencode's own Bun
// runtime, not by `toPosts` — which is why this list is not derivable from
// `events`.
export const posts = ["/session-title", "/turn-start", "/turn-activity", "/notify", "/handler-event", "/memory/bootstrap"] as const;
export const observation = { notifications: true, titles: true, handler: true, turnStart: true, turnEnd: true, hookAlive: false } as const;

// Unreachable while `events` is empty — hook-runner drops every invocation at
// the allowlist check before dispatch. Present so the profile stays one shape
// across agents, and so adding an event here is the only thing needed to make
// opencode dispatchable.
export async function toPosts(): Promise<HookPost[]> {
  return [];
}
