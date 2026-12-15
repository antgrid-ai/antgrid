// A hook runs inside the agents package and cannot import the bridge's command
// matchers, so it judges a command line by loose tokens. Over-matching is
// deliberate: a false positive costs one approval card, while a miss lets a
// publish skip the bridge.

const PUBLISH_WORDS = new Set(["push", "publish", "send-email", "dcommit", "deploy", "release"]);
const SEGMENT_SPLIT = /&&|\|\||[;|&\r\n]/;
const ENCODED_COMMAND = /(^|\s)-(encodedcommand|enc|ec)(\s|$)/i;

// The shell removes quotes and backslashes inside a word ("pu""sh", pus\h), so a token is judged
// with them gone wherever they sit, not only at its ends.
const NOISE = /["'`\\]/g;

function words(segment: string): string[] {
  return segment
    .split(/\s+/)
    .map((w) => w.replace(NOISE, "").replace(/^\(+|\)+$/g, "").toLowerCase())
    .filter(Boolean);
}

function head(segment: string): string {
  const first = segment.trim().split(/\s+/)[0] ?? "";
  return first.replace(/["'`(]/g, "").replace(/^.*[\\/]/, "").replace(NOISE, "").toLowerCase();
}

export function isPublishShaped(command: string): boolean {
  if (ENCODED_COMMAND.test(command)) return true;
  for (const segment of command.split(SEGMENT_SPLIT)) {
    const tokens = words(segment);
    if (tokens.length === 0) continue;
    const h = head(segment);
    if (h === "gh" || h === "gh.exe") return true;
    // "push" as a substring catches an alias or a variable that spells it; "alias." is a `git -c alias.x=...`
    // definition, which can name a publish without the word appearing in any later token.
    if (tokens.some((t) => PUBLISH_WORDS.has(t) || t.includes("push") || t.includes("alias."))) return true;
  }
  return false;
}

const GIT_HOST_SERVER = /git|bitbucket|gitea|forge/i;
const REMOTE_WRITE_TOOL = /^(create|update|delete|push|merge|fork|add|edit|close|reopen)_/i;
const REMOTE_WRITE_ANYWHERE = /create_or_update_file|push_files|update_file|delete_file|create_branch|create_repository/i;

export function isPublishShapedToolName(name: string): boolean {
  if (!name.startsWith("mcp__")) return false;
  if (/push|publish|pull_request|create_pr|release|merge/i.test(name) || REMOTE_WRITE_ANYWHERE.test(name)) return true;
  const [, server = "", ...rest] = name.split("__");
  return GIT_HOST_SERVER.test(server) && REMOTE_WRITE_TOOL.test(rest.join("__"));
}
