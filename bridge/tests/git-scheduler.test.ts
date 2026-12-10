import { describe, it, expect } from "bun:test";
import { GitScheduler, type FetchRequest } from "../src/git-scheduler";
import type { FetchRunOptions, FetchRunResult } from "../src/git-fetch";

function deferred<T = void>() {
  let resolve!: (v: T) => void;
  const promise = new Promise<T>((r) => { resolve = r; });
  return { promise, resolve };
}
const tick = () => new Promise<void>((r) => setTimeout(r, 0));

const OK: FetchRunResult = { ok: true, exitCode: 0, killed: null, stderr: "", failureKind: null };
const fail = (kind: FetchRunResult["failureKind"] = "unknown", stderr = ""): FetchRunResult => ({
  ok: false, exitCode: 1, killed: null, stderr, failureKind: kind,
});

function req(repo: string, branch: string, remote = "origin"): FetchRequest {
  return { repoKey: `/tmp/${repo}/.git`, commonDir: `/tmp/${repo}/.git`, cwd: `/tmp/${repo}`, remote, branch };
}

function fakeFetch(results: (call: number) => FetchRunResult | Promise<FetchRunResult> = () => OK) {
  const calls: FetchRunOptions[] = [];
  const fn = async (o: FetchRunOptions) => {
    calls.push(o);
    return results(calls.length);
  };
  return { fn: fn as never, calls };
}

describe("refresh queue", () => {
  it("never runs more than maxRefreshes at once", async () => {
    const s = new GitScheduler({ maxRefreshes: 4 });
    let running = 0;
    let peak = 0;
    const gates = Array.from({ length: 6 }, () => deferred());
    const ps = gates.map((g, i) =>
      s.refresh(`k${i}`, "poll", async () => {
        running++;
        peak = Math.max(peak, running);
        await g.promise;
        running--;
      }));
    await tick();
    expect(running).toBe(4);
    gates.forEach((g) => g.resolve());
    await Promise.all(ps);
    expect(peak).toBe(4);
    expect(s.stats.refreshesRun).toBe(6);
  });

  it("starts edge before event before poll", async () => {
    const s = new GitScheduler({ maxRefreshes: 1 });
    const order: string[] = [];
    const gate = deferred();
    const first = s.refresh("a", "poll", async () => { await gate.promise; });
    const ps = [
      s.refresh("p", "poll", async () => { order.push("poll"); }),
      s.refresh("e", "event", async () => { order.push("event"); }),
      s.refresh("g", "edge", async () => { order.push("edge"); }),
    ];
    gate.resolve();
    await Promise.all([first, ...ps]);
    expect(order).toEqual(["edge", "event", "poll"]);
  });

  it("raises a queued job's priority when a more urgent caller joins", async () => {
    const s = new GitScheduler({ maxRefreshes: 1 });
    const order: string[] = [];
    const gate = deferred();
    const first = s.refresh("a", "poll", async () => { await gate.promise; });
    const ps = [
      s.refresh("x", "poll", async () => { order.push("x"); }),
      s.refresh("y", "event", async () => { order.push("y"); }),
      s.refresh("x", "edge", async () => { order.push("x"); }),
    ];
    gate.resolve();
    await Promise.all([first, ...ps]);
    expect(order).toEqual(["x", "y"]);
  });

  it("coalesces calls for a queued key into one run", async () => {
    const s = new GitScheduler({ maxRefreshes: 1 });
    const gate = deferred();
    const blocker = s.refresh("blocker", "poll", async () => { await gate.promise; });
    let runs = 0;
    const job = async () => { runs++; };
    const a = s.refresh("k", "poll", job);
    const b = s.refresh("k", "poll", job);
    const c = s.refresh("k", "poll", job);
    expect(b).toBe(a);
    expect(c).toBe(a);
    gate.resolve();
    await Promise.all([blocker, a]);
    expect(runs).toBe(1);
  });

  it("a call during a run queues exactly one follow-up", async () => {
    const s = new GitScheduler();
    const gate = deferred();
    let runs = 0;
    const job = async () => { runs++; if (runs === 1) await gate.promise; };
    const first = s.refresh("k", "poll", job);
    await tick();
    const b = s.refresh("k", "poll", job);
    const c = s.refresh("k", "poll", job);
    expect(c).toBe(b);
    expect(b).not.toBe(first);
    await tick();
    expect(runs).toBe(1);
    gate.resolve();
    await Promise.all([first, b, c]);
    expect(runs).toBe(2);
  });

  it("a throwing job resolves and frees its slot", async () => {
    const s = new GitScheduler({ maxRefreshes: 1 });
    await s.refresh("a", "poll", async () => { throw new Error("boom"); });
    let ran = false;
    await s.refresh("b", "poll", async () => { ran = true; });
    expect(ran).toBe(true);
  });

  it("dispose resolves queued work without running it", async () => {
    const s = new GitScheduler({ maxRefreshes: 1 });
    const gate = deferred();
    const running = s.refresh("a", "poll", async () => { await gate.promise; });
    let ran = false;
    const queued = s.refresh("b", "poll", async () => { ran = true; });
    s.dispose();
    await queued;
    gate.resolve();
    await running;
    expect(ran).toBe(false);
  });
});

describe("fetch scheduling", () => {
  it("merges same-tick requests for one repo and remote into one command", async () => {
    const f = fakeFetch();
    const s = new GitScheduler({ runFetch: f.fn });
    const [a, b, c] = await Promise.all([
      s.requestFetch(req("r", "main")),
      s.requestFetch(req("r", "feat")),
      s.requestFetch(req("r", "main")),
    ]);
    expect(f.calls).toHaveLength(1);
    expect(f.calls[0].branches.sort()).toEqual(["feat", "main"]);
    expect([a, b, c]).toEqual([{ ran: true, ok: true }, { ran: true, ok: true }, { ran: true, ok: true }]);
  });

  it("serializes a repo but runs different repos in parallel", async () => {
    const gates = [deferred<FetchRunResult>(), deferred<FetchRunResult>(), deferred<FetchRunResult>()];
    const f = fakeFetch((n) => gates[n - 1].promise);
    const s = new GitScheduler({ runFetch: f.fn });
    const p1 = s.requestFetch(req("r1", "main"));
    const p2 = s.requestFetch(req("r2", "main"));
    await tick();
    const p3 = s.requestFetch(req("r1", "other"));
    await tick();
    expect(f.calls.map((c) => c.cwd).sort()).toEqual(["/tmp/r1", "/tmp/r2"]);
    gates[0].resolve(OK);
    await p1;
    await tick();
    expect(f.calls).toHaveLength(3);
    expect(f.calls[2].branches).toEqual(["other"]);
    gates[1].resolve(OK);
    gates[2].resolve(OK);
    await Promise.all([p2, p3]);
  });

  it("caps concurrent fetches machine-wide", async () => {
    const gates = [deferred<FetchRunResult>(), deferred<FetchRunResult>(), deferred<FetchRunResult>()];
    const f = fakeFetch((n) => gates[n - 1].promise);
    const s = new GitScheduler({ runFetch: f.fn, maxFetches: 2 });
    const ps = ["a", "b", "c"].map((r) => s.requestFetch(req(r, "main")));
    await tick();
    expect(f.calls).toHaveLength(2);
    gates[0].resolve(OK);
    await tick();
    expect(f.calls).toHaveLength(3);
    gates[1].resolve(OK);
    gates[2].resolve(OK);
    await Promise.all(ps);
  });

  it("a branch fetched by the running batch is not fetched again", async () => {
    const gate = deferred<FetchRunResult>();
    const f = fakeFetch(() => gate.promise);
    const s = new GitScheduler({ runFetch: f.fn });
    const a = s.requestFetch(req("r", "main"));
    await tick();
    const b = s.requestFetch(req("r", "main"));
    gate.resolve(OK);
    expect(await a).toEqual({ ran: true, ok: true });
    expect(await b).toEqual({ ran: false, ok: true });
    expect(f.calls).toHaveLength(1);
  });

  it("honours the interval, and force bypasses it", async () => {
    let t = 1_000_000;
    const f = fakeFetch();
    const s = new GitScheduler({ runFetch: f.fn, now: () => t, fetchIntervalMs: 180_000 });
    expect((await s.requestFetch(req("r", "main"))).ran).toBe(true);
    expect(s.lastFetchedAt(req("r", "main").repoKey, "origin", "main")).toBe(t);
    t += 174_000;
    expect((await s.requestFetch(req("r", "main"))).ran).toBe(false);
    expect((await s.requestFetch(req("r", "main"), { force: true })).ran).toBe(true);
    t += 180_001;
    expect((await s.requestFetch(req("r", "main"))).ran).toBe(true);
    expect(f.calls).toHaveLength(3);
  });

  it("measures the interval from fetch start, with proportional tolerance", async () => {
    let t = 10_000;
    const f = fakeFetch(async () => { t += 400; return OK; });
    const s = new GitScheduler({ runFetch: f.fn, now: () => t, fetchIntervalMs: 1000 });
    const r = req("r", "main");
    await s.requestFetch(r);
    expect(s.lastFetchedAt(r.repoKey, "origin", "main")).toBe(10_000);
    // 400 ms fetch ended at 10_400; a tick 1000 ms after the START is due.
    t = 10_000 + 1000;
    expect((await s.requestFetch(r)).ran).toBe(true);
    t = 11_000 + 899;
    expect((await s.requestFetch(r)).ran).toBe(false);
    t = 11_000 + 900;
    expect((await s.requestFetch(r)).ran).toBe(true);
  });

  it("backs off 3, 6, 12 ... minutes up to the cap, and success resets", async () => {
    let t = 0;
    let failing = true;
    const f = fakeFetch(() => (failing ? fail() : OK));
    const s = new GitScheduler({ runFetch: f.fn, now: () => t });
    const r = req("r", "main");
    const MIN = 60_000;
    const waits = [3, 6, 12, 24, 48, 60, 60];
    for (const w of waits) {
      expect((await s.requestFetch(r)).ran).toBe(true);
      t += w * MIN - 1;
      expect((await s.requestFetch(r)).ran).toBe(false);
      t += 1;
    }
    failing = false;
    expect(await s.requestFetch(r)).toEqual({ ran: true, ok: true });
    t += 180_000;
    failing = true;
    await s.requestFetch(r);
    t += 3 * MIN - 1;
    expect((await s.requestFetch(r)).ran).toBe(false);
    t += 1;
    expect((await s.requestFetch(r)).ran).toBe(true);
  });

  it("jumps straight to the cap on auth failure", async () => {
    let t = 0;
    const f = fakeFetch(() => fail("auth"));
    const s = new GitScheduler({ runFetch: f.fn, now: () => t });
    await s.requestFetch(req("r", "main"));
    t += 3_599_000;
    expect((await s.requestFetch(req("r", "main"))).ran).toBe(false);
    t += 1_000;
    expect((await s.requestFetch(req("r", "main"))).ran).toBe(true);
  });

  it("treats a branch missing on the remote as permanent", async () => {
    let t = 0;
    const f = fakeFetch(() => fail("unknown", "fatal: couldn't find remote ref gone"));
    const s = new GitScheduler({ runFetch: f.fn, now: () => t });
    await s.requestFetch(req("r", "gone"));
    t += 3_000_000;
    expect((await s.requestFetch(req("r", "gone"))).ran).toBe(false);
  });

  it("a missing branch in a batch backs off alone and the rest are refetched", async () => {
    let t = 0;
    // Real git aborts the whole multi-branch fetch on the first missing ref.
    const f = fakeFetch((call) =>
      call === 1 ? fail("unknown", "fatal: couldn't find remote ref gone\n") : OK);
    const s = new GitScheduler({ runFetch: f.fn, now: () => t });
    const [main, gone, feat] = await Promise.all([
      s.requestFetch(req("r", "main")),
      s.requestFetch(req("r", "gone")),
      s.requestFetch(req("r", "feat")),
    ]);
    expect(f.calls).toHaveLength(2);
    expect(f.calls[0].branches.sort()).toEqual(["feat", "gone", "main"]);
    expect(f.calls[1].branches.sort()).toEqual(["feat", "main"]);
    expect(gone).toEqual({ ran: true, ok: false });
    expect([main, feat]).toEqual([{ ran: true, ok: true }, { ran: true, ok: true }]);
    t += 180_000;
    expect((await s.requestFetch(req("r", "main"))).ran).toBe(true);
    expect((await s.requestFetch(req("r", "gone"))).ran).toBe(false);
  });

  it("a missing-ref batch that ends after dispose still resolves the rest", async () => {
    const gate = deferred<FetchRunResult>();
    const f = fakeFetch(() => gate.promise);
    const s = new GitScheduler({ runFetch: f.fn, now: () => 0 });
    const all = Promise.all([
      s.requestFetch(req("r", "gone")),
      s.requestFetch(req("r", "main")),
    ]);
    while (f.calls.length === 0) await tick();
    s.dispose();
    gate.resolve(fail("unknown", "fatal: couldn't find remote ref gone"));
    expect(await all).toEqual([{ ran: true, ok: false }, { ran: false, ok: false }]);
    expect(f.calls).toHaveLength(1);
   }, 2_000);

  it("matches a missing ref git names by its full refname", async () => {
    const f = fakeFetch((call) =>
      call === 1 ? fail("unknown", "fatal: couldn't find remote ref refs/heads/gone") : OK);
    const s = new GitScheduler({ runFetch: f.fn, now: () => 0 });
    const [, main] = await Promise.all([
      s.requestFetch(req("r", "gone")),
      s.requestFetch(req("r", "main")),
    ]);
    expect(main).toEqual({ ran: true, ok: true });
  });

  it("force bypasses backoff", async () => {
    const f = fakeFetch(() => fail());
    const s = new GitScheduler({ runFetch: f.fn, now: () => 0 });
    await s.requestFetch(req("r", "main"));
    expect((await s.requestFetch(req("r", "main"), { force: true })).ran).toBe(true);
  });

  it("onFetched fires on success only and can be unsubscribed", async () => {
    let ok = false;
    const f = fakeFetch(() => (ok ? OK : fail()));
    const s = new GitScheduler({ runFetch: f.fn, now: () => 0 });
    let fired = 0;
    const off = s.onFetched(req("r", "main").repoKey, () => { fired++; });
    await s.requestFetch(req("r", "main"));
    expect(fired).toBe(0);
    ok = true;
    await s.requestFetch(req("r", "main"), { force: true });
    expect(fired).toBe(1);
    off();
    await s.requestFetch(req("r", "main"), { force: true });
    expect(fired).toBe(1);
  });

  it("a thrown runFetch counts as a failure and does not reject", async () => {
    const s = new GitScheduler({
      runFetch: (async () => { throw new Error("spawn failed"); }) as never,
      now: () => 0,
    });
    expect(await s.requestFetch(req("r", "main"))).toEqual({ ran: true, ok: false });
  });

  it("dispose resolves waiting fetches as not run", async () => {
    const gate = deferred<FetchRunResult>();
    const f = fakeFetch(() => gate.promise);
    const s = new GitScheduler({ runFetch: f.fn });
    const a = s.requestFetch(req("r", "main"));
    await tick();
    const b = s.requestFetch(req("r", "other"));
    s.dispose();
    expect(await b).toEqual({ ran: false, ok: false });
    gate.resolve(OK);
    await a;
  });
});
