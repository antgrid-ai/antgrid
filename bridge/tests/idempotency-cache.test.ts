import { describe, expect, test } from "bun:test";
import { IDEMPOTENCY_CACHE_MAX_ENTRIES, IDEMPOTENCY_CACHE_TTL_MS, IdempotencyCache, type IdempotencyClaim } from "../src/idempotency-cache";

function lead<R>(claim: IdempotencyClaim<R>): Extract<IdempotencyClaim<R>, { state: "new" }> {
  if (claim.state !== "new") throw new Error(`expected a new claim, got ${claim.state}`);
  return claim;
}

function clock(start = 1_000) {
  let t = start;
  return { now: () => t, advance: (ms: number) => { t += ms; } };
}

describe("IdempotencyCache", () => {
  test("the defaults are the documented cap and ten-minute TTL", () => {
    expect(IDEMPOTENCY_CACHE_MAX_ENTRIES).toBe(256);
    expect(IDEMPOTENCY_CACHE_TTL_MS).toBe(600_000);
  });

  test("a first claim leads; a duplicate before settle joins; after settle it is done", async () => {
    const cache = new IdempotencyCache<string>();
    const leader = lead(cache.claim("k"));

    const joiner = cache.claim("k");
    expect(joiner.state).toBe("inflight");

    leader.settle("reply");
    expect(await (joiner as Extract<IdempotencyClaim<string>, { state: "inflight" }>).reply).toBe("reply");

    const after = cache.claim("k");
    expect(after).toEqual({ state: "done", reply: "reply" });
  });

  test("distinct keys never share a claim", () => {
    const cache = new IdempotencyCache<string>();
    lead(cache.claim("a")).settle("A");
    expect(cache.claim("b").state).toBe("new");
  });

  test("release resolves joiners with undefined and frees the key for a fresh leader", async () => {
    const cache = new IdempotencyCache<string>();
    const leader = lead(cache.claim("k"));
    const joiner = cache.claim("k") as Extract<IdempotencyClaim<string>, { state: "inflight" }>;

    leader.release();
    expect(await joiner.reply).toBeUndefined();
    expect(cache.size).toBe(0);
    expect(cache.claim("k").state).toBe("new");
  });

  test("only the first of settle and release has any effect", async () => {
    const cache = new IdempotencyCache<string>();
    const settledFirst = lead(cache.claim("s"));
    settledFirst.settle("kept");
    settledFirst.release();
    settledFirst.settle("ignored");
    expect(cache.claim("s")).toEqual({ state: "done", reply: "kept" });

    const releasedFirst = lead(cache.claim("r"));
    releasedFirst.release();
    releasedFirst.settle("ignored");
    expect(cache.claim("r").state).toBe("new");
  });

  test("a stale leader's release cannot drop the entry of the leader that replaced it", () => {
    const cache = new IdempotencyCache<string>();
    const first = lead(cache.claim("k"));
    first.release();
    const second = lead(cache.claim("k"));
    first.release();
    expect(cache.claim("k").state).toBe("inflight");
    second.settle("second");
    expect(cache.claim("k")).toEqual({ state: "done", reply: "second" });
  });

  test("a done entry expires a TTL after settle, not after claim", () => {
    const c = clock();
    const cache = new IdempotencyCache<string>({ ttlMs: 100, now: c.now });
    const leader = lead(cache.claim("k"));
    c.advance(500); // a long-running action must not shorten its own TTL
    leader.settle("reply");

    c.advance(99);
    expect(cache.claim("k").state).toBe("done");
    c.advance(1);
    expect(cache.size).toBe(0);
    expect(cache.claim("k").state).toBe("new");
  });

  test("a done hit does not extend the TTL", () => {
    const c = clock();
    const cache = new IdempotencyCache<string>({ ttlMs: 100, now: c.now });
    lead(cache.claim("k")).settle("reply");
    c.advance(60);
    expect(cache.claim("k").state).toBe("done");
    c.advance(40);
    expect(cache.claim("k").state).toBe("new");
  });

  test("an in-flight entry never expires, however long the action runs", () => {
    const c = clock();
    const cache = new IdempotencyCache<string>({ ttlMs: 100, now: c.now });
    lead(cache.claim("k"));
    c.advance(10_000);
    expect(cache.size).toBe(1);
    expect(cache.claim("k").state).toBe("inflight");
  });

  test("over the cap the least recently used done entry is evicted", () => {
    const cache = new IdempotencyCache<string>({ maxEntries: 2 });
    lead(cache.claim("a")).settle("A");
    lead(cache.claim("b")).settle("B");
    expect(cache.claim("a").state).toBe("done"); // a is now the most recent

    lead(cache.claim("c")).settle("C");
    expect(cache.size).toBe(2);
    expect(cache.claim("a").state).toBe("done");
    expect(cache.claim("c").state).toBe("done");
    expect(cache.claim("b").state).toBe("new");
  });

  test("in-flight entries are never evicted and do not count against the cap", async () => {
    const cache = new IdempotencyCache<string>({ maxEntries: 1 });
    const running = [lead(cache.claim("x")), lead(cache.claim("y")), lead(cache.claim("z"))];
    lead(cache.claim("done-1")).settle("1");
    lead(cache.claim("done-2")).settle("2");

    // The just-settled reply survives in-flight pressure; the older done one goes.
    expect(cache.size).toBe(4);
    expect(cache.claim("done-2").state).toBe("done");
    expect(cache.claim("done-1").state).toBe("new");
    for (const key of ["x", "y", "z"]) expect(cache.claim(key).state).toBe("inflight");

    running[0]!.settle("X");
    expect(cache.claim("x").state).toBe("done");
    expect(cache.claim("done-2").state).toBe("new");
  });

  test("the in-flight promise resolves, never rejects, when the leader releases", async () => {
    const cache = new IdempotencyCache<string>();
    const leader = lead(cache.claim("k"));
    const joiner = cache.claim("k") as Extract<IdempotencyClaim<string>, { state: "inflight" }>;
    leader.release();
    await expect(joiner.reply).resolves.toBeUndefined();
  });
});
