// A hook runs inside the agents package and cannot import the bridge's command
// matchers, so it judges a command line by loose tokens. Over-matching is
// deliberate: a false positive costs one approval card, while a miss lets a
// publish skip the bridge.

const PUBLISH_WORDS = new Set(["push", "publish", "send-email", "dcommit", "deploy", "release"]);
const SEGMENT_SPLIT = /&&|\|\||[;|&\r\n]/;
const ENCODED_COMMAND = /(^|\s)-(encodedcommand|enc|ec)(\s|$)/i;

function words(segment: string): string[] {
  return segment
    .split(/\s+/)
    .map((w) => w.replace(/^["'`(]+|["'`)]+$/g, "").toLowerCase())
    .filter(Boolean);
}

export function isPublishShaped(command: string): boolean {
  if (ENCODED_COMMAND.test(command)) return true;
  for (const segment of command.split(SEGMENT_SPLIT)) {
    const tokens = words(segment);
    if (tokens.length === 0) continue;
    const head = tokens[0]!.replace(/^.*[\\/]/, "");
    if (head === "gh" || head === "gh.exe") return true;
    if (tokens.some((t) => PUBLISH_WORDS.has(t))) return true;
  }
  return false;
}

export function isPublishShapedToolName(name: string): boolean {
  return name.startsWith("mcp__") && /push|publish|pull_request|create_pr|release|merge/i.test(name);
}
