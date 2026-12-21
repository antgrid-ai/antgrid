import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { atomicWriteFile } from "../../atomic-file";
import type { HookCommand } from "../../hook-command";
import { logger } from "../../host";
import { compact, parseOrEmpty, titlePost, type HookInvocation, type HookPost } from "../hook-posts";
import { runningUnderTest } from "../test-runner";
import type { HookInjectCtx, HookPostCtx, LaunchAugmentation } from "../types";
import { cursorSupportsFlag } from "./help";
import {
  managedCursorCommands,
  replaceManagedCursorHookEntries,
} from "./global-hooks";

const log = logger.child({ component: "agent-launch" });

// The user-tier file (~/.cursor/hooks.json) is cursor-agent's only workable
// injection point: hook tiers MERGE (enterprise→team→project→user, nothing
// overrides), and --plugin-dir cannot carry the hook that matters: plugin hooks
// reach the hook executor, but the TUI fires `stop` only when the user or
// project tier defines one (checked against build 2026.11.05), so a
// plugin-only `stop` never runs.
// Machine-global is safe because unrelated cursor-agent runs fast-exit: the
// hook posts nothing without ANTGRID_API_PORT in its environment, which only
// bridge-spawned PTYs carry (see hook-runner.ts resolvePort), so a run outside
// the bridge costs one short-lived process and no stdin wait.
function ensureGlobalCursorHooks(
  command: HookCommand,
  cursorDir?: string,
): boolean {
  if (cursorDir === undefined) {
    if (runningUnderTest()) return false;
    cursorDir = join(homedir(), ".cursor");
  }
  const hooksPath = join(cursorDir, "hooks.json");
  const commands = managedCursorCommands(command);
  try {
    let data: any = {};
    if (existsSync(hooksPath)) {
      const content = readFileSync(hooksPath, "utf8").trim();
      if (content) {
        const parsed = JSON.parse(content);
        if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
          data = parsed;
        }
      }
    }
    const replaced = replaceManagedCursorHookEntries(data, commands);
    if (replaced === null) return true;
    atomicWriteFile(hooksPath, `${JSON.stringify(replaced, null, 2)}\n`);
    return true;
  } catch (err) {
    log.warn("failed to write global cursor hooks.json (%s): %s", hooksPath, err);
    return false;
  }
}

export function inject({ cursorDir, hookCommand }: HookInjectCtx): LaunchAugmentation {
  const notificationsInjected = ensureGlobalCursorHooks(hookCommand, cursorDir);
  // --trust: cursor-agent gates hooks (and project config) behind
  // workspace trust — an untrusted dir prompts in the TUI and exits 1
  // headless, before any hook runs. Opening a project in the bridge IS
  // the user's trust decision, so pre-trust rather than re-asking.
  return {
    args: cursorSupportsFlag("--trust") ? ["--trust"] : [],
    env: {},
    notificationsInjected,
  };
}

const SessionPayloadSchema = z.object({
  session_id: z.string().nullish(),
  transcript_path: z.string().nullish(),
});

const CursorStopPayloadSchema = z.object({ status: z.string().nullish() });

export const events = ["session-start", "stop"] as const;

// `start` stays empty on purpose: cursor-agent does have `beforeSubmitPrompt`, but it runs
// synchronously in the submit path and the TUI blocks the prompt when the hook answers
// `continue: false`, so a machine-global entry there would put an unverified hook in front
// of every prompt. Like `stop`, it fires only when the user or project tier defines one.
// The submitted keystroke (needsKeystrokeTurnStart) covers the start instead.
export const turnBoundaryEvents = {
  start: [],
  end: ["stop"],
} as const;

export const posts = ["/session-title", "/notify"] as const;
export const observation = { notifications: true, titles: false, handler: false, turnStart: false, turnEnd: true, hookAlive: false } as const;

export async function toPosts(
  invocation: HookInvocation,
  { port, terminalId, readStdin }: HookPostCtx,
): Promise<HookPost[]> {
  const posts: Array<HookPost | null> = [];
  const raw = await readStdin();
  if (invocation.event === "session-start") {
    const input = parseOrEmpty(SessionPayloadSchema, raw);
    if (!input) return [];
    posts.push(titlePost(port, terminalId, input.session_id, "cursor"));
  } else {
    const input = parseOrEmpty(CursorStopPayloadSchema, raw);
    if (input?.status === "completed" && terminalId) {
      posts.push({ port, path: "/notify", body: { type: "task_complete", terminalId } });
    }
  }

  return compact(posts);
}
