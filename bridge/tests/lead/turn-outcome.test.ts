import { expect, test } from "bun:test";
import {
  clockLabel,
  escalatesToUser,
  turnOutcome,
  turnOutcomeLabel,
  FAILURE_EXCERPT_CHARS,
  type TurnOutcomeKind,
} from "../../src/lead/turn-outcome";
import { mapOpencodeError } from "../../../packages/antgrid-agents/src/agents/opencode/mapping";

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
    [{ category: "content_filter", message: "x" }, "content_filter", "failed: blocked by content filter"],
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
  expect(turnOutcomeLabel(soon, AT)).toBe(`failed: usage limit, resets ${pad(d.getHours())}:${pad(d.getMinutes())} (in 180 min)`);
  const far = turnOutcome(err({ category: "rate_limited", message: "x", retryAfterMs: 3 * 24 * 3600_000 }));
  const f = new Date(AT + 3 * 24 * 3600_000);
  const month = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][f.getMonth()];
  expect(turnOutcomeLabel(far, AT)).toBe(`failed: usage limit, resets ${f.getDate()} ${month} ${pad(f.getHours())}:${pad(f.getMinutes())} (in 4320 min)`);
});

test("the excerpt is one line and capped", () => {
  const message = Array.from({ length: 50 }, (_, i) => `line ${i}\n`).join("");
  expect(message.length).toBeGreaterThan(300);
  const o = turnOutcome(err({ category: "auth", message }));
  expect(o.excerpt).not.toContain("\n");
  expect(o.excerpt!.length).toBeLessThanOrEqual(FAILURE_EXCERPT_CHARS);
  expect(turnOutcome(err({ category: "auth", message: "  " })).excerpt).toBeUndefined();
});

test("only sign-in, a content filter and unknown escalate to the user", () => {
  const kinds = ["finished", "cancelled", "usage_limit", "outage", "sign_in", "context_full", "content_filter", "unknown"] as const;
  expect(kinds.filter((kind) => escalatesToUser({ kind }))).toEqual(["sign_in", "content_filter", "unknown"]);
});

test("an OpenCode outage is left to a wait, and a certificate failure goes to the user", () => {
  const outcome = (name: string, message = "x") => turnOutcome(err(mapOpencodeError({ name, data: { message } })));
  for (const name of ["provider.transport", "provider.internal", "provider.timeout"]) {
    expect([name, outcome(name).kind, escalatesToUser(outcome(name))]).toEqual([name, "outage", false]);
  }
  const certificate = outcome("provider.transport", "CERT_HAS_EXPIRED: certificate has expired");
  expect([certificate.kind, escalatesToUser(certificate)]).toEqual(["unknown", true]);
});

test("clockLabel shows the time within a day and the date beyond it", () => {
  const d = (ms: number) => new Date(ms);
  const hm = (x: Date) => `${pad(x.getHours())}:${pad(x.getMinutes())}`;
  const recent = AT - 2 * 3600_000;
  expect(clockLabel(recent, AT)).toBe(hm(d(recent)));
  const old = AT - 3 * 24 * 3600_000;
  const o = d(old);
  const month = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][o.getMonth()];
  expect(clockLabel(old, AT)).toBe(`${o.getDate()} ${month} ${hm(o)}`);
  expect(clockLabel(AT, AT)).toBe(hm(d(AT)));
});

test("a usage-limit label ends with the minutes to the reset, rounded up and at least one", () => {
  const limit = (resetsAt: number) => turnOutcomeLabel({ kind: "usage_limit", failed: true, resetsAt }, AT);
  expect(limit(AT + 90 * 60_000 + 1)).toEndWith("(in 91 min)");
  expect(limit(AT + 3 * 3600_000)).toEndWith("(in 180 min)");
  expect(limit(AT + 10_000)).toEndWith("(in 1 min)");
  expect(limit(AT - 5 * 60_000)).toEndWith("(in 1 min)");
  expect(limit(AT + 3 * 24 * 3600_000)).toEndWith("(in 4320 min)");
});
