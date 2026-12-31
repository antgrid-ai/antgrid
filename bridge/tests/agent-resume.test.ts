import { describe, expect, test } from "bun:test";
import { agentSessionGone } from "../src/agent-resume";

// agentSessionGone is NOT !sessionResumable: they agree on both certainties and
// split on the middle one, which is the only reason the spec verdict is
// tri-state. A caller that refuses work acts on this one.
describe("agentSessionGone", () => {
  test("an agent with no store-existence check is never gone", () => {
    expect(agentSessionGone({ tool: "opencode", agentSessionId: "ses_1" })).toBe(false);
    expect(agentSessionGone({ tool: "claude-code", agentSessionId: "sess-x" })).toBe(false);
    expect(agentSessionGone({ tool: "some-future-agent", agentSessionId: "x" })).toBe(false);
  });
});
