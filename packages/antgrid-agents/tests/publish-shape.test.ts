import { expect, test } from "bun:test";
import { isPublishShaped, isPublishShapedToolName } from "../src/structured/publish-shape";

test("publishing shapes are recognised across chains, PowerShell and wrappers", () => {
  for (const command of [
    "git push origin x", "git status && git push", "git push; echo ok", "git -C p push", "git add . | git push",
    "gh pr create --fill", "gh.exe api repos", "C:\\tools\\gh.exe pr list", "cd x && gh pr view",
    "powershell -EncodedCommand AAAA", "pwsh -enc AAAA", "docker push img", "cargo publish", "npm publish", "pnpm deploy",
    "git svn dcommit", "git push\ngit status", '"git" "push"',
  ]) expect(isPublishShaped(command)).toBe(true);
});

test("routine commands are not publish shaped", () => {
  for (const command of ["git log --grep=pushed", "bun run check", "git diff", "git status && bun test", "ls -la", "echo gh"]) {
    expect(isPublishShaped(command)).toBe(false);
  }
});

test("over-matching is deliberate, so a miss never skips the bridge", () => {
  expect(isPublishShaped("grep push src")).toBe(true);
});

test("MCP tool names", () => {
  for (const name of ["mcp__github__create_pull_request", "mcp__x__publish", "mcp__x__git_push", "mcp__x__merge_branch", "mcp__x__create_release"]) {
    expect(isPublishShapedToolName(name)).toBe(true);
  }
  expect(isPublishShapedToolName("mcp__antgrid-memory__memory_search")).toBe(false);
  expect(isPublishShapedToolName("Push")).toBe(false);
});
