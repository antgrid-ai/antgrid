// bridge/src/safety/reply-shape.ts

/** The longest line the bridge will inject into a session on a supervisor's behalf. */
export const MAX_LINE_CHARS = 4096;

export type LineShape =
  | { ok: true; text: string }
  | { ok: false; reason: "empty" | "too_long" | "control_chars" };

// Newline and tab are allowed; CR is not, because an injected CR submits early on a PTY.
const CONTROL_CHARS = /[\x00-\x08\x0b-\x1f\x7f]/;

/** Whether `text` is safe to inject as one line. Leading whitespace is kept; only the tail is trimmed. */
export function checkLineShape(text: string): LineShape {
  const t = text.replace(/\s+$/u, "");
  if (t.length === 0) return { ok: false, reason: "empty" };
  if (t.length > MAX_LINE_CHARS) return { ok: false, reason: "too_long" };
  if (CONTROL_CHARS.test(t)) return { ok: false, reason: "control_chars" };
  return { ok: true, text: t };
}
