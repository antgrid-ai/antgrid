import type { StructuredDriver } from "antgrid-agents/contracts";
import type { AbMessage } from "../protocol";

/** The scripted drivers load only under the eval flag, so a shipped bridge never runs one. */
export function evalLeadScriptPath(env: Record<string, string | undefined> = process.env): string | undefined {
  return env.ANTGRID_EVAL_TEST === "1" ? env.ANTGRID_TEST_LEAD_SCRIPT : undefined;
}

/** What agent-core knows about the row that the driver cannot derive from its id. */
export type ScriptedDriverRole =
  | { kind: "lead"; augment: () => { args: string[]; env: Record<string, string> } }
  | { kind: "worker"; checkoutPath: string };

export function scriptedLeadDriverFor(
  _sessionId: string,
  _send: (m: AbMessage) => void,
  _scriptPath: string | undefined,
  _role: ScriptedDriverRole | undefined,
): StructuredDriver | undefined {
  return undefined;
}
