import { expect, test } from "bun:test";
import { leadBranchStem, nextLeadBranch, taskSlug } from "../../src/lead/branch-names";
import { LeadRefusal, SLUG_MAX, type LeadGit } from "../../src/lead/contracts";

function gitWith(existing: Set<string>): LeadGit {
  return async (_cwd, args) => {
    const ref = args[3];
    return { exitCode: args[0] === "show-ref" && existing.has(ref!) ? 0 : 1, stdout: "", stderr: "" };
  };
}

test("taskSlug keeps a valid proposal", () => {
  expect(taskSlug("rate-limit-relay", "Anything")).toBe("rate-limit-relay");
});

test("taskSlug falls back to branchSlug of the title cut at a dash", () => {
  expect(taskSlug("Not Valid!", "Add dark mode tokens to the settings screen")).toBe("add-dark-mode-tokens-to");
  expect(taskSlug(undefined, "Fix it").length).toBeLessThanOrEqual(SLUG_MAX);
  expect(taskSlug(undefined, "Fix it")).toBe("fix-it");
  expect(taskSlug(undefined, "!!!")).toBe("task");
  expect(taskSlug("a-b-c-d-e", "Rename")).toBe("rename");
});

test("stem is antgrid-lead when refs/heads/lead exists", async () => {
  expect(await leadBranchStem(gitWith(new Set()), "/r")).toBe("lead");
  expect(await leadBranchStem(gitWith(new Set(["refs/heads/lead"])), "/r")).toBe("antgrid-lead");
  expect(await nextLeadBranch(gitWith(new Set(["refs/heads/lead"])), "/r", "task", "limiter")).toBe("antgrid-lead/task/limiter");
  expect(await leadBranchStem(gitWith(new Set(["refs/heads/lead/other/x"])), "/r")).toBe("lead");
});

test("collision appends -2 through -9 then WORKER_LIMIT", async () => {
  const taken = new Set(["refs/heads/lead/t/w"]);
  expect(await nextLeadBranch(gitWith(taken), "/r", "t", "w")).toBe("lead/t/w-2");
  for (let i = 2; i <= 9; i++) taken.add(`refs/heads/lead/t/w-${i}`);
  const failure = nextLeadBranch(gitWith(taken), "/r", "t", "w");
  await expect(failure).rejects.toBeInstanceOf(LeadRefusal);
  await expect(failure).rejects.toMatchObject({ code: "WORKER_LIMIT", message: "Could not choose a unique branch name." });
});
