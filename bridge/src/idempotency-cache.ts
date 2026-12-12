// Remembers the reply to a keyed, non-repeatable action so a retry whose
// first attempt's answer was lost gets that answer instead of running the
// action twice.

export const IDEMPOTENCY_CACHE_MAX_ENTRIES = 256;
export const IDEMPOTENCY_CACHE_TTL_MS = 600_000;

export type IdempotencyClaim<R> =
  /** The caller leads: run the action, then `settle` with the reply BEFORE
   *  sending it (so a retry racing the send hits `done`), or `release` to
   *  cache nothing. Only the first of the two calls has any effect. */
  | { readonly state: "new"; settle(reply: R): void; release(): void }
  /** `undefined` means the leader released without a reply: run fresh. */
  | { readonly state: "inflight"; readonly reply: Promise<R | undefined> }
  | { readonly state: "done"; readonly reply: R };

type Entry<R> =
  | { state: "inflight"; reply: Promise<R | undefined> }
  | { state: "done"; reply: R; expiresAt: number };

export class IdempotencyCache<R> {
  private readonly maxEntries: number;
  private readonly ttlMs: number;
  private readonly now: () => number;
  // Map iteration order is insertion order; a done entry is re-inserted on
  // every hit, so the first done entry met in iteration is the least recently
  // used one.
  private readonly entries = new Map<string, Entry<R>>();

  constructor(opts: { maxEntries?: number; ttlMs?: number; now?: () => number } = {}) {
    this.maxEntries = opts.maxEntries ?? IDEMPOTENCY_CACHE_MAX_ENTRIES;
    this.ttlMs = opts.ttlMs ?? IDEMPOTENCY_CACHE_TTL_MS;
    this.now = opts.now ?? Date.now;
  }

  get size(): number {
    this.dropExpired();
    return this.entries.size;
  }

  claim(key: string): IdempotencyClaim<R> {
    this.dropExpired();
    const existing = this.entries.get(key);
    if (existing?.state === "done") {
      this.entries.delete(key);
      this.entries.set(key, existing);
      return { state: "done", reply: existing.reply };
    }
    if (existing?.state === "inflight") {
      return { state: "inflight", reply: existing.reply };
    }

    let resolve!: (reply: R | undefined) => void;
    const entry: Entry<R> = {
      state: "inflight",
      reply: new Promise<R | undefined>((r) => {
        resolve = r;
      }),
    };
    this.entries.set(key, entry);
    let finished = false;
    return {
      state: "new",
      settle: (reply: R) => {
        if (finished) return;
        finished = true;
        // Re-inserted so a just-settled reply is the most recently used.
        this.entries.delete(key);
        this.entries.set(key, { state: "done", reply, expiresAt: this.now() + this.ttlMs });
        resolve(reply);
        this.evictOverCap();
      },
      release: () => {
        if (finished) return;
        finished = true;
        this.entries.delete(key);
        resolve(undefined);
      },
    };
  }

  private dropExpired(): void {
    const now = this.now();
    for (const [key, entry] of this.entries) {
      if (entry.state === "done" && now >= entry.expiresAt) this.entries.delete(key);
    }
  }

  // An in-flight entry is never evicted: dropping it would let a retry run
  // the action a second time while the first is still going. The cap counts
  // done entries only, so in-flight pressure can never evict the reply that
  // was just settled and is about to be sent.
  private evictOverCap(): void {
    let done = 0;
    for (const entry of this.entries.values()) if (entry.state === "done") done++;
    for (const [key, entry] of this.entries) {
      if (done <= this.maxEntries) return;
      if (entry.state !== "done") continue;
      this.entries.delete(key);
      done--;
    }
  }
}
