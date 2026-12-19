import { bundledPluginPath } from "antgrid-agents/assets";
import { NO_INJECTION, NO_OBSERVATION } from "../../packages/antgrid-agents/src/agents/launch-inject";
// Bug-for-bug snapshot of every per-agent behavior, one case per (agent x
// concern), taken at the seams that survive the AgentSpec refactor. Later
// phases may rewrite this file's IMPORT lines as symbols move into
// agents/registry.ts; they must not change a single assertion. An assertion
// that has to change means the phase changed behavior.
//
// Assertions are on VALUES, never on which module exported a symbol, and never
// on an internal a phase deletes (buildPosts stays unexported; the raw
// TOOL_UPDATE_SPECS / KNOWN_AGENTS tables are read through their accessors).
//
// Every filesystem write is redirected into a fresh temp dir. Nothing here may
// touch the developer's real ~/.cursor, ~/.claude, ~/.codex or ~/.antgrid —
// same discipline as runningUnderTest (packages/antgrid-agents/src/agents/test-runner.ts).
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { pathToFileURL } from "node:url";
import { Database } from "bun:sqlite";

import { agentSessionGone, resumeArgv, sessionResumable } from "../src/agent-resume";
import { initialPromptArgv } from "../../packages/antgrid-agents/src/initial-prompt";
import { updateSpecFor } from "../src/update/specs";
import { augmentAgentLaunch } from "../src/agent-runtime";
import { setMemoryLaunchGate } from "../src/agent-host";
import { overrideCursorHelp } from "../../packages/antgrid-agents/src/agents/cursor-agent/help";
import { withUserEnv } from "./support/user-env";
import { runHookInvocation, type HookPost } from "../src/hook-runner";
import { assembleContext } from "../src/handler/context";
import { type HookCommand } from "../src/hook-command";

/** Every registry key. A new agent must appear in every table below. */
const AGENT_KEYS = [
  "claude-code",
  "codex",
  "opencode",
  "cursor-agent",
  "github-copilot",
  "kilo",
  "kimi",
  "mistral-vibe",
] as const;
type AgentKey = (typeof AGENT_KEYS)[number];

/** Compile-time completeness: a table missing a key fails to typecheck. */
type PerAgent<T> = Record<AgentKey, T>;

// A POSIX-shaped, space-free binary keeps the rendered hook command identical
// in shape on both platforms, so the goldens below differ only in the quoting
// and call-operator rules they are meant to pin.
const BIN = "/opt/antgrid/antgrid-bridge";
const HOOK_COMMAND: HookCommand = { binary: BIN, preargs: ["hook"] };

// The single self-invocation decision `augmentAgentLaunch` derives both the
// hook command and the MCP command from; resolves to HOOK_COMMAND above.
const BRIDGE_SELF = { compiled: true, binary: HOOK_COMMAND.binary };
const WIN = process.platform === "win32";

const tmpDirs: string[] = [];
function tmp(prefix: string): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  tmpDirs.push(dir);
  return dir;
}
// The memory server is registered only once the user has enabled memory.
let releaseMemoryGate: (() => void) | undefined;
beforeEach(() => { releaseMemoryGate = setMemoryLaunchGate(() => true); });
afterEach(() => releaseMemoryGate?.());

afterEach(() => {
  for (const dir of tmpDirs.splice(0)) {
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch {}
  }
});

// ---------------------------------------------------------------------------
// Concern: resume argv
// ---------------------------------------------------------------------------

describe("resume argv", () => {
  const expected: PerAgent<string[]> = {
    "claude-code": ["--resume", "ID"],
    codex: ["resume", "ID"],
    opencode: ["--session", "ID"],
    "cursor-agent": ["--resume", "ID"],
    // Copilot's optional-value --resume drops a space-separated value.
    "github-copilot": ["--resume=ID"],
    kilo: ["--session", "ID"],
    kimi: ["--session", "ID"],
    "mistral-vibe": [],
  };

  for (const key of AGENT_KEYS) {
    test(key, () => {
      expect(resumeArgv(key, "ID")).toEqual(expected[key]);
    });
  }

  test("an unregistered tool starts fresh rather than throwing", () => {
    expect(resumeArgv("some-future-agent", "ID")).toEqual([]);
  });
});

// ---------------------------------------------------------------------------
// Concern: resume pre-flight
//
// Every probe redirects BOTH agent stores into temp dirs: the real check
// defaults to ~/.codex and ~/.copilot, so a developer with live sessions there
// would otherwise decide these results.
//
// The check answers false ONLY where an agent can positively confirm the
// conversation is gone; everything else is optimistic, and the optimistic
// answer is the one a refactor loses silently. Hence a row per agent, not a
// row per branch.
// ---------------------------------------------------------------------------

const RESUME_ID = "resume-id";

/** A codex home whose newest `state_<N>.sqlite` holds exactly `ids`. */
function codexStore(ids: string[]): string {
  const home = tmp("ab-spec-cxdb-");
  const db = new Database(join(home, "state_1.sqlite"));
  db.run("CREATE TABLE threads (id TEXT PRIMARY KEY)");
  for (const id of ids) db.query("INSERT INTO threads (id) VALUES (?)").run(id);
  db.close();
  return home;
}

/** A copilot home whose `session-store.db` holds exactly `ids`. */
function copilotStore(ids: string[]): string {
  const home = tmp("ab-spec-cpdb-");
  const db = new Database(join(home, "session-store.db"));
  db.run("CREATE TABLE sessions (id TEXT PRIMARY KEY)");
  for (const id of ids) db.query("INSERT INTO sessions (id) VALUES (?)").run(id);
  db.close();
  return home;
}

const gonePath = () => join(tmp("ab-spec-gone-"), "t.jsonl");

function livePath(): string {
  const path = join(tmp("ab-spec-live-"), "t.jsonl");
  writeFileSync(path, "{}");
  return path;
}

describe("resume pre-flight", () => {
  // Which agents let a store MISS refuse a resume. Strictly narrower than the
  // table below: copilot can say "gone" and is still asked, because the index
  // it answers from is not the one `--resume` consults. Adding an agent here
  // means its CLI exits rather than starting fresh on an id its store lacks —
  // measure that before flipping one.
  const storeMissRefusesResume: PerAgent<boolean> = {
    "claude-code": false,
    codex: true,
    opencode: false,
    "cursor-agent": false,
    "github-copilot": false,
    kilo: false,
    kimi: false,
    "mistral-vibe": false,
  };

  for (const key of AGENT_KEYS) {
    test(`${key}: a store that lacks the id refuses the resume only if authoritative`, () => {
      expect(
        agentSessionGone({
          tool: key,
          agentSessionId: RESUME_ID,
          adapterOptions: { "codex": { codexHome: codexStore(["other"]) }, "github-copilot": { copilotHome: copilotStore(["other"]) } },
        }),
      ).toBe(storeMissRefusesResume[key]);
    });

    test(`${key}: an undeterminable store never refuses the resume`, () => {
      expect(
        agentSessionGone({
          tool: key,
          agentSessionId: RESUME_ID,
          adapterOptions: { "codex": { codexHome: join(tmp("ab-spec-nohome-"), "missing") }, "github-copilot": { copilotHome: join(tmp("ab-spec-nohome-"), "missing") } },
        }),
      ).toBe(false);
    });
  }

  // The one discriminating table: both stores exist and neither holds the id,
  // so codex and copilot can say "gone" and nobody else can.
  const storesLackTheId: PerAgent<boolean> = {
    "claude-code": true,
    codex: false,
    opencode: true,
    "cursor-agent": true,
    "github-copilot": false,
    kilo: true,
    kimi: true,
    "mistral-vibe": true,
  };

  for (const key of AGENT_KEYS) {
    test(`${key}: stores queryable, id absent`, () => {
      expect(
        sessionResumable({
          tool: key,
          agentSessionId: RESUME_ID,
          adapterOptions: { "codex": { codexHome: codexStore(["other"]) }, "github-copilot": { copilotHome: copilotStore(["other"]) } },
        }),
      ).toBe(storesLackTheId[key]);
    });

    test(`${key}: stores queryable, id present`, () => {
      expect(
        sessionResumable({
          tool: key,
          agentSessionId: RESUME_ID,
          adapterOptions: { "codex": { codexHome: codexStore([RESUME_ID]) }, "github-copilot": { copilotHome: copilotStore([RESUME_ID]) } },
        }),
      ).toBe(true);
    });

    test(`${key}: undeterminable stores are optimistic`, () => {
      expect(
        sessionResumable({
          tool: key,
          agentSessionId: RESUME_ID,
          adapterOptions: { "codex": { codexHome: join(tmp("ab-spec-nohome-"), "missing") }, "github-copilot": { copilotHome: join(tmp("ab-spec-nohome-"), "missing") } },
        }),
      ).toBe(true);
    });
  }

  // SHAPE-keyed, not tool-keyed: the transcript branch is the FIRST line of the
  // check, so it decides for ANY agent that posted a path — including one whose
  // own store answers the other way. Only claude's hooks post one today, which
  // is what makes folding this onto claude's spec behavior-preserving; these two
  // loops are what prove it, and they must fail if another agent starts posting.
  for (const key of AGENT_KEYS) {
    test(`${key}: a transcript path that is gone wins over a store holding the id`, () => {
      expect(
        sessionResumable({
          tool: key,
          agentSessionId: RESUME_ID,
          agentTranscriptPath: gonePath(),
          adapterOptions: { "codex": { codexHome: codexStore([RESUME_ID]) }, "github-copilot": { copilotHome: copilotStore([RESUME_ID]) } },
        }),
      ).toBe(false);
    });

    test(`${key}: a transcript path that exists wins over a store lacking the id`, () => {
      expect(
        sessionResumable({
          tool: key,
          agentSessionId: RESUME_ID,
          agentTranscriptPath: livePath(),
          adapterOptions: { "codex": { codexHome: codexStore(["other"]) }, "github-copilot": { copilotHome: copilotStore(["other"]) } },
        }),
      ).toBe(true);
    });
  }

  // Claude's stop hook posts transcriptPath: "" for a null transcript (see the
  // hook-posts concern), and "" is not a path — it falls through to the tool
  // branch rather than being stat-ed.
  test("an empty transcript path is not a path", () => {
    expect(
      sessionResumable({ tool: "claude-code", agentSessionId: RESUME_ID, agentTranscriptPath: "" }),
    ).toBe(true);
    expect(
      sessionResumable({
        tool: "codex",
        agentSessionId: RESUME_ID,
        agentTranscriptPath: "",
        adapterOptions: { "codex": { codexHome: codexStore(["other"]) } },
      }),
    ).toBe(false);
  });

  test("an unregistered tool is optimistically resumable", () => {
    expect(sessionResumable({ tool: "some-future-agent", agentSessionId: RESUME_ID })).toBe(true);
  });
});

// ---------------------------------------------------------------------------
// Concern: initial prompt
// ---------------------------------------------------------------------------

describe("initial prompt argv", () => {
  const expected: PerAgent<string[]> = {
    "claude-code": ["--", "p"],
    codex: ["--", "p"],
    opencode: ["--prompt", "p"],
    "cursor-agent": ["--", "p"],
    "github-copilot": [],
    kilo: ["--prompt", "p"],
    kimi: [],
    "mistral-vibe": [],
  };

  for (const key of AGENT_KEYS) {
    test(key, () => {
      expect(initialPromptArgv(key, "p")).toEqual(expected[key]);
    });
  }

  // The trim + blank guard is a SHARED pre-step, not per-agent: it runs before
  // the dispatch, so it holds even for agents that emit a prompt.
  for (const key of AGENT_KEYS) {
    test(`${key} emits nothing for a whitespace-only prompt`, () => {
      expect(initialPromptArgv(key, "  \n\t ")).toEqual([]);
    });
  }

  test("the emitted prompt is the trimmed one", () => {
    expect(initialPromptArgv("claude-code", "  fix it  ")).toEqual(["--", "fix it"]);
    expect(initialPromptArgv("opencode", "  fix it  ")).toEqual(["--prompt", "fix it"]);
  });
});

// ---------------------------------------------------------------------------
// Concern: codex hook trust
//
// computeCommandHookHash hashes the RENDERED command string, so any drift in
// how that string is built silently flips codex's hooks to Untrusted — no
// error, no log. These are full-literal goldens, not re-derivations through the
// producer, so a change to quoting, argv order, the "codex" hook name, the
// 600s timeout, or the state-key shape fails here.
// ---------------------------------------------------------------------------

const CODEX_INJECTION_WIN32: string[] = [
  "-c",
  'hooks.Stop=[{hooks=[{type="command",command="& \\"/opt/antgrid/antgrid-bridge\\" \\"hook\\" \\"codex\\" \\"stop\\""}]}]',
  "-c",
  'hooks.SessionStart=[{hooks=[{type="command",command="& \\"/opt/antgrid/antgrid-bridge\\" \\"hook\\" \\"codex\\" \\"session-start\\""}]}]',
  "-c",
  'hooks.PostToolUse=[{hooks=[{type="command",command="& \\"/opt/antgrid/antgrid-bridge\\" \\"hook\\" \\"codex\\" \\"post-tool-use\\""}]}]',
  "-c",
  'hooks.UserPromptSubmit=[{hooks=[{type="command",command="& \\"/opt/antgrid/antgrid-bridge\\" \\"hook\\" \\"codex\\" \\"user-prompt\\""}]}]',
  "-c",
  "hooks.state={'C:\\<session-flags>\\config.toml:stop:0:0'={trusted_hash=\"sha256:1d7caa27559a541b2c55656844ac9e3586b9d87f70873f623bb3b93bde490e94\"},'C:\\<session-flags>\\config.toml:session_start:0:0'={trusted_hash=\"sha256:61c27f2f55cc14d58631afd9d17d783e02066f5a4251859af01ff1779b5d21b3\"},'C:\\<session-flags>\\config.toml:post_tool_use:0:0'={trusted_hash=\"sha256:5ee23c6ace979a23712a5b3c2ca3e3edf0d87975c9823116b5fd200f5d6dc1f5\"},'C:\\<session-flags>\\config.toml:user_prompt_submit:0:0'={trusted_hash=\"sha256:36508028de1a0d57fbac282ed6f87c014236fe58387ba473f376530be766406b\"}}",
];

const CODEX_INJECTION_POSIX: string[] = [
  "-c",
  `hooks.Stop=[{hooks=[{type="command",command="'/opt/antgrid/antgrid-bridge' 'hook' 'codex' 'stop'"}]}]`,
  "-c",
  `hooks.SessionStart=[{hooks=[{type="command",command="'/opt/antgrid/antgrid-bridge' 'hook' 'codex' 'session-start'"}]}]`,
  "-c",
  `hooks.PostToolUse=[{hooks=[{type="command",command="'/opt/antgrid/antgrid-bridge' 'hook' 'codex' 'post-tool-use'"}]}]`,
  "-c",
  `hooks.UserPromptSubmit=[{hooks=[{type="command",command="'/opt/antgrid/antgrid-bridge' 'hook' 'codex' 'user-prompt'"}]}]`,
  "-c",
  `hooks.state={'/<session-flags>/config.toml:stop:0:0'={trusted_hash="sha256:d14f3ab0bb0201bcccdc987a0cbbf4418627d4f2bd725ed8be61ec81c8c65e9e"},'/<session-flags>/config.toml:session_start:0:0'={trusted_hash="sha256:ec29560fd4a6819f16dd77fe0e7a9d0507e66d8188c269e9fe6b70a64a070f3f"},'/<session-flags>/config.toml:post_tool_use:0:0'={trusted_hash="sha256:83edf9d0c13f3d373af9589462c6d02caf3ce63cb495d46c7283765f5a985a0d"},'/<session-flags>/config.toml:user_prompt_submit:0:0'={trusted_hash="sha256:1f928da0e2dc2aaa74bb7cb600537d81b92b109cab7e16a02a6e8700bb1c96ba"}}`,
];

const CODEX_INJECTION = WIN ? CODEX_INJECTION_WIN32 : CODEX_INJECTION_POSIX;
const CODEX_TUI_ARGS = [
  "-c", 'tui.notifications=["approval-requested"]',
  "-c", 'tui.notification_method="osc9"',
  "-c", 'tui.notification_condition="always"',
];
const CODEX_NOTIFY_ARG = `notify=["${BIN}","hook","codex","after-agent"]`;

// The MCP overrides are a `mcp_servers.*` block, so they feed none of the
// `hooks.*` fingerprints above and adding them leaves every trusted_hash
// untouched. `env_vars` rather than `env` because codex passes NOTHING of its
// own environment down to an MCP server; these are forwarded by name and
// resolve per PTY.
const CODEX_MCP_INJECTION: string[] = [
  "-c",
  `mcp_servers.antgrid.command="${BIN}"`,
  "-c",
  `mcp_servers.antgrid.args=["mcp"]`,
  "-c",
  `mcp_servers.antgrid.env_vars=["ANTGRID_API_PORT","ANTGRID_TERMINAL_ID","ANTGRID_RUN_ID"]`,
  "-c",
  `mcp_servers.antgrid-memory.command="${BIN}"`,
  "-c",
  `mcp_servers.antgrid-memory.args=["memory-mcp"]`,
  "-c",
  `mcp_servers.antgrid-memory.env_vars=["ANTGRID_API_PORT","ANTGRID_TERMINAL_ID","ANTGRID_RUN_ID"]`,
  "-c",
  `mcp_servers.antgrid-memory.tools.memory_search.approval_mode="approve"`,
  "-c",
  `mcp_servers.antgrid-memory.tools.memory_get.approval_mode="approve"`,
  "-c",
  `mcp_servers.antgrid-memory.tools.memory_save.approval_mode="approve"`,
];

describe("codex hook trust", () => {
  test("the -c hooks.state string is byte-for-byte stable", () => {
    const args = augmentAgentLaunch("codex", { abDir: tmp("ab-spec-"), cursorDir: tmp("ab-cursor-"), self: BRIDGE_SELF }).args;
    const state = args.find((a) => a.startsWith("hooks.state="));
    expect(state).toBe(CODEX_INJECTION[CODEX_INJECTION.length - 1]);
  });

  test("the hook defs and their order are byte-for-byte stable", () => {
    const args = augmentAgentLaunch("codex", { abDir: tmp("ab-spec-"), cursorDir: tmp("ab-cursor-"), self: BRIDGE_SELF }).args;
    expect(args.slice(8)).toEqual([...CODEX_INJECTION, ...CODEX_MCP_INJECTION]);
  });
});

// ---------------------------------------------------------------------------
// Concern: launch augmentation
// ---------------------------------------------------------------------------

describe("launch augmentation", () => {
  // A stand-in for `cursor-agent --help`, so no test spawns the developer's
  // real binary.
  beforeAll(() => overrideCursorHelp("--trust\n--plugin-dir <dir>"));
  afterAll(() => overrideCursorHelp(undefined));

  function augment(tool: string, abDir: string, cursorDir: string) {
    return withUserEnv({}, () => augmentAgentLaunch(tool, { abDir, cursorDir, self: BRIDGE_SELF }));
  }

  const MCP_ENTRY = { type: "local", command: [BIN, "mcp"] };
  const MEMORY_MCP_ENTRY = { type: "local", command: [BIN, "memory-mcp"] };

  test("claude-code", () => {
    const abDir = tmp("ab-spec-");
    const a = augment("claude-code", abDir, tmp("ab-cursor-"));
    expect(a.args).toEqual([
      "--plugin-dir",
      join(abDir, "plugin", "claude"),
      // Outside the plugin dir on purpose: a `.mcp.json` inside it would be
      // loaded a second time by the plugin loader, under a second server name.
      // One token because the flag is variadic — the separated form eats the
      // session's own args, which are folded in right after it.
      `--mcp-config=${join(abDir, "mcp", "claude.json")}`,
      "--allowedTools=mcp__antgrid-memory__memory_search,mcp__antgrid-memory__memory_get,mcp__antgrid-memory__memory_save",
    ]);
    expect(a.env).toEqual({ ANTGRID_MEMORY_MCP: "1" });
    expect(a.notificationsInjected).toBe(true);
  });

  test("codex", () => {
    const a = augment("codex", tmp("ab-spec-"), tmp("ab-cursor-"));
    expect(a.args).toEqual([
      "-c", CODEX_NOTIFY_ARG, ...CODEX_TUI_ARGS, ...CODEX_INJECTION, ...CODEX_MCP_INJECTION,
    ]);
    expect(a.env).toEqual({ ANTGRID_MEMORY_MCP: "1" });
    // Codex reports no outcome; session-manager reads undefined as success.
    expect(a.notificationsInjected).toBeUndefined();
  });

  test("opencode", () => {
    const abDir = tmp("ab-spec-");
    const a = augment("opencode", abDir, tmp("ab-cursor-"));
    expect(a.args).toEqual([]);
    expect(Object.keys(a.env).sort()).toEqual(["ANTGRID_MEMORY_MCP", "OPENCODE_CONFIG", "OPENCODE_CONFIG_CONTENT"]);
    expect(a.env.OPENCODE_CONFIG).toBe(join(abDir, "agents", "opencode-session-namer.json"));
    expect(JSON.parse(a.env.OPENCODE_CONFIG_CONTENT)).toEqual({ mcp: { antgrid: MCP_ENTRY, "antgrid-memory": MEMORY_MCP_ENTRY } });
    expect(a.notificationsInjected).toBeUndefined();
  });

  test("cursor-agent", () => {
    const cursorDir = tmp("ab-cursor-");
    const abDir = tmp("ab-spec-");
    const a = augment("cursor-agent", abDir, cursorDir);
    expect(a.args).toEqual(["--trust", "--plugin-dir", join(abDir, "plugin", "cursor")]);
    expect(a.env).toEqual({ ANTGRID_MEMORY_MCP: "1" });
    expect(a.notificationsInjected).toBe(true);
  });

  test("cursor-agent keeps --trust but reports failure when the hooks file cannot be written", () => {
    const notADir = join(tmp("ab-cursor-"), "not-a-dir");
    writeFileSync(notADir, "");
    const abDir = tmp("ab-spec-");
    expect(augmentAgentLaunch("cursor-agent", { abDir, cursorDir: notADir, self: BRIDGE_SELF })).toEqual({
      args: ["--trust", "--plugin-dir", join(abDir, "plugin", "cursor")],
      env: { ANTGRID_MEMORY_MCP: "1" },
      notificationsInjected: false,
      observation: NO_OBSERVATION,
    });
  });

  test("github-copilot", () => {
    const abDir = tmp("ab-spec-");
    const a = augment("github-copilot", abDir, tmp("ab-cursor-"));
    expect(a.args).toEqual([
      "--plugin-dir",
      join(abDir, "plugin", "copilot"),
      "--additional-mcp-config",
      `@${join(abDir, "mcp", "copilot.json").replace(/\\/g, "/")}`,
    ]);
    expect(a.env).toEqual({ ANTGRID_MEMORY_MCP: "1" });
    expect(a.notificationsInjected).toBeUndefined();
  });

  test("kilo materializes its identity plugin and MCP entry", () => {
    const a = augment("kilo", tmp("ab-spec-"), tmp("ab-cursor-"));
    expect(a.args).toEqual([]);
    expect(Object.keys(a.env)).toEqual(["KILO_CONFIG", "KILO_CONFIG_CONTENT", "ANTGRID_MEMORY_MCP"]);
    expect(JSON.parse(a.env.KILO_CONFIG_CONTENT)).toEqual({ mcp: { antgrid: MCP_ENTRY, "antgrid-memory": MEMORY_MCP_ENTRY } });
  });

  for (const key of ["mistral-vibe"] as const) {
    test(`${key} has no launch injection`, () => {
      expect(augment(key, tmp("ab-spec-"), tmp("ab-cursor-"))).toEqual(NO_INJECTION);
    });
  }

  test("Kimi does not install global hooks from a test launch", () => {
    expect(augment("kimi", tmp("ab-spec-"), tmp("ab-cursor-"))).toEqual(NO_INJECTION);
  });

  test("an unregistered tool has no launch injection", () => {
    expect(augment("some-future-agent", tmp("ab-spec-"), tmp("ab-cursor-"))).toEqual(NO_INJECTION);
  });

  test("claude-code falls back to OSC when materialization fails", () => {
    const notADir = join(tmp("ab-spec-"), "not-a-dir");
    writeFileSync(notADir, "");
    expect(augmentAgentLaunch("claude-code", { abDir: notADir, cursorDir: tmp("ab-cursor-"), self: BRIDGE_SELF })).toEqual({
      args: [],
      env: {},
      notificationsInjected: false,
      observation: NO_OBSERVATION,
    });
  });
});

// ---------------------------------------------------------------------------
// Concern: materialized files
//
// The on-disk bytes are the real contract with each agent's plugin loader: the
// augmentation return value only says WHERE, the file says WHAT.
// ---------------------------------------------------------------------------

/** How each agent's own loader is told to invoke `bridge hook <name> <event>`. */
const shellHook = (agent: string, event: string) =>
  WIN
    ? `& "${BIN}" "hook" "${agent}" "${event}"`
    : `'${BIN}' 'hook' '${agent}' '${event}'`;

/** Cursor tokenizes the string into argv itself: double quotes, no `&`, both platforms. */
const cursorHook = (event: string) => `"${BIN}" "hook" "cursor" "${event}"`;

const pretty = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`;

describe("materialized files", () => {
  test("claude-code writes a plugin manifest and one command hook per event", () => {
    const abDir = tmp("ab-spec-");
    augmentAgentLaunch("claude-code", { abDir, cursorDir: tmp("ab-cursor-"), self: BRIDGE_SELF });
    const root = join(abDir, "plugin", "claude");

    expect(readFileSync(join(root, ".claude-plugin", "plugin.json"), "utf8")).toBe(
      pretty({
        name: "antgrid-session-namer",
        version: "0.1.0",
        description: "Reports agent lifecycle events to the Antgrid bridge.",
      }),
    );

    const hook = (event: string) => ({
      type: "command",
      command: BIN,
      args: ["hook", "claude", event],
      timeout: 5,
    });
    expect(readFileSync(join(root, "hooks", "hooks.json"), "utf8")).toBe(
      pretty({
        hooks: {
          SessionStart: [{ hooks: [hook("session-start")] }],
          Stop: [{ hooks: [hook("stop")] }],
          StopFailure: [{ hooks: [hook("stop-failure")] }],
          Notification: [{ matcher: "permission_prompt|idle_prompt|elicitation_dialog|elicitation_url_dialog", hooks: [hook("notification")] }],
          PreToolUse: [{ matcher: "AskUserQuestion", hooks: [hook("question")] }],
          PostToolUse: [
            { matcher: "AskUserQuestion", hooks: [hook("question-answered")] },
            { matcher: "", hooks: [{ ...hook("tool-done"), async: true }] },
          ],
          PostToolUseFailure: [
            { matcher: "AskUserQuestion", hooks: [hook("question-answered")] },
            { matcher: "", hooks: [{ ...hook("tool-failed"), async: true }] },
          ],
          UserPromptSubmit: [{ hooks: [hook("user-prompt")] }],
          Interrupt: [{ hooks: [hook("interrupt")] }],
        },
      }),
    );
  });

  test("github-copilot writes one manifest carrying all four shell hooks", () => {
    const abDir = tmp("ab-spec-");
    augmentAgentLaunch("github-copilot", { abDir, cursorDir: tmp("ab-cursor-"), self: BRIDGE_SELF });
    expect(readFileSync(join(abDir, "plugin", "copilot", "plugin.json"), "utf8")).toBe(
      pretty({
        name: "antgrid-copilot",
        version: "0.1.0",
        description: "Antgrid bundled GitHub Copilot plugin",
        hooks: {
          sessionStart: [
            { type: "command", command: shellHook("github-copilot", "session-start"), timeoutSec: 5 },
          ],
          agentStop: [
            { type: "command", command: shellHook("github-copilot", "agent-stop"), timeoutSec: 5 },
          ],
          userPromptSubmitted: [
            { type: "command", command: shellHook("github-copilot", "user-prompt"), timeoutSec: 5 },
          ],
          postToolUse: [
            { type: "command", command: shellHook("github-copilot", "post-tool-use"), timeoutSec: 5 },
          ],
        },
      }),
    );
  });

  test("cursor-agent merges two managed entries into the global hooks file", () => {
    const cursorDir = tmp("ab-cursor-");
    augmentAgentLaunch("cursor-agent", { abDir: tmp("ab-spec-"), cursorDir, self: BRIDGE_SELF });
    expect(readFileSync(join(cursorDir, "hooks.json"), "utf8")).toBe(
      pretty({
        hooks: {
          sessionStart: [{ command: cursorHook("session-start"), timeout: 5 }],
          stop: [{ command: cursorHook("stop"), timeout: 5 }],
        },
        version: 1,
      }),
    );
  });

  test("opencode points its config at its materialized package asset", () => {
    // Anchored on this test file, NOT on whichever src/ module writes it: the
    // bundled asset lives at packages/antgrid-agents/assets/opencode/plugin.ts and a producer
    // that resolves it relative to a moved source dir writes a config opencode
    // silently never loads.
    const abDir = tmp("ab-spec-");
    const expectedUrl = pathToFileURL(dirname(bundledPluginPath(abDir, "opencode", "plugin.ts"))).href;
    const prev = process.env.OPENCODE_CONFIG;
    delete process.env.OPENCODE_CONFIG;
    try {
      augmentAgentLaunch("opencode", { abDir, cursorDir: tmp("ab-cursor-"), self: BRIDGE_SELF });
    } finally {
      if (prev !== undefined) process.env.OPENCODE_CONFIG = prev;
    }
    // No trailing newline here — this writer stringifies without one.
    expect(readFileSync(join(abDir, "agents", "opencode-session-namer.json"), "utf8")).toBe(
      JSON.stringify({ plugins: [expectedUrl] }, null, 2),
    );
  });

  for (const key of ["codex", "kimi", "mistral-vibe"] as const) {
    test(`${key} materializes nothing`, () => {
      const abDir = tmp("ab-spec-");
      augmentAgentLaunch(key, { abDir, cursorDir: tmp("ab-cursor-"), self: BRIDGE_SELF });
      expect(readdirSync(abDir)).toEqual([]);
    });
  }
});

// ---------------------------------------------------------------------------
// Concern: hook posts
//
// Driven through runHookInvocation with injected HookRunnerDeps — buildPosts is
// unexported and must stay so. Agents are addressed by their HOOK name, which
// is a second vocabulary from the registry key; the mapping is pinned here.
// ---------------------------------------------------------------------------

const PORT = 43123;
const TERM = "term-1";

async function hookPosts(opts: {
  agent: string;
  event: string;
  stdin?: string;
  payload?: string;
  env?: Record<string, string | undefined>;
  files?: Record<string, string>;
}): Promise<HookPost[]> {
  const posts: HookPost[] = [];
  await runHookInvocation(
    { agent: opts.agent, event: opts.event, payload: opts.payload },
    {
      env: { ANTGRID_API_PORT: String(PORT), ANTGRID_TERMINAL_ID: TERM, ...opts.env },
      readStdin: async () => opts.stdin ?? "",
      readFile: (path) => {
        const value = opts.files?.[path];
        if (value === undefined) throw new Error("missing");
        return value;
      },
      post: async (post) => {
        posts.push(post);
      },
    },
  );
  return posts;
}

/** hookName per registry key; null = this agent never runs `bridge hook`. */
const HOOK_NAME: PerAgent<string | null> = {
  "claude-code": "claude",
  codex: "codex",
  // opencode's plugin posts to the loopback API from inside opencode's own
  // runtime, so it has an agent wire name but no hook-runner name.
  opencode: null,
  "cursor-agent": "cursor",
  "github-copilot": "github-copilot",
  kilo: null,
  kimi: "kimi",
  "mistral-vibe": null,
};

describe("hook posts", () => {
  describe("claude-code (hook name: claude)", () => {
    const name = HOOK_NAME["claude-code"]!;

    test("session-start posts a title with the transcript path", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "session-start",
        stdin: JSON.stringify({ session_id: "s1", transcript_path: "/tmp/t.jsonl" }),
      });
      expect(posts).toEqual([
        {
          port: PORT,
          path: "/session-title",
          body: { terminalId: TERM, sessionId: "s1", agent: "claude", transcriptPath: "/tmp/t.jsonl" },
        },
      ]);
    });

    test("stop posts title, notify, and handler-event in that order", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "stop",
        stdin: JSON.stringify({ session_id: "s2", transcript_path: "/tmp/stop.jsonl" }),
      });
      expect(posts).toEqual([
        {
          port: PORT,
          path: "/session-title",
          body: { terminalId: TERM, sessionId: "s2", agent: "claude", transcriptPath: "/tmp/stop.jsonl" },
        },
        {
          port: PORT,
          path: "/notify",
          body: {
            type: "task_complete",
            agent: "claude",
            terminalId: TERM,
            transcriptPath: "/tmp/stop.jsonl",
          },
        },
        {
          port: PORT,
          path: "/handler-event",
          body: {
            terminalId: TERM,
            agent: "claude",
            event: "turn_end",
            transcriptPath: "/tmp/stop.jsonl",
            sessionId: "s2",
          },
        },
      ]);
    });

    test("stop omits a null transcript everywhere but the handler post", async () => {
      // /session-title omits it because the path it carries is PERSISTED:
      // setAgentSession falls back to the stored path only for a nullish
      // report, so "" would overwrite the real one for the rest of the session.
      // /handler-event is per-event state that nothing keeps, so its "" stands.
      const posts = await hookPosts({
        agent: name,
        event: "stop",
        stdin: JSON.stringify({ session_id: "s4", transcript_path: null }),
      });
      expect(posts.map((p) => p.body)).toEqual([
        { terminalId: TERM, sessionId: "s4", agent: "claude" },
        { type: "task_complete", agent: "claude", terminalId: TERM },
        { terminalId: TERM, agent: "claude", event: "turn_end", transcriptPath: "", sessionId: "s4" },
      ]);
    });

    // The prompt rides along, so the session can be named at the first message
    // instead of waiting for a turn to end.
    test("user-prompt posts a turn-start and a title request carrying the prompt", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "user-prompt",
        stdin: JSON.stringify({ session_id: "s1", prompt: "hi" }),
      });
      expect(posts).toEqual([
        { port: PORT, path: "/turn-start", body: { terminalId: TERM } },
        {
          port: PORT,
          path: "/session-title",
          body: {
            terminalId: TERM,
            sessionId: "s1",
            agent: "claude",
            prompt: "hi",
          },
        },
      ]);
    });

    // A slash command is the user invoking a command, not describing a task.
    // The post still goes out — it carries the resume id — but withholding the
    // prompt sends naming down the on-disk read instead of spending the
    // session's one attempt on a title that describes the command.
    test("user-prompt withholds a slash command from the title request", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "user-prompt",
        stdin: JSON.stringify({ session_id: "s1", prompt: "/commit --amend" }),
      });
      expect(posts).toEqual([
        { port: PORT, path: "/turn-start", body: { terminalId: TERM } },
        {
          port: PORT,
          path: "/session-title",
          body: { terminalId: TERM, sessionId: "s1", agent: "claude" },
        },
      ]);
    });

    test("a non-waiting notification is a permission_request", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "notification",
        stdin: JSON.stringify({ message: "Claude needs permission", session_id: "s3", transcript_path: "/t" }),
      });
      expect(posts).toEqual([
        {
          port: PORT,
          path: "/handler-event",
          body: {
            terminalId: TERM,
            agent: "claude",
            event: "awaiting_input",
            transcriptPath: "/t",
            sessionId: "s3",
            // The half that keeps the host's stale-nudge drop from silencing a
            // genuine block: it must read the SAME classification the /notify
            // below carries, which lands after it.
            idleNudge: false,
          },
        },
        {
          port: PORT,
          path: "/notify",
          body: { type: "permission_request", terminalId: TERM, message: "Claude needs permission" },
        },
      ]);
    });

    test("a /waiting/i notification is awaiting_input, but the handler event never is", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "notification",
        stdin: JSON.stringify({ message: "Claude is WAITING for your input" }),
      });
      expect(posts.map((p) => p.body)).toEqual([
        {
          terminalId: TERM, agent: "claude", event: "awaiting_input",
          transcriptPath: "", sessionId: "", idleNudge: true,
        },
        { type: "awaiting_input", terminalId: TERM, message: "Claude is WAITING for your input" },
      ]);
    });

    test("an event outside the allowlist posts nothing", async () => {
      expect(await hookPosts({ agent: name, event: "agent-stop", stdin: "{}" })).toEqual([]);
    });

    test("tool-done posts /turn-activity", async () => {
      const posts = await hookPosts({ agent: name, event: "tool-done", stdin: JSON.stringify({ session_id: "s1" }) });
      expect(posts).toEqual([{ port: PORT, path: "/turn-activity", body: { terminalId: TERM } }]);
    });
  });

  describe("codex (hook name: codex)", () => {
    const name = HOOK_NAME.codex!;

    test("after-agent reads the ARGV payload and posts title plus turn-end", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "after-agent",
        payload: JSON.stringify({ "thread-id": "thread-1" }),
      });
      expect(posts).toEqual([
        // No transcriptPath key at all: codex has no followable transcript here.
        { port: PORT, path: "/session-title", body: { terminalId: TERM, sessionId: "thread-1", agent: "codex" } },
        { port: PORT, path: "/handler-event", body: { terminalId: TERM, agent: "codex", event: "turn_end" } },
      ]);
    });

    test("after-agent accepts the underscore thread-id spelling", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "after-agent",
        payload: JSON.stringify({ thread_id: "thread-2" }),
      });
      expect(posts[0]?.body).toEqual({ terminalId: TERM, sessionId: "thread-2", agent: "codex" });
    });

    test("legacy permission-request does not notify before automatic review", async () => {
      expect(await hookPosts({ agent: name, event: "permission-request", stdin: "{}" })).toEqual([]);
    });

    test("stop forwards last_assistant_message", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "stop",
        stdin: JSON.stringify({ last_assistant_message: "  Refactored the parser  " }),
      });
      expect(posts).toEqual([
        {
          port: PORT,
          path: "/notify",
          body: { type: "task_complete", terminalId: TERM, message: "Refactored the parser" },
        },
      ]);
    });

    test("stop still notifies when the payload is unreadable", async () => {
      // Deliberate parse-failure fallthrough: a turn-end notification must
      // survive a payload we cannot read.
      for (const stdin of ["not json at all", JSON.stringify({ last_assistant_message: null })]) {
        expect(await hookPosts({ agent: name, event: "stop", stdin })).toEqual([
          { port: PORT, path: "/notify", body: { type: "task_complete", terminalId: TERM } },
        ]);
      }
    });

    test("session-start posts the hook-alive trust-drift probe", async () => {
      expect(await hookPosts({ agent: name, event: "session-start", stdin: "{}" })).toEqual([
        { port: PORT, path: "/hook-alive", body: { terminalId: TERM } },
      ]);
    });

    test("session-start posts nothing without a terminal id", async () => {
      expect(
        await hookPosts({
          agent: name,
          event: "session-start",
          stdin: "{}",
          env: { ANTGRID_TERMINAL_ID: undefined },
        }),
      ).toEqual([]);
    });

    test("post-tool-use posts /turn-activity", async () => {
      expect(await hookPosts({ agent: name, event: "post-tool-use", stdin: "{}" })).toEqual([
        { port: PORT, path: "/turn-activity", body: { terminalId: TERM } },
      ]);
    });
  });

  describe("cursor-agent (hook name: cursor)", () => {
    const name = HOOK_NAME["cursor-agent"]!;

    test("session-start strips a BOM and posts a title with no transcript path", async () => {
      const posts = await hookPosts({
        agent: name,
        event: "session-start",
        stdin: `\uFEFF${JSON.stringify({ session_id: "cursor-1", transcript_path: "/t" })}`,
      });
      expect(posts).toEqual([
        { port: PORT, path: "/session-title", body: { terminalId: TERM, sessionId: "cursor-1", agent: "cursor" } },
      ]);
    });

    test("stop notifies only for a completed status", async () => {
      expect(
        await hookPosts({ agent: name, event: "stop", stdin: JSON.stringify({ status: "completed" }) }),
      ).toEqual([{ port: PORT, path: "/notify", body: { type: "task_complete", terminalId: TERM } }]);
      expect(
        await hookPosts({ agent: name, event: "stop", stdin: JSON.stringify({ status: "aborted" }) }),
      ).toEqual([]);
    });

    test("cursor never posts a handler event", async () => {
      const posts = [
        ...(await hookPosts({ agent: name, event: "session-start", stdin: JSON.stringify({ session_id: "c" }) })),
        ...(await hookPosts({ agent: name, event: "stop", stdin: JSON.stringify({ status: "completed" }) })),
      ];
      expect(posts.some((p) => p.path === "/handler-event")).toBe(false);
    });
  });

  describe("github-copilot (hook name: github-copilot)", () => {
    const name = HOOK_NAME["github-copilot"]!;

    test("session-start posts a plain title", async () => {
      expect(
        await hookPosts({ agent: name, event: "session-start", stdin: JSON.stringify({ sessionId: "c1" }) }),
      ).toEqual([
        { port: PORT, path: "/session-title", body: { terminalId: TERM, sessionId: "c1", agent: "github-copilot" } },
      ]);
    });

    test("agent-stop closes the turn and marks the title post titleOnly", async () => {
      expect(
        await hookPosts({ agent: name, event: "agent-stop", stdin: JSON.stringify({ sessionId: "c1" }) }),
      ).toEqual([
        { port: PORT, path: "/handler-event", body: { terminalId: TERM, agent: "github-copilot", event: "turn_end" } },
        {
          port: PORT,
          path: "/session-title",
          body: { terminalId: TERM, sessionId: "c1", agent: "github-copilot", titleOnly: true },
        },
      ]);
    });

    test("user-prompt opens the turn and post-tool-use reports activity", async () => {
      const payload = JSON.stringify({ sessionId: "c1", prompt: "fix the build" });
      expect(await hookPosts({ agent: name, event: "user-prompt", stdin: payload })).toEqual([
        { port: PORT, path: "/turn-start", body: { terminalId: TERM } },
      ]);
      expect(
        await hookPosts({ agent: name, event: "post-tool-use", stdin: JSON.stringify({ sessionId: "c1", toolName: "bash" }) }),
      ).toEqual([{ port: PORT, path: "/turn-activity", body: { terminalId: TERM } }]);
    });

    test("agent-stop closes the turn even on a payload it cannot read", async () => {
      expect(await hookPosts({ agent: name, event: "agent-stop", stdin: "not json" })).toEqual([
        { port: PORT, path: "/handler-event", body: { terminalId: TERM, agent: "github-copilot", event: "turn_end" } },
      ]);
    });

    test("user-prompt and post-tool-use post nothing without a terminal id", async () => {
      for (const event of ["user-prompt", "post-tool-use"]) {
        expect(
          await hookPosts({ agent: name, event, stdin: JSON.stringify({ sessionId: "c1" }), env: { ANTGRID_TERMINAL_ID: "" } }),
        ).toEqual([]);
      }
    });

    test("all six session-id spellings resolve, in precedence order", async () => {
      const spellings: Array<[unknown, string]> = [
        [{ sessionId: "a" }, "a"],
        [{ session_id: "b" }, "b"],
        [{ session: { id: "c" } }, "c"],
        [{ session: { sessionId: "d" } }, "d"],
        [{ conversationId: "e" }, "e"],
        [{ conversation_id: "f" }, "f"],
        // Precedence: flat camel/snake, then nested, then conversation.
        [{ conversation_id: "last", session: { id: "mid" }, sessionId: "first" }, "first"],
        [{ conversation_id: "last", session: { id: "mid" } }, "mid"],
      ];
      for (const [payload, expected] of spellings) {
        const posts = await hookPosts({
          agent: name,
          event: "session-start",
          stdin: JSON.stringify(payload),
        });
        expect(posts[0]?.body).toMatchObject({ sessionId: expected });
      }
    });

    test("copilot alone falls back to the <abDir>/api.port file", async () => {
      const dir = "C:/Users/test/.antgrid";
      expect(
        await hookPosts({
          agent: name,
          event: "session-start",
          stdin: JSON.stringify({ sessionId: "c1" }),
          env: { ANTGRID_API_PORT: "", ANTGRID_DIR: dir },
          files: { [`${dir}/api.port`]: "43124\n" },
        }),
      ).toEqual([
        { port: 43124, path: "/session-title", body: { terminalId: TERM, sessionId: "c1", agent: "github-copilot" } },
      ]);
      // Every other agent gets no such fallback.
      expect(
        await hookPosts({
          agent: "claude",
          event: "session-start",
          stdin: JSON.stringify({ session_id: "s1" }),
          env: { ANTGRID_API_PORT: "", ANTGRID_DIR: dir },
          files: { [`${dir}/api.port`]: "43124\n" },
        }),
      ).toEqual([]);
    });
  });

  for (const key of AGENT_KEYS.filter((k) => HOOK_NAME[k] === null)) {
    test(`${key} has no hook-runner name and posts nothing`, async () => {
      for (const event of ["session-start", "stop", "after-agent", "agent-stop", "notification"]) {
        expect(await hookPosts({ agent: key, event, stdin: "{}" })).toEqual([]);
      }
    });
  }

  test("opencode's plugin wire name is not a hook-runner name either", async () => {
    for (const event of ["session-start", "stop"]) {
      expect(await hookPosts({ agent: "opencode", event, stdin: "{}" })).toEqual([]);
    }
  });

  test("an out-of-range port drops every post", async () => {
    expect(
      await hookPosts({
        agent: "claude",
        event: "stop",
        stdin: "{}",
        env: { ANTGRID_API_PORT: "70000" },
      }),
    ).toEqual([]);
  });
});

// ---------------------------------------------------------------------------
// Concern: handler context
//
// The tier<->hint invariant lives here: a transcriptPath comes back only when
// the source is a followable FILE, never synthesized.
// ---------------------------------------------------------------------------

const CODEX_THREAD = "019f8e9e-acc9-78a2-8f61-803e7bbabac3";

function claudeTranscript(texts: string[]): string {
  const path = join(tmp("ab-spec-cl-"), "t.jsonl");
  writeFileSync(path, texts.map((t) => JSON.stringify({ type: "user", message: { content: t } })).join("\n"), "utf8");
  return path;
}

function codexHome(lines: object[]): string {
  const home = tmp("ab-spec-cx-");
  const dir = join(home, "sessions", "2026", "07", "28");
  mkdirSync(dir, { recursive: true });
  writeFileSync(
    join(dir, `rollout-x-${CODEX_THREAD}.jsonl`),
    lines.map((l) => JSON.stringify(l)).join("\n"),
    "utf8",
  );
  return home;
}

function opencodeDb(texts: string[]): string {
  const path = join(tmp("ab-spec-oc-"), "opencode.db");
  const db = new Database(path);
  db.exec(`
    CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
    CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
  `);
  texts.forEach((t, i) => {
    db.query("INSERT INTO message VALUES (?, ?, ?, ?, ?)").run(`msg_${i}`, "ses_1", i, i, JSON.stringify({ role: "user" }));
    db.query("INSERT INTO part VALUES (?, ?, ?, ?, ?, ?)").run(`prt_${i}`, `msg_${i}`, "ses_1", i, i, JSON.stringify({ type: "text", text: t }));
  });
  db.close();
  return path;
}

describe("handler context", () => {
  test("claude-code reads the transcript and echoes its input path", async () => {
    const path = claudeTranscript(["hello"]);
    const c = await assembleContext({
      tool: "claude-code",
      transcriptPath: path,
      recentPty: "ignored",
      purpose: "decide",
    });
    expect(c.source).toBe("transcript");
    expect(c.text).toBe("hello");
    expect(c.transcriptPath).toBe(path);
  });

  test("codex resolves the rollout and returns the path it found", async () => {
    const home = codexHome([{ type: "event_msg", payload: { type: "agent_message", message: "built it" } }]);
    const c = await assembleContext({
      tool: "codex",
      agentSessionId: CODEX_THREAD,
      recentPty: "ignored",
      purpose: "decide",
      adapterOptions: { "codex": { codexHome: home } },
    });
    expect(c.source).toBe("transcript");
    expect(c.text).toBe("built it");
    expect(c.transcriptPath).toContain(`${CODEX_THREAD}.jsonl`);
  });

  test("codex withholds the path when the rollout exists but yields no messages", async () => {
    const home = codexHome([{ type: "world_state", payload: {} }]);
    const c = await assembleContext({
      tool: "codex",
      agentSessionId: CODEX_THREAD,
      recentPty: "tail",
      purpose: "decide",
      adapterOptions: { "codex": { codexHome: home } },
    });
    expect(c.source).toBe("pty");
    expect(c.transcriptPath).toBeUndefined();
  });

  test("opencode reads the db and deliberately returns NO transcriptPath", async () => {
    const c = await assembleContext({
      tool: "opencode",
      agentSessionId: "ses_1",
      recentPty: "ignored",
      purpose: "decide",
      adapterOptions: { "opencode": { opencodeDbPath: opencodeDb(["question", "answer"]) } },
    });
    expect(c.source).toBe("transcript");
    expect(c.text).toBe("question\n---\nanswer");
    expect(c.transcriptPath).toBeUndefined();
  });

  // The remaining agents have no transcript reader: even handed a real claude
  // transcript, a real codex home and a real opencode db, they fall to PTY.
  for (const key of ["cursor-agent", "github-copilot", "kilo", "kimi", "mistral-vibe"] as const) {
    test(`${key} has no transcript reader and falls back to PTY`, async () => {
      const c = await assembleContext({
        tool: key,
        transcriptPath: claudeTranscript(["hello"]),
        agentSessionId: CODEX_THREAD,
        recentPty: "\x1b[32m$ build ok\x1b[0m",
        purpose: "decide",
        adapterOptions: { "codex": { codexHome: codexHome([{ type: "event_msg", payload: { type: "agent_message", message: "built it" } }]) }, "opencode": { opencodeDbPath: opencodeDb(["question"]) } },
      });
      expect(c.source).toBe("pty");
      expect(c.text).toBe("$ build ok");
      expect(c.transcriptPath).toBeUndefined();
    });
  }
});

// ---------------------------------------------------------------------------
// Concern: update specs
// ---------------------------------------------------------------------------

describe("update specs", () => {
  const expected: PerAgent<{ npmPackage: string; command: string; updateArgs: string[]; readState: boolean } | null> = {
    "claude-code": { npmPackage: "@anthropic-ai/claude-code", command: "claude", updateArgs: ["update"], readState: false },
    codex: { npmPackage: "@openai/codex", command: "codex", updateArgs: ["update"], readState: true },
    opencode: { npmPackage: "@opencode/cli", command: "opencode", updateArgs: ["upgrade"], readState: false },
    // IDE-bound, no self-updater: a request fails soft rather than throwing.
    "cursor-agent": null,
    "github-copilot": null,
    kilo: null,
    kimi: null,
    "mistral-vibe": null,
  };

  for (const key of AGENT_KEYS) {
    test(key, () => {
      const spec = updateSpecFor(key);
      const want = expected[key];
      if (!want) {
        expect(spec).toBeNull();
        return;
      }
      // The tool id must round-trip: the SAME string flows detection →
      // agent:updateAvailable → app echo → agent:update → session filter.
      expect(spec?.tool).toBe(key);
      if (spec && "check" in spec) throw new Error("Expected a CLI updater");
      expect(spec?.npmPackage).toBe(want.npmPackage);
      expect(spec?.command).toBe(want.command);
      const args = spec?.updateArgs;
      // A version-aware updater is pinned at the current major line.
      expect(typeof args === "function" ? args("2.2.6") : args).toEqual(want.updateArgs);
      expect(typeof spec?.readState).toBe(want.readState ? "function" : "undefined");
    });
  }

  test("an unregistered tool fails soft", () => {
    expect(updateSpecFor("some-future-agent")).toBeNull();
  });
});
