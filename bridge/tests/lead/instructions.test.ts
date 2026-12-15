import { expect, test } from "bun:test";
import { buildLeadInstructions } from "antgrid-agents/lead-instructions";
import { LEAD_TOOL_SPECS, LeadMessageTriageSchema } from "../../src/lead/contracts";
import { leadInstructions } from "../../src/lead/instructions";

// The tool line is generated, but the prose names tools by hand: a renamed or
// removed tool would leave the Lead told to call something that is not there.
test("every snake_case name in the prompt's prose is a real tool or a triage outcome", () => {
  const prose = buildLeadInstructions(["placeholder_tool"]).replace("placeholder_tool", "");
  const named = new Set(prose.match(/\b[a-z]+(?:_[a-z]+)+\b/g) ?? []);
  // antgrid_lead is the tool server the prompt names, not a tool.
  const known = new Set<string>(["antgrid_lead", ...LEAD_TOOL_SPECS.map((s) => s.name), ...LeadMessageTriageSchema.shape.outcome.options]);
  expect([...named].filter((n) => !known.has(n))).toEqual([]);
});

test("the built prompt lists every tool", () => {
  const text = leadInstructions();
  for (const spec of LEAD_TOOL_SPECS) expect(text).toContain(spec.name);
});

test("the prompt tells the Lead to merge a done task in place and to give goals to the agent", () => {
  const text = leadInstructions();
  expect(text).toContain("never create a new task or start an agent for it");
  expect(text).toContain("give the goal to one with send_to_worker and goalIds");
  expect(text).toContain("call integrate at once without messaging the agent");
});
