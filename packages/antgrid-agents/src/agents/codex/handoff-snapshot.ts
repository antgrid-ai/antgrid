import {
  ByteBudget,
  HandoffSnapshotError,
  SAFE_NATIVE_ID,
  copyWholeLines,
  refusesRealStoreUnderTest,
  writePrefix,
  type HandoffFile,
  type HandoffSnapshotFn,
  type RolloutSource,
} from "../handoff";
import { codexHomeDir } from "./home";
import {
  MAX_LINEAGE_DEPTH,
  baseSegment,
  locateThreadRollout,
  rolloutKey,
  wholeLineLength,
  type Segment,
} from "./rollout-locate";

/** A forked or rolled-back thread keeps its earlier turns, including the
 * original task, in another file that its first record points into. */
async function lineage(leaf: RolloutSource, home: string, signal: AbortSignal): Promise<Segment[]> {
  const chain: Segment[] = [{ source: leaf }];
  const visited = new Set([rolloutKey(leaf)]);
  for (;;) {
    const base = await baseSegment(chain[chain.length - 1]!.source, visited, { home, signal });
    if (!base) return chain;
    if (chain.length > MAX_LINEAGE_DEPTH) {
      throw new HandoffSnapshotError("UNREADABLE", "A Codex thread's history is chained too deeply to copy.");
    }
    visited.add(rolloutKey(base.source));
    chain.push(base);
  }
}

export const codexSnapshot: HandoffSnapshotFn = async (opts) => {
  const threadId = opts.agentSessionId;
  if (!threadId || !SAFE_NATIVE_ID.test(threadId)) return undefined;
  if (refusesRealStoreUnderTest(opts.codexHome)) return undefined;
  const home = opts.codexHome ?? codexHomeDir();

  const leaf = await locateThreadRollout(threadId, opts.transcriptPath, { home, signal: opts.signal });
  if (!leaf) return undefined;
  // Root first, so the file a reader opens first holds the original task.
  const segments = (await lineage(leaf, home, opts.signal)).reverse();

  const budget = new ByteBudget(undefined, opts.signal);
  const files: HandoffFile[] = [];
  for (const [index, segment] of segments.entries()) {
    const name = `codex-rollout-${String(index + 1).padStart(2, "0")}.jsonl`;
    const isLeaf = index === segments.length - 1;
    const { source } = segment;
    if (isLeaf && !source.compressed) {
      files.push(await copyWholeLines(source.path, opts.outDir, name, "transcript", budget));
      continue;
    }
    // A compressed leaf is immutable (Codex only compresses idle rollouts), so
    // measuring its last whole line first cannot race an append.
    const end = isLeaf ? await wholeLineLength(source) : segment.end!;
    files.push(
      await writePrefix(
        source,
        end,
        opts.outDir,
        name,
        { role: isLeaf ? "transcript" : "segment", sourcePath: source.path, sourceRange: { start: 0, end } },
        budget,
      ),
    );
  }

  return {
    agent: "codex",
    agentSessionId: threadId,
    // No .zst bytes are kept: no target agent can grep zstd.
    method: segments.some((s) => s.source.compressed) ? "decompress" : "copy",
    primary: files[files.length - 1]!.name,
    files,
    references: [],
    redactions: [],
    warnings: [],
  };
};
