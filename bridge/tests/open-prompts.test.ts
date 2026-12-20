import { describe, expect, test } from "bun:test";
import { OpenAgentPrompts, UNNAMED_FOLLOW_UP_WINDOW_MS } from "../src/agents/open-prompts";

describe("OpenAgentPrompts", () => {
  test("answers about the prompt's tool, not about the slot", () => {
    // The batch case: AskUserQuestion and a Bash call needing approval are open
    // on one terminal at once, and only the first has been announced with its
    // text. A slot-wide answer swallows the Bash approval entirely.
    const open = new OpenAgentPrompts();
    open.open("t1", "toolu_1", "AskUserQuestion");
    expect(open.has("t1", "AskUserQuestion")).toBe(true);
    expect(open.has("t1", "Bash")).toBe(false);
  });

  test("an unnamed tool is answered no", () => {
    // The predicate only ever silences, so "I cannot say which prompt this is
    // about" has to cost a duplicate push rather than a missing block.
    const open = new OpenAgentPrompts();
    open.open("t1", "toolu_1", "AskUserQuestion");
    expect(open.has("t1", undefined)).toBe(false);
  });

  test("a prompt is closed by its own id and leaves its siblings alone", () => {
    const open = new OpenAgentPrompts();
    open.open("t1", "toolu_1", "AskUserQuestion");
    open.open("t1", "toolu_2", "Bash");
    open.close("t1", "toolu_1");
    expect(open.has("t1", "AskUserQuestion")).toBe(false);
    expect(open.has("t1", "Bash")).toBe(true);
  });

  test("a prompt reported with no id pairs with the completion reported the same way", () => {
    // Both halves come from one CLI whose payload either carries the id or does
    // not, so the sentinel is only ever matched against itself — and it never
    // leaves this class, where an absent id would mean "every prompt is gone".
    const open = new OpenAgentPrompts();
    open.open("t1", undefined, "AskUserQuestion");
    open.open("t1", "toolu_2", "Bash");
    open.close("t1", undefined);
    expect(open.has("t1", "AskUserQuestion")).toBe(false);
    expect(open.has("t1", "Bash")).toBe(true);
  });

  test("closing what was never open is a no-op, and slots do not bleed", () => {
    const open = new OpenAgentPrompts();
    open.close("t1", "toolu_1");
    open.open("t1", "toolu_1", "AskUserQuestion");
    expect(open.has("t2", "AskUserQuestion")).toBe(false);
    open.clear("t1");
    expect(open.has("t1", "AskUserQuestion")).toBe(false);
  });

  test("hasAny sees a held prompt whatever its tool, until the last one closes", () => {
    const open = new OpenAgentPrompts();
    expect(open.hasAny("t1")).toBe(false);
    open.open("t1", "toolu_1", undefined);
    open.open("t1", "toolu_2", "AskUserQuestion");
    expect(open.hasAny("t1")).toBe(true);
    expect(open.hasAny("t2")).toBe(false);
    open.close("t1", "toolu_1");
    expect(open.hasAny("t1")).toBe(true);
    open.close("t1", "toolu_2");
    expect(open.hasAny("t1")).toBe(false);
  });

  describe("claimUnnamedFollowUp", () => {
    // Claude's TUI sends the bare "Claude needs your permission" for an
    // AskUserQuestion it already reported, and for blocks this latch never
    // saw (a subagent's permission prompt), so the unnamed case is bounded.
    test("an open question absorbs one unnamed notification per channel", () => {
      const open = new OpenAgentPrompts();
      open.open("t1", "toolu_1", "AskUserQuestion");
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(true);
      expect(open.claimUnnamedFollowUp("t1", "handler-event")).toBe(true);
      // A second one is a different block and has to be heard.
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(false);
      expect(open.claimUnnamedFollowUp("t1", "handler-event")).toBe(false);
    });

    test("nothing is claimed on a slot with no prompt open, or after it closed", () => {
      const open = new OpenAgentPrompts();
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(false);
      open.open("t1", "toolu_1", "AskUserQuestion");
      expect(open.claimUnnamedFollowUp("t2", "notify")).toBe(false);
      open.close("t1", "toolu_1");
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(false);
    });

    test("a prompt open past the window no longer absorbs one", () => {
      let now = 1_000;
      const open = new OpenAgentPrompts(() => now);
      open.open("t1", "toolu_1", "AskUserQuestion");
      now += UNNAMED_FOLLOW_UP_WINDOW_MS;
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(true);
      now += 1;
      expect(open.claimUnnamedFollowUp("t1", "handler-event")).toBe(false);
    });

    test("each open prompt absorbs its own, oldest first", () => {
      let now = 1_000;
      const open = new OpenAgentPrompts(() => now);
      open.open("t1", "toolu_1", "AskUserQuestion");
      now += 1_000;
      open.open("t1", "toolu_2", "AskUserQuestion");
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(true);
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(true);
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(false);
      // The second claim was toolu_2's: closing it leaves toolu_1 spent too.
      open.close("t1", "toolu_2");
      expect(open.claimUnnamedFollowUp("t1", "notify")).toBe(false);
    });

    test("the named predicate is unchanged by a claim", () => {
      const open = new OpenAgentPrompts();
      open.open("t1", "toolu_1", "AskUserQuestion");
      open.claimUnnamedFollowUp("t1", "notify");
      expect(open.has("t1", "AskUserQuestion")).toBe(true);
      expect(open.has("t1", undefined)).toBe(false);
    });
  });
});
