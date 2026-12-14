import { describe, expect, test } from "bun:test";
import { NO_PREFERENCE, buildAskUserQuestionInput, readAskQuestions } from "../src/agents/claude-code/ask-user-question";

const opts = (...labels: string[]) => labels.map((label) => ({ label }));
const q = (question: string, options = opts("Small", "Medium", "Large"), multiSelect = false) => ({
  question, multiSelect, options,
});

describe("buildAskUserQuestionInput", () => {
  test("ordered single answers map ids to labels", () => {
    const qs = [q("Q1"), q("Q2")];
    const out = buildAskUserQuestionInput({ questions: [] }, qs, [{ value: "1" }, { value: "0" }]);
    expect(out.answers).toEqual({ Q1: "Medium", Q2: "Small" });
    expect("annotations" in out).toBe(false);
  });

  test("echoes the picked option's preview", () => {
    const qs = [q("Q", [{ label: "A" }, { label: "B", preview: "+--+" }] as any)];
    const out: any = buildAskUserQuestionInput({}, qs, [{ value: "1" }]);
    expect(out.annotations.Q.preview).toBe("+--+");
  });

  test("joins multi picks with other and omits the preview", () => {
    const qs = [q("Q", [{ label: "Small", preview: "p" }, { label: "Medium" }, { label: "Large" }] as any, true)];
    const out: any = buildAskUserQuestionInput({}, qs, [{ value: ["0", "2"], extras: { other: "Tiny" } }]);
    expect(out.answers.Q).toBe("Small, Large, Tiny");
    expect(out.annotations).toBeUndefined();
  });

  test("other wins on single and is not translated", () => {
    const qs = [q("Q", [{ label: "A", preview: "p" }, { label: "B" }] as any)];
    const out: any = buildAskUserQuestionInput({}, qs, [{ value: "0", extras: { other: "1" } }]);
    expect(out.answers.Q).toBe("1");
    expect(out.annotations).toBeUndefined();
  });

  test("skip and empty multi become no preference", () => {
    const qs = [q("A"), q("B", undefined, true)];
    const out: any = buildAskUserQuestionInput({}, qs, [{ value: "", extras: { skipped: true } }, { value: [] }]);
    expect(out.answers).toEqual({ A: NO_PREFERENCE, B: NO_PREFERENCE });
  });

  test("trims notes into annotations", () => {
    const out: any = buildAskUserQuestionInput({}, [q("Q")], [{ value: "0", extras: { notes: "  why  " } }]);
    expect(out.annotations.Q).toEqual({ notes: "why" });
  });

  test("passes a non-index label through", () => {
    const out: any = buildAskUserQuestionInput({}, [q("Q", opts("Red", "Blue"))], [{ value: "Red" }]);
    expect(out.answers.Q).toBe("Red");
  });

  test("text kind trims", () => {
    const out: any = buildAskUserQuestionInput({}, [q("Q", [])], [{ value: " hi " }]);
    expect(out.answers.Q).toBe("hi");
  });

  test("keeps the rest of the input", () => {
    const out: any = buildAskUserQuestionInput({ metadata: { source: "x" } }, [q("Q")], [{ value: "0" }]);
    expect(out.metadata).toEqual({ source: "x" });
  });
});

describe("readAskQuestions", () => {
  test("drops non-objects, caps at four, omits empty previews", () => {
    const questions: unknown[] = [null, "x", [], ...Array.from({ length: 6 }, (_, i) => ({
      question: `Q${i}`, multiSelect: true, options: [{ label: "A", preview: "" }],
    }))];
    const out = readAskQuestions({ questions });
    expect(out).toHaveLength(4);
    expect(out[0]!.question).toBe("Q0");
    expect(out[0]!.multiSelect).toBe(true);
    expect("preview" in out[0]!.options[0]!).toBe(false);
  });

  test("drops ill-typed description, preview and header", () => {
    const out = readAskQuestions({
      questions: [{ question: "Q", header: 3, options: [{ label: "A", description: null, preview: 5 }] }],
    });
    expect(out[0]).toEqual({ question: "Q", multiSelect: false, options: [{ label: "A" }] });
  });

  test("tolerates a missing questions array", () => {
    expect(readAskQuestions({})).toEqual([]);
    expect(readAskQuestions(null)).toEqual([]);
  });
});
