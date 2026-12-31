// Thin accessor over the agent registry (./agents/registry), in the same spirit
// as known-agents.ts / agent-resume.ts: one concern, one file, no per-agent
// knowledge of its own.

import { AGENTS } from "./agent-runtime";
import { leadEnabled } from "./lead/enabled";
import type { AgentKey, AgentSpec } from "antgrid-agents/contracts";
import type { AgentDescriptor } from "./protocol";
import { agentRuntime } from "./agent-runtime";
import type { AgentRuntime } from "antgrid-agents/runtime";

/**
 * The registry projected onto the wire descriptor. Static per bridge build —
 * nothing here reads the filesystem — so it is safe for the app to cache
 * indefinitely and to merge across machines.
 *
 * Iteration order is the registry declaration order, the same order `tools[]`
 * carries: the app's first-installed-agent pick reads position, so the two
 * arrays must agree.
 */
export function buildAgentCatalog(
  runtime: AgentRuntime = agentRuntime,
  opts: { leadOn?: boolean } = {},
): AgentDescriptor[] {
  const leadOn = opts.leadOn ?? leadEnabled();
  return Object.entries(runtime.agents).map(([tool, spec]) => ({
    tool,
    label: spec.label,
    ...(spec.installUrl ? { installUrl: spec.installUrl } : {}),
    chatCapable: spec.driver !== undefined,
    // Always false: no Handler exists any more. Kept so apps that predate its removal, whose parser requires both, still list every agent.
    judgeCapable: false,
    handler: { terminal: false, chat: false },
    approvalPolicies: {
      terminal: spec.approvalPolicies.bypass?.terminal ? ["default", "bypass"] : ["default"],
      chat: spec.approvalPolicies.bypass?.chat ? ["default", "bypass"] : ["default"],
    },
    approvalPolicyRisk: spec.approvalPolicies.bypass?.risk,
    ...(leadOn && runtime.leadCapable(tool)
      ? { leadCapable: true, leadHandOver: true }
      : { leadCapable: false, leadUnavailable: runtime.leadUnavailable(tool) ?? "no_read_only" }),
  }));
}
