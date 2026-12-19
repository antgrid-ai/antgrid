import { buildLeadInstructions } from "antgrid-agents/lead-instructions";
import { LEAD_TOOL_SPECS } from "./contracts";

/** The tool line is built from the specs so a renamed tool cannot leave the
 *  prompt naming one that no longer exists. */
export function leadInstructions(): string {
  return buildLeadInstructions(LEAD_TOOL_SPECS.map((s) => s.name));
}
