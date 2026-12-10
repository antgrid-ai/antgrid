// bridge/src/git-scheduler.ts
// One per host process, shared by every project core, so N warm projects (and
// N checkouts of one repo) share two concurrency caps, one fetch per repo at a
// time, and a due-ness ledger keyed by (repo, remote, branch) rather than by
// checkout.

import { normalizeRepoPath, runFetch as defaultRunFetch, sweepStaleTmpPacksOnce } from "./git-fetch";
import { logger } from "./logger";

const log = logger.child({ component: "git-scheduler" });

/** edge: a checkout just became visible. event: watcher/agent triggered. poll: backstop. */
export type GitJobPriority = "edge" | "event" | "poll";

const RANK: Record<GitJobPriority, number> = { edge: 0, event: 1, poll: 2 };

export interface GitSchedulerOptions {
  maxRefreshes?: number;
  maxFetches?: number;
  fetchIntervalMs?: number;
  backoffBaseMs?: number;
  backoffCapMs?: number;
  now?: () => number;
  runFetch?: typeof defaultRunFetch;
}

export interface FetchRequest {
  repoKey: string;
  commonDir: string;
  cwd: string;
  remote: string;
  branch: string;
}

interface RefreshEntry {
  key: string;
  priority: GitJobPriority;
  job: () => Promise<void>;
  seq: number;
  promise: Promise<void>;
  resolve: () => void;
}

interface PendingFetch {
  req: FetchRequest;
  repoKey: string;
  force: boolean;
  resolve: (r: { ran: boolean; ok: boolean }) => void;
}

interface BranchLedger {
  lastSuccessAt: number | null;
  failures: number;
  nextAllowedAt: number;
}

// Failures that will not heal by waiting: bad credentials, and a remote that
// is missing or misnamed. Retrying them every few minutes only repeats the
// same failure (and, for auth, can lock an account), so they skip the ramp.
const PERMANENT_KINDS = new Set(["auth", "no-remote", "ambiguous-remote"]);
// `fetch <remote> <branch>` for a branch the remote lacks classifies as
// "unknown", but it is just as permanent.
const MISSING_REF = /couldn't find remote ref/i;

export const normalizeRepoKey = normalizeRepoPath;

/** The branch a "couldn't find remote ref" failure names, as requested. */
function missingRefBranch(stderr: string, branches: string[]): string | null {
  const m = /couldn't find remote ref (\S+)/i.exec(stderr);
  if (!m) return null;
  const ref = m[1]!.replace(/^refs\/heads\//, "");
  return branches.find((b) => b === ref || b === m[1]) ?? null;
}

export class GitScheduler {
  readonly stats = { refreshesRun: 0, fetchesRun: 0 };

  private readonly maxRefreshes: number;
  private readonly maxFetches: number;
  private readonly fetchIntervalMs: number;
  private readonly backoffBaseMs: number;
  private readonly backoffCapMs: number;
  private readonly now: () => number;
  private readonly runFetch: typeof defaultRunFetch;

  private seq = 0;
  private disposed = false;
  private refreshesRunning = 0;
  private readonly queued = new Map<string, RefreshEntry>();
  private readonly runningKeys = new Set<string>();

  private fetchesRunning = 0;
  private readonly pendingFetches: PendingFetch[] = [];
  private readonly fetchingRepos = new Set<string>();
  private fetchPumpScheduled = false;
  private readonly ledger = new Map<string, BranchLedger>();
  private readonly fetchedListeners = new Map<string, Set<() => void>>();

  constructor(opts: GitSchedulerOptions = {}) {
    this.maxRefreshes = opts.maxRefreshes ?? 4;
    this.maxFetches = opts.maxFetches ?? 2;
    this.fetchIntervalMs = opts.fetchIntervalMs ?? 180_000;
    this.backoffBaseMs = opts.backoffBaseMs ?? 180_000;
    this.backoffCapMs = opts.backoffCapMs ?? 3_600_000;
    this.now = opts.now ?? Date.now;
    this.runFetch = opts.runFetch ?? defaultRunFetch;
  }

  refresh(key: string, priority: GitJobPriority, job: () => Promise<void>): Promise<void> {
    if (this.disposed) return Promise.resolve();
    const existing = this.queued.get(key);
    if (existing) {
      if (RANK[priority] < RANK[existing.priority]) existing.priority = priority;
      return existing.promise;
    }
    let resolveFn!: () => void;
    const promise = new Promise<void>((r) => { resolveFn = r; });
    this.queued.set(key, {
      key, priority, job, seq: this.seq++, promise, resolve: resolveFn,
    });
    this.pumpRefreshes();
    return promise;
  }

  private pumpRefreshes(): void {
    while (!this.disposed && this.refreshesRunning < this.maxRefreshes) {
      let best: RefreshEntry | null = null;
      for (const e of this.queued.values()) {
        if (this.runningKeys.has(e.key)) continue;
        if (
          !best
          || RANK[e.priority] < RANK[best.priority]
          || (e.priority === best.priority && e.seq < best.seq)
        ) {
          best = e;
        }
      }
      if (!best) return;
      this.queued.delete(best.key);
      this.startRefresh(best);
    }
  }

  private startRefresh(e: RefreshEntry): void {
    this.refreshesRunning++;
    this.runningKeys.add(e.key);
    this.stats.refreshesRun++;
    void (async () => {
      try {
        await e.job();
      } catch (err) {
        log.warn({ key: e.key, err: String(err) }, "refresh job failed");
      } finally {
        this.refreshesRunning--;
        this.runningKeys.delete(e.key);
        e.resolve();
        this.pumpRefreshes();
      }
    })();
  }

  requestFetch(
    req: FetchRequest,
    opts: { force?: boolean } = {},
  ): Promise<{ ran: boolean; ok: boolean }> {
    if (this.disposed) return Promise.resolve({ ran: false, ok: false });
    const repoKey = normalizeRepoKey(req.repoKey);
    return new Promise((resolveFn) => {
      this.pendingFetches.push({
        req, repoKey, force: opts.force === true, resolve: resolveFn,
      });
      this.scheduleFetchPump();
    });
  }

  // Deferred to a microtask so requests issued in one synchronous burst (a
  // refresh over several checkouts of a repo) are seen together and batch.
  private scheduleFetchPump(): void {
    if (this.fetchPumpScheduled) return;
    this.fetchPumpScheduled = true;
    queueMicrotask(() => {
      this.fetchPumpScheduled = false;
      this.pumpFetches();
    });
  }

  private ledgerKey(repoKey: string, remote: string, branch: string): string {
    return `${repoKey}\0${remote}\0${branch}`;
  }

  private isDue(p: PendingFetch): boolean {
    if (p.force) return true;
    const l = this.ledger.get(this.ledgerKey(p.repoKey, p.req.remote, p.req.branch));
    if (!l) return true;
    const t = this.now();
    if (t < l.nextAllowedAt) return false;
    // Measured from the START of the last success with a tolerance: a caller's
    // fixed-period timer fires one period after its previous tick, and without
    // slack every other tick would land just short and double the period.
    const tolerance = Math.min(5_000, this.fetchIntervalMs * 0.1);
    return l.lastSuccessAt === null || t - l.lastSuccessAt >= this.fetchIntervalMs - tolerance;
  }

  private pumpFetches(): void {
    if (this.disposed) return;
    const repos = new Set(this.pendingFetches.map((p) => p.repoKey));
    for (const repoKey of repos) {
      if (this.fetchingRepos.has(repoKey)) continue;
      const mine = this.pendingFetches.filter((p) => p.repoKey === repoKey);
      const due: PendingFetch[] = [];
      for (const p of mine) {
        if (this.isDue(p)) {
          due.push(p);
        } else {
          this.removePending(p);
          const l = this.ledger.get(this.ledgerKey(repoKey, p.req.remote, p.req.branch));
          p.resolve({ ran: false, ok: (l?.failures ?? 0) === 0 });
        }
      }
      if (due.length === 0) continue;
      if (this.fetchesRunning >= this.maxFetches) continue;
      const remote = due[0].req.remote;
      const batch = due.filter((p) => p.req.remote === remote);
      for (const p of batch) this.removePending(p);
      this.startFetch(repoKey, remote, batch);
    }
  }

  private removePending(p: PendingFetch): void {
    const i = this.pendingFetches.indexOf(p);
    if (i >= 0) this.pendingFetches.splice(i, 1);
  }

  private startFetch(repoKey: string, remote: string, batch: PendingFetch[]): void {
    this.fetchesRunning++;
    this.fetchingRepos.add(repoKey);
    const branches = [...new Set(batch.map((p) => p.req.branch))];
    const first = batch[0].req;
    void (async () => {
      let ok = false;
      let failureKind: string | null = null;
      let stderr = "";
      const startedAt = this.now();
      try {
        await sweepStaleTmpPacksOnce(first.commonDir);
        this.stats.fetchesRun++;
        const res = await this.runFetch({
          cwd: first.cwd, commonDir: first.commonDir, remote, branches,
        });
        ok = res.ok;
        failureKind = res.failureKind;
        stderr = res.stderr;
      } catch (err) {
        log.warn({ repoKey, err: String(err) }, "fetch threw");
      }
      this.fetchesRunning--;
      this.fetchingRepos.delete(repoKey);
      // One missing ref aborts the whole `git fetch` and updates nothing, so
      // a batch is only as good as its worst branch: a merged PR's deleted
      // upstream would otherwise hold every branch fetched beside it on the
      // permanent backoff. The named branch takes the failure alone and the
      // rest go straight back in the queue.
      const missing = !ok && branches.length > 1 ? missingRefBranch(stderr, branches) : null;
      if (missing !== null) {
        this.record(repoKey, remote, [missing], false, failureKind, stderr, startedAt);
        for (const p of batch) {
          if (p.req.branch === missing) p.resolve({ ran: true, ok: false });
          else if (this.disposed) p.resolve({ ran: false, ok: false });
          else this.pendingFetches.push(p);
        }
        this.pumpFetches();
        return;
      }
      this.record(repoKey, remote, branches, ok, failureKind, stderr, startedAt);
      for (const p of batch) p.resolve({ ran: true, ok });
      if (ok) this.notifyFetched(repoKey);
      this.pumpFetches();
    })();
  }

  private record(
    repoKey: string,
    remote: string,
    branches: string[],
    ok: boolean,
    failureKind: string | null,
    stderr: string,
    startedAt: number,
  ): void {
    const t = this.now();
    const permanent =
      !ok && ((failureKind !== null && PERMANENT_KINDS.has(failureKind)) || MISSING_REF.test(stderr));
    for (const branch of branches) {
      const k = this.ledgerKey(repoKey, remote, branch);
      const l = this.ledger.get(k) ?? { lastSuccessAt: null, failures: 0, nextAllowedAt: 0 };
      if (ok) {
        l.lastSuccessAt = startedAt;
        l.failures = 0;
        l.nextAllowedAt = 0;
      } else {
        l.failures++;
        const wait = permanent
          ? this.backoffCapMs
          : Math.min(this.backoffBaseMs * 2 ** (l.failures - 1), this.backoffCapMs);
        l.nextAllowedAt = t + wait;
      }
      this.ledger.set(k, l);
    }
  }

  onFetched(repoKey: string, cb: () => void): () => void {
    const key = normalizeRepoKey(repoKey);
    let set = this.fetchedListeners.get(key);
    if (!set) {
      set = new Set();
      this.fetchedListeners.set(key, set);
    }
    set.add(cb);
    return () => {
      set.delete(cb);
      if (set.size === 0 && this.fetchedListeners.get(key) === set) {
        this.fetchedListeners.delete(key);
      }
    };
  }

  private notifyFetched(repoKey: string): void {
    for (const cb of [...(this.fetchedListeners.get(repoKey) ?? [])]) {
      try {
        cb();
      } catch (err) {
        log.warn({ repoKey, err: String(err) }, "onFetched listener threw");
      }
    }
  }

  lastFetchedAt(repoKey: string, remote: string, branch: string): number | null {
    return this.ledger.get(this.ledgerKey(normalizeRepoKey(repoKey), remote, branch))
      ?.lastSuccessAt ?? null;
  }

  dispose(): void {
    this.disposed = true;
    for (const e of this.queued.values()) e.resolve();
    this.queued.clear();
    for (const p of this.pendingFetches.splice(0)) p.resolve({ ran: false, ok: false });
    this.fetchedListeners.clear();
  }
}
