import { appendFileSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, test } from "bun:test";
import { setupTestEnv } from "../helpers/harness";
import { initDevelopmentRepo, leadRequest, waitLeadState } from "../support/lead";

/**
 * A real Lead over a real installed agent, driven by one user message. It
 * spends model turns, so it runs only when asked for and is never part of the
 * sweep. Installation is the only availability check: a vendor that is not
 * signed in fails its first step, which the summary reports as such.
 */

const LIVE = process.env.ANTGRID_LIVE_LEAD === "1";
const RESULTS = join(import.meta.dir, "..", ".lead-live", "results.jsonl");
const USER_TEXT = "Add a short hello note to the project. Report when it is written.";

type Step = "create_task" | "expected_confirmation" | "start_worker" | "report";

function record(vendor: string, step: Step, ok: boolean): void {
  mkdirSync(join(import.meta.dir, "..", ".lead-live"), { recursive: true });
  appendFileSync(RESULTS, `${JSON.stringify({ vendor, step, ok })}\n`);
}

function summarize(vendor: string, steps: Array<[Step, boolean]>): void {
  console.log(`lead-live ${vendor}: ${steps.map(([s, ok]) => `${s}=${ok ? "ok" : "FAIL"}`).join(" ")}`);
}

describe.skipIf(!LIVE)("a real lead", () => {
  for (const vendor of ["claude-code", "codex"]) {
    test.skipIf(Bun.which(vendor === "claude-code" ? "claude" : "codex") === null)(
      `${vendor} turns one user message into a task, a worker and a report`,
      async () => {
        const env = await setupTestEnv({
          fixtureName: "basic",
          prepareProject: initDevelopmentRepo,
        });
        const steps: Array<[Step, boolean]> = [];
        const mark = (step: Step, ok: boolean) => {
          steps.push([step, ok]);
          record(vendor, step, ok);
        };
        try {
          expect((await leadRequest(env.app, env.projectId, { kind: "open", tool: vendor })).ok).toBe(true);
          await waitLeadState(env.app, (s) => s.lead?.status === "running", 60_000);
          expect((await leadRequest(env.app, env.projectId, { kind: "say", text: USER_TEXT })).ok).toBe(true);

          const drafted = await waitLeadState(env.app, (s) => s.tasks.some((t: any) => t.state === "draft"), 240_000)
            .catch(() => null);
          const draft = drafted?.tasks.find((t: any) => t.state === "draft");
          if (!draft) {
            mark("create_task", false);
            throw new Error("the lead never proposed a task");
          }
          const detail = await leadRequest(env.app, env.projectId, { kind: "get_task", taskId: draft.id });
          const task = detail.result as any;
          const quoted = task.goals.length > 0 && task.goals.every((g: any) => USER_TEXT.includes(g.quote));
          mark("create_task", quoted);
          // Each goal states the confirmation the agent's report must give, which is what the Lead later checks it against.
          mark("expected_confirmation", task.goals.every((g: any) => typeof g.expects === "string" && g.expects.length > 0));

          await leadRequest(env.app, env.projectId, { kind: "start_task", taskId: draft.id });
          const started = await waitLeadState(env.app, (s) => s.workers.length > 0, 240_000).catch(() => null);
          mark("start_worker", started !== null);

          const reported = await waitLeadState(
            env.app,
            (s) => s.tasks.some((t: any) => t.goals.some((g: any) => g.proofKind === "report" && g.state === "done")),
            600_000,
          ).catch(() => null);
          mark("report", reported !== null);
          expect(steps.every(([, ok]) => ok)).toBe(true);
        } finally {
          summarize(vendor, steps);
          await env.teardown();
        }
      },
      1_200_000,
    );
  }
});
