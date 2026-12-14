import type { QuestionAnswerExtras } from "../../payloads";

/** What the SDK receives for a question the user chose not to answer. */
export const NO_PREFERENCE = "[No preference]";

export interface AskOption { label: string; description?: string; preview?: string }
export interface AskQuestion { question: string; header?: string; multiSelect: boolean; options: AskOption[] }
export interface AskReply { value: string | string[]; extras?: QuestionAnswerExtras }

const MAX_QUESTIONS = 4;

const nonEmpty = (v: unknown): string | undefined => (typeof v === "string" && v !== "" ? v : undefined);

/** The tool input is model-authored and unvalidated: keep only well-typed
 *  pieces so a stray null or number cannot fail the outbound frame parse. */
export function readAskQuestions(input: unknown): AskQuestion[] {
  const raw = (input as { questions?: unknown } | null | undefined)?.questions;
  if (!Array.isArray(raw)) return [];
  const out: AskQuestion[] = [];
  for (const q of raw) {
    if (out.length >= MAX_QUESTIONS) break;
    if (!q || typeof q !== "object" || Array.isArray(q)) continue;
    const r = q as Record<string, unknown>;
    const header = nonEmpty(r.header);
    const options: AskOption[] = (Array.isArray(r.options) ? r.options : []).map((o) => {
      const rec = (o && typeof o === "object" ? o : {}) as Record<string, unknown>;
      const description = nonEmpty(rec.description);
      const preview = nonEmpty(rec.preview);
      return {
        label: String(rec.label ?? ""),
        ...(description ? { description } : {}),
        ...(preview ? { preview } : {}),
      };
    });
    out.push({
      question: String(r.question ?? ""),
      ...(header ? { header } : {}),
      multiSelect: r.multiSelect === true,
      options,
    });
  }
  return out;
}

// answers is keyed by question text in the SDK, so two questions with the
// same text collide there; that is the SDK's contract, not worked around here.
export function buildAskUserQuestionInput(
  input: Record<string, unknown>,
  qs: readonly AskQuestion[],
  replies: readonly AskReply[],
): Record<string, unknown> {
  const answers: Record<string, string> = {};
  const annotations: Record<string, { preview?: string; notes?: string }> = {};
  qs.forEach((q, i) => {
    const reply = replies[i] ?? { value: "" };
    const extras = reply.extras;
    const values = (Array.isArray(reply.value) ? reply.value : [reply.value]).map((v) => String(v).trim()).filter(Boolean);
    // The app echoes synthetic index ids; a non-index string is a label a
    // client sent directly and passes through.
    const picks: AskOption[] = values.map((v) => {
      const idx = /^\d+$/.test(v) ? Number(v) : -1;
      return idx >= 0 && idx < q.options.length ? q.options[idx]! : { label: v };
    });
    const other = extras?.other?.trim() || undefined;
    const skipped = extras?.skipped === true;
    let answer: string;
    if (skipped) answer = NO_PREFERENCE;
    else if (q.options.length === 0) answer = values.join(", ");
    else if (!q.multiSelect) answer = other ?? picks[0]?.label ?? "";
    else answer = [...picks.map((p) => p.label), ...(other ? [other] : [])].join(", ");
    answers[q.question] = answer || NO_PREFERENCE;

    const notes = extras?.notes?.trim();
    const preview = !q.multiSelect && !skipped && !other ? picks[0]?.preview : undefined;
    if (notes || preview) {
      annotations[q.question] = { ...(preview ? { preview } : {}), ...(notes ? { notes } : {}) };
    }
  });
  return { ...input, answers, ...(Object.keys(annotations).length ? { annotations } : {}) };
}
