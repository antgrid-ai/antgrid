import { existsSync, readFileSync, statSync, watch, type FSWatcher } from "node:fs";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { logger } from "../../host";
import {
  antigravityCliHome,
  parseAntigravityRenameEvents,
  readAntigravitySummaries,
  type AntigravitySummary,
} from "./title";

export function observeAntigravityTitles(onTitle: (nativeId: string, title: string, kind: "manual") => void): { stop(): void } {
  const watcher = new AntigravityTitleWatcher(antigravityCliHome(), (id, title) => onTitle(id, title, "manual"));
  watcher.start();
  return watcher;
}

const SUMMARIES_FILES = [
  "conversation_summaries.db",
  "conversation_summaries.db-wal",
  "conversation_summaries.db-journal",
] as const;

/** True for an agy file a user-chosen conversation name can change in: the
 *  command log, where `/rename` is recorded, and the summaries DB, whose `title`
 *  a `/resume` picker (F2) rename rewrites. The DB's -shm is excluded: our own
 *  read touches it, and watching it would re-trigger every scan. Everything
 *  else in the home dir — especially the churning `cli.log` — is ignored. */
function isTitleSource(filename: string): boolean {
  return filename === "history.jsonl" || (SUMMARIES_FILES as readonly string[]).includes(filename);
}

/** Size and mtime of the DB and its -wal. A WAL commit changes the -wal's mtime
 *  even when it overwrites frames in place at the same size. */
function summariesFingerprint(home: string): string {
  return SUMMARIES_FILES.slice(0, 2).map((f) => {
    try {
      const s = statSync(join(home, f));
      return `${s.size}:${s.mtimeMs}`;
    } catch {
      return "-";
    }
  }).join("|");
}

/**
 * Watches agy's two rename stores and reports each conversation's user-chosen
 * name as it happens, so the app follows a rename instantly — agy fires no hook
 * on one, so without this it would not surface until the next turn.
 *
 *   - `/rename <name>` appends to history.jsonl; every new one is reported.
 *   - An F2 rename from the `/resume` picker rewrites only the summaries DB's
 *     `title`, where agy also writes its OWN generated name. A DB title is
 *     reported only when an already-named conversation's title CHANGES to one
 *     that is not agy's `preview`: agy's first naming starts from an empty
 *     title, and current builds write their generated name to `title` and
 *     `preview` together. An F2 rename of a conversation agy never named is
 *     therefore missed — reporting it would mean also reporting agy's own name
 *     on builds that leave the raw prompt in `preview` (see ResolvedTitle).
 *
 * The DB is also polled by fingerprint (see summariesFingerprint), because the
 * directory watch alone misses its commits: measured on Windows, a write
 * through agy's open WAL connection raised an event on the -shm only, which
 * cannot be watched (see isTitleSource).
 *
 * Renames ONLY. The first-user-message fallback is not here — that one is
 * instant and already supplied by the hook -> resolver path.
 *
 * Reports only CHANGED titles (deduped per conversation across both stores, so
 * a rename agy records in both is reported once), and only ones produced after
 * `start()` — the current state is seeded silently so a resume doesn't
 * re-announce an existing name. Self-disables when the agy home is absent (agy
 * not installed). Fail-open throughout.
 */
export class AntigravityTitleWatcher {
  private watcher: FSWatcher | null = null;
  private debounce: ReturnType<typeof setTimeout> | null = null;
  private poll: ReturnType<typeof setInterval> | null = null;
  private fingerprint = "";
  /** Per conversation, the latest `/rename` and how many there have been. */
  private readonly historySeen = new Map<string, { title: string; seq: number }>();
  /** Per conversation, the DB title as of the last successful read. */
  private readonly dbSeen = new Map<string, string>();
  private readonly lastEmitted = new Map<string, string>();

  constructor(
    private readonly home: string,
    private readonly onTitle: (conversationId: string, title: string) => void,
    private readonly debounceMs = 150,
    private readonly pollMs = 2000,
  ) {}

  start(): void {
    if (this.watcher || !existsSync(this.home)) return;
    // Seed the dedupe maps from the current state without emitting. Synchronous
    // so a title written immediately after start() is genuinely "new" and not
    // swallowed by a seed still in flight.
    this.seed();
    try {
      // Watch the DIRECTORY, not the file: agy rewrites history.jsonl via atomic
      // replace, which drops a file-level watch on Windows, and the DB may not
      // exist yet.
      this.watcher = watch(this.home, (_event, filename) => {
        // A null filename (some platforms/events omit it) is unclassifiable, so
        // scan rather than risk dropping a real title change; a named event is
        // filtered to the title sources to skip the churning cli.log.
        if (!filename || isTitleSource(filename.toString())) this.schedule();
      });
      // An FSWatcher emits "error" asynchronously (e.g. the agy home is deleted
      // mid-session); with no listener that throws and takes down the bridge,
      // breaking this module's fail-open contract. Log and let the watcher lapse.
      this.watcher.on("error", (err) => {
        logger.warn("antigravity title watcher error: %s", err);
      });
    } catch (err) {
      logger.warn("antigravity title watch failed to start: %s", err);
      return;
    }
    // DB only: history.jsonl is unbounded, and agy rewrites the DB on every step
    // of a running conversation, so a full scan here would re-read the log
    // every poll for as long as agy works.
    this.poll = setInterval(() => {
      if (summariesFingerprint(this.home) !== this.fingerprint) {
        this.applySummaries(this.readSummaries(), false);
      }
    }, this.pollMs);
  }

  stop(): void {
    if (this.debounce) { clearTimeout(this.debounce); this.debounce = null; }
    if (this.poll) { clearInterval(this.poll); this.poll = null; }
    this.watcher?.close();
    this.watcher = null;
    this.historySeen.clear();
    this.dbSeen.clear();
    this.lastEmitted.clear();
  }

  /** Coalesce the burst of fs events one write raises into a single scan. */
  private schedule(): void {
    if (this.debounce) return;
    this.debounce = setTimeout(() => {
      this.debounce = null;
      void this.scan();
    }, this.debounceMs);
  }

  /** Live scan on the debounced timer. history.jsonl is append-only and grows
   *  unbounded over a machine's lifetime, so it's read ASYNC here — a sync read
   *  on every directory change would stall the bridge's event loop (and its WS
   *  sockets) once the log reaches multi-MB. The seed at start() reads it sync
   *  instead (see seed()); that one must be synchronous to stay race-free. The
   *  DB read is synchronous either way (bun:sqlite) but is one small table. */
  private async scan(): Promise<void> {
    const history = parseAntigravityRenameEvents(await this.readHistory());
    // Bail if stop() ran while we were awaiting the read — don't emit into a
    // torn-down watcher.
    if (!this.watcher) return;
    this.applyHistory(history, false);
    this.applySummaries(this.readSummaries(), false);
  }

  /** Seed the dedupe maps from current state without emitting. Synchronous by
   *  design (see start()): an async read could race a title written right after
   *  start() and swallow it as already-seen. */
  private seed(): void {
    let raw = "";
    try {
      raw = readFileSync(join(this.home, "history.jsonl"), "utf8");
    } catch {
      // missing/unreadable — no renames to seed
    }
    this.applyHistory(parseAntigravityRenameEvents(raw), true);
    this.applySummaries(this.readSummaries(), true);
  }

  private applyHistory(renames: Map<string, { title: string; seq: number }>, seedOnly: boolean): void {
    for (const [cid, rename] of renames) {
      const prev = this.historySeen.get(cid);
      if (prev && prev.seq === rename.seq && prev.title === rename.title) continue;
      this.historySeen.set(cid, rename);
      this.report(cid, rename.title, seedOnly);
    }
  }

  /** A null read (DB absent, locked or mid-replace) keeps the last snapshot:
   *  treating it as "every title is now empty" would make the next good read
   *  look like agy's first naming and swallow a rename made meanwhile. */
  private applySummaries(rows: Map<string, AntigravitySummary> | null, seedOnly: boolean): void {
    if (!rows) return;
    for (const [cid, { title, preview }] of rows) {
      const prev = this.dbSeen.get(cid);
      this.dbSeen.set(cid, title);
      if (!title || !prev || prev === title || title === preview) continue;
      this.report(cid, title, seedOnly);
    }
  }

  private report(cid: string, title: string, seedOnly: boolean): void {
    if (!title || this.lastEmitted.get(cid) === title) return;
    this.lastEmitted.set(cid, title);
    if (!seedOnly) this.onTitle(cid, title);
  }

  /** The fingerprint is taken BEFORE the read, so a commit landing during it
   *  leaves the two different and the next poll reads again. A failed read of
   *  a DB that exists (agy holding a lock) clears it for the same reason. */
  private readSummaries(): Map<string, AntigravitySummary> | null {
    this.fingerprint = summariesFingerprint(this.home);
    const rows = readAntigravitySummaries(this.home);
    if (!rows && existsSync(join(this.home, SUMMARIES_FILES[0]))) this.fingerprint = "";
    return rows;
  }

  private async readHistory(): Promise<string> {
    try {
      return await readFile(join(this.home, "history.jsonl"), "utf8");
    } catch {
      return ""; // missing/unreadable — parses to no renames
    }
  }
}
