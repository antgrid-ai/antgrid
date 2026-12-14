import { describe, expect, test } from "bun:test";
import { AgentOutputEventSchema } from "../src/protocol";
import { AgentQuestionResolveMessage } from "../src/payloads";

const meta = { id: "00000000-0000-4000-8000-000000000001", timestamp: 1 };
const base = { type: "agent:question", sessionId: "s", questionId: "q", kind: "single_select", prompt: "?", ...meta };

describe("agent:question payload", () => {
  test("outbound parse keeps the new fields", () => {
    const full = {
      ...base,
      header: "Size",
      group: { id: "g-0", index: 1, count: 3, reply: true },
      allowOther: true, allowSkip: true, allowNotes: true,
      options: [{ id: "0", label: "A", description: "d", preview: "+--+" }],
    };
    expect(AgentOutputEventSchema.parse(full)).toEqual(full as any);
  });

  test("a legacy frame still parses", () => {
    expect(() => AgentOutputEventSchema.parse({ ...base, options: [{ id: "0", label: "A" }] })).not.toThrow();
  });

  test("an unknown kind still throws", () => {
    expect(() => AgentOutputEventSchema.parse({ ...base, kind: "radio" })).toThrow();
  });
});

describe("agent:question-resolve payload", () => {
  const r = { type: "agent:question-resolve", sessionId: "s", questionId: "q" } as const;
  test("accepts the extras and response", () => {
    const full = { ...r, answer: ["0"], other: "x", notes: "n", skipped: true, response: "hi" };
    expect(AgentQuestionResolveMessage.parse(full)).toEqual(full);
  });
  test("a legacy answer parses", () => {
    expect(AgentQuestionResolveMessage.parse({ ...r, answer: "yes" }).answer).toBe("yes");
  });
  test("rejects an object answer", () => {
    expect(() => AgentQuestionResolveMessage.parse({ ...r, answer: { a: 1 } })).toThrow();
  });
});
