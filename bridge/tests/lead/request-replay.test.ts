import { describe, expect, test } from "bun:test";
import { LeadRequestReplay, type LeadResultBody } from "../../src/lead/core-binding";
import { REQUEST_REPLAY_MAX, REQUEST_REPLAY_TTL_MS } from "../../src/lead/contracts";

const ok = (n: number): LeadResultBody => ({ ok: true, result: { n } });

describe("LeadRequestReplay", () => {
  test("a repeated requestId answers from the cache", async () => {
    const replay = new LeadRequestReplay();
    let runs = 0;
    const fn = async () => ok(++runs);
    const first = await replay.run("c1", "r1", fn);
    const second = await replay.run("c1", "r1", fn);
    expect(runs).toBe(1);
    expect(second).toEqual(first);
  });

  test("an in-flight repeat awaits the same result", async () => {
    const replay = new LeadRequestReplay();
    let runs = 0;
    let release!: () => void;
    const gate = new Promise<void>((r) => { release = r; });
    const fn = async () => { runs += 1; await gate; return ok(7); };
    const a = replay.run("c1", "r1", fn);
    const b = replay.run("c1", "r1", fn);
    release();
    expect(await a).toEqual(await b);
    expect(runs).toBe(1);
  });

  test("a result is never replayed to a different client key", async () => {
    const replay = new LeadRequestReplay();
    let runs = 0;
    const fn = async () => ok(++runs);
    await replay.run("c1", "r1", fn);
    const other = await replay.run("c2", "r1", fn);
    expect(runs).toBe(2);
    expect(other).toEqual(ok(2));
  });

  test("entries expire after REQUEST_REPLAY_TTL_MS and the oldest goes past REQUEST_REPLAY_MAX", async () => {
    let now = 1_000;
    const replay = new LeadRequestReplay({ now: () => now });
    let runs = 0;
    const fn = async () => ok(++runs);
    await replay.run("c", "r", fn);
    now += REQUEST_REPLAY_TTL_MS - 1;
    await replay.run("c", "r", fn);
    expect(runs).toBe(1);
    now += 1;
    await replay.run("c", "r", fn);
    expect(runs).toBe(2);

    const small = new LeadRequestReplay({ max: 2, now: () => now });
    runs = 0;
    await small.run("c", "a", fn);
    await small.run("c", "b", fn);
    await small.run("c", "c", fn);
    expect(runs).toBe(3);
    await small.run("c", "b", fn);
    await small.run("c", "c", fn);
    expect(runs).toBe(3);
    await small.run("c", "a", fn);
    expect(runs).toBe(4);
    expect(REQUEST_REPLAY_MAX).toBeGreaterThan(2);
  });
});
