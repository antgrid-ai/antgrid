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

test("the prompt tells the Lead to give more work on a done task to its agent as a goal and never to offer a git tool", () => {
  const text = leadInstructions();
  expect(text).toContain("there is no need to create a new task or start an agent for it");
  expect(text).toContain("call add_goal on that task quoting the words that ask for it");
  expect(text).not.toContain("read_git");
});

test("the prompt tells the Lead not to prove a branch goal while it asks the agent for more changes there", () => {
  const text = leadInstructions();
  expect(text).toContain("While you are asking an agent for more changes on its branch, do not mark a goal about that branch, its commits or its test results done");
  expect(text).toContain("Wait for the follow-up report and prove the goal from that.");
});
