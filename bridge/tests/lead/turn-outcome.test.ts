import { expect, test } from "bun:test";
import {
  escalatesToUser,
  turnOutcome,
  turnOutcomeLabel,
  FAILURE_EXCERPT_CHARS,
  type TurnOutcomeKind,
} from "../../src/lead/turn-outcome";

const AT = Date.UTC(2026, 11, 14, 12, 0, 0);
const err = (error?: unknown, stopReason = "error") => ({ stopReason, error, reportTail: "", at: AT });
const pad = (n: number) => String(n).padStart(2, "0");

test("non-error stop reasons", () => {
  expect(turnOutcome(err(undefined, "end_turn"))).toEqual({ kind: "finished", failed: false });
  expect(turnOutcome({ reportTail: "", at: AT } as never)).toEqual({ kind: "finished", failed: false });
  expect(turnOutcome(err(undefined, "cancelled"))).toEqual({ kind: "cancelled", failed: false });
});

test("error categories map to kinds and labels", () => {
  const rows: [unknown, TurnOutcomeKind, string][] = [
    [{ category: "auth", message: "x" }, "sign_in", "failed: sign-in"],
    [{ category: "unknown", message: "x" }, "unknown", "failed: error"],
    [undefined, "unknown", "failed: error"],
    [{ category: "server_error", message: "x" }, "outage", "failed: service unavailable"],
    [{ category: "network", message: "x" }, "outage", "failed: service unavailable"],
    [{ category: "context_overflow", message: "x" }, "context_full", "failed: context full"],
    [{ category: "quota_exceeded", message: "x" }, "usage_limit", "failed: usage limit, no reset time given"],
    [{ category: "aborted", message: "x" }, "cancelled", "cancelled"],
  ];
  for (const [error, kind, label] of rows) {
    const o = turnOutcome(err(error));
    expect(o.kind).toBe(kind);
    expect(o.failed).toBe(true);
    expect(turnOutcomeLabel(o, AT)).toBe(label);
  }
});

test("a usage limit shows the reset time, with the date when it is a day or more away", () => {
  const soon = turnOutcome(err({ category: "rate_limited", message: "x", retryAfterMs: 3 * 3600_000 }));
  const d = new Date(AT + 3 * 3600_000);
  expect(turnOutcomeLabel(soon, AT)).toBe(`failed: usage limit, resets ${pad(d.getHours())}:${pad(d.getMinutes())}`);
  const far = turnOutcome(err({ category: "rate_limited", message: "x", retryAfterMs: 3 * 24 * 3600_000 }));
  const f = new Date(AT + 3 * 24 * 3600_000);
  const month = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][f.getMonth()];
  expect(turnOutcomeLabel(far, AT)).toBe(`failed: usage limit, resets ${f.getDate()} ${month} ${pad(f.getHours())}:${pad(f.getMinutes())}`);
});

test("the excerpt is one line and capped", () => {
  const message = Array.from({ length: 50 }, (_, i) => `line ${i}\n`).join("");
  expect(message.length).toBeGreaterThan(300);
  const o = turnOutcome(err({ category: "auth", message }));
  expect(o.excerpt).not.toContain("\n");
  expect(o.excerpt!.length).toBeLessThanOrEqual(FAILURE_EXCERPT_CHARS);
  expect(turnOutcome(err({ category: "auth", message: "  " })).excerpt).toBeUndefined();
});

test("only sign-in and unknown escalate to the user", () => {
  const kinds = ["finished", "cancelled", "usage_limit", "outage", "sign_in", "context_full", "unknown"] as const;
  expect(kinds.filter((kind) => escalatesToUser({ kind }))).toEqual(["sign_in", "unknown"]);
});
