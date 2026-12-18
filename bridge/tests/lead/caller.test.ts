import { describe, expect, test } from "bun:test";
import { LeadRefusal, UNREADABLE_LEAD_MARKER } from "../../src/lead/contracts";
import { resolveLeadCaller, type LeadCallerDeps } from "../../src/lead/caller";

type Row = { id: string; role?: "lead" | "unreadable"; leadTaskId?: string; archived?: boolean };

function fixture() {
  const rows = new Map<string, Row>([
    ["lead-1", { id: "lead-1", role: "lead" }],
    ["worker-1", { id: "worker-1", leadTaskId: "t1" }],
  ]);
  let current: string | undefined = "lead-1";
  const secrets = new Map<string, { secret: string; runId: string }>();
  const live = new Set<string>();
  const mint = (id: string, runId: string, secret: string) => {
    secrets.set(id, { secret, runId });
    live.clear();
    live.add(`${id}:${runId}`);
  };
  const deps: LeadCallerDeps = {
    projectId: "p1",
    session: (id) => rows.get(id),
    isLiveRun: (id, runId) => live.has(`${id}:${runId}`),
    leadSessionId: () => current,
    toolSecret: (id) => secrets.get(id),
  };
  return { rows, deps, mint, setCurrent: (id: string | undefined) => (current = id) };
}

function refusal(fn: () => unknown): LeadRefusal {
  try {
    fn();
  } catch (e) {
    expect(e).toBeInstanceOf(LeadRefusal);
    return e as LeadRefusal;
  }
  throw new Error("expected a refusal");
}

describe("resolveLeadCaller", () => {
  test("refuses a missing or wrong secret", () => {
    const f = fixture();
    f.mint("lead-1", "run-1", "s3cret-value");
    for (const [id, secret] of [
      ["lead-1", undefined],
      ["lead-1", ""],
      ["lead-1", 7],
      ["lead-1", "s3cret-valuf"],
      ["lead-1", "short"],
      [undefined, "s3cret-value"],
      ["", "s3cret-value"],
    ] as const) {
      const r = refusal(() => resolveLeadCaller(f.deps, id, secret));
      expect(r.code).toBe("NOT_THE_LEAD");
      expect(r.message).toBe("This tool is only for this project's orchestrator.");
    }
  });

  test("refuses a secret from the previous run", () => {
    const f = fixture();
    f.mint("lead-1", "run-1", "first-secret-aaaa");
    f.mint("lead-1", "run-2", "second-secret-bbb");
    expect(refusal(() => resolveLeadCaller(f.deps, "lead-1", "first-secret-aaaa")).code).toBe("NOT_THE_LEAD");
  });

  test("refuses a run that is no longer live even with the stored secret", () => {
    const f = fixture();
    f.mint("lead-1", "run-1", "abc-secret");
    f.deps.isLiveRun = () => false;
    expect(refusal(() => resolveLeadCaller(f.deps, "lead-1", "abc-secret")).code).toBe("NOT_THE_LEAD");
  });

  test("refuses a live non-lead session", () => {
    const f = fixture();
    f.mint("worker-1", "run-1", "abc-secret");
    expect(refusal(() => resolveLeadCaller(f.deps, "worker-1", "abc-secret")).code).toBe("NOT_THE_LEAD");
  });

  test("refuses an archived lead row", () => {
    const f = fixture();
    f.mint("lead-1", "run-1", "abc-secret");
    f.rows.get("lead-1")!.archived = true;
    expect(refusal(() => resolveLeadCaller(f.deps, "lead-1", "abc-secret")).code).toBe("NOT_THE_LEAD");
  });

  test("refuses a lead row that is not the store's current lead", () => {
    const f = fixture();
    f.mint("lead-1", "run-1", "abc-secret");
    f.setCurrent("lead-2");
    expect(refusal(() => resolveLeadCaller(f.deps, "lead-1", "abc-secret")).code).toBe("NOT_THE_LEAD");
    f.setCurrent(undefined);
    expect(refusal(() => resolveLeadCaller(f.deps, "lead-1", "abc-secret")).code).toBe("NOT_THE_LEAD");
  });

  test("refuses a row whose role is the unreadable marker", () => {
    const f = fixture();
    f.rows.set("lead-1", { id: "lead-1", role: UNREADABLE_LEAD_MARKER });
    f.mint("lead-1", "run-1", "abc-secret");
    expect(refusal(() => resolveLeadCaller(f.deps, "lead-1", "abc-secret")).code).toBe("NOT_THE_LEAD");
  });

  test("accepts the live lead run with its secret", () => {
    const f = fixture();
    f.mint("lead-1", "run-1", "abc-secret");
    expect(resolveLeadCaller(f.deps, "lead-1", "abc-secret")).toEqual({
      projectId: "p1",
      leadSessionId: "lead-1",
      runId: "run-1",
    });
  });
});
