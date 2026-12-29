import { logger } from "../../host";
import { NO_INJECTION } from "../launch-inject";
import { mcpCommands } from "../mcp-commands";
import type { LaunchAugmentation, McpInjectCtx, McpProfile } from "../types";

const log = logger.child({ component: "agent-launch" });

/**
 * opencode and its fork kilo take a whole config as JSON in `<PREFIX>_CONFIG_CONTENT`,
 * deep-merged over the user's global, project and `<PREFIX>_CONFIG` layers, so
 * this channel stays independent of the hook profile's `OPENCODE_CONFIG`, which
 * yields to a user-set value. Verified by `scripts/smoke-opencode-chat.ts`:
 * the entry connects next to a user's own servers, and the child inherits the
 * agent's environment, so no `environment` block is declared.
 *
 * A user who already sets the variable keeps every key of theirs; only
 * the managed servers are added (under `mcp.servers` when `serversLayout` is
 * set and their config already uses OpenCode 2's native layout).
 * A value that is not a JSON object cannot be merged
 * into, and replacing it would discard what they wrote, so nothing is injected.
 */
export function opencodeFamilyMcp(envVar: string, { serversLayout = false } = {}): McpProfile {
  return {
    inject(ctx: McpInjectCtx): LaunchAugmentation {
      const base = ownConfig(process.env[envVar]);
      if (!base) {
        log.warn("%s is set but is not a JSON object; not adding the antgrid MCP server", envVar);
        return NO_INJECTION;
      }
      const existing = isRecord(base.mcp) ? base.mcp : {};
      const managed = Object.fromEntries(mcpCommands(ctx).map(([name, command]) => [name,
        { type: "local", command: [command.binary, ...command.preargs] },
      ]));
      const mcp = serversLayout && ("servers" in existing || "timeout" in existing)
        ? { ...existing, servers: { ...(isRecord(existing.servers) ? existing.servers : {}), ...managed } }
        : { ...existing, ...managed };
      return { args: [], env: { [envVar]: JSON.stringify({ ...base, mcp }) } };
    },
  };
}

export function isRecord(value: unknown): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

export function ownConfig(value: string | undefined): Record<string, unknown> | null {
  if (!value || !value.trim()) return {};
  try {
    const parsed: unknown = JSON.parse(value);
    return isRecord(parsed) ? parsed : null;
  } catch {
    return null;
  }
}
