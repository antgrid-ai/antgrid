// app/lib/launcher/host_controller.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';

import '../config/build_info.dart';
import '../providers/seeded_stream.dart';
import 'discovery.dart' show isPidAlive, terminatePid, terminateTree;
import 'host_control_client.dart';
import 'host_discovery.dart';
import 'local_agent_launcher.dart' show BootstrapPayload, AgentEvent;
import 'windows_job_object.dart' show encloseInAppLifetimeJob;
import '../util/ab_log.dart';
import '../util/log_rotation.dart';

void _log(String msg) => AbLog.info('HostController', msg);

/// Thrown by [HostController.ensureHost] while spawning is sealed for an
/// in-flight update. Distinct from a spawn FAILURE: nothing is wrong with the
/// machine and retrying later succeeds.
class HostSpawnSealed implements Exception {
  const HostSpawnSealed();

  @override
  String toString() =>
      'HostSpawnSealed: an update is installing; the bridge stays down until '
      'it finishes';
}

/// Lifecycle of the machine's bridge host as the app understands it.
enum HostPhase {
  /// Nothing has needed the host yet this launch.
  idle,

  /// A spawn is in flight (first one this launch).
  starting,

  /// A host is live and answering the control plane.
  up,

  /// The supervised host exited on its own and a respawn is scheduled or in
  /// flight.
  restarting,

  /// The host exited because WE asked it to (app teardown, forced respawn).
  stopped,

  /// Spawning is given up on: too many unexpected exits inside the crash-loop
  /// window, or a spawn that never produced a live control plane. Only a
  /// [HostController.retryNow] (or an explicit `ensureHost`) leaves this.
  failed,
}

/// Supervision state of the host process, surfaced to the UI so a dead bridge
/// isn't silent until the next thing that happens to need it.
@immutable
class HostStatus {
  const HostStatus(
    this.phase, {
    this.detail,
    this.attempt = 0,
    this.generation = 0,
  });

  final HostPhase phase;

  /// Human-readable cause, set for [HostPhase.restarting]/[HostPhase.failed].
  final String? detail;

  /// 1-based restart attempt inside the current crash-loop window; 0 outside a
  /// supervised restart.
  final int attempt;

  /// Spawn counter of the process behind an [HostPhase.up] status (0 for a
  /// host we merely attached to). A consumer that sees `up` with a DIFFERENT
  /// generation than the last `up` knows the process underneath it was
  /// replaced — regardless of which intermediate phases it happened to
  /// observe — so anything bound to the old process's sockets is dead.
  final int generation;

  @override
  bool operator ==(Object other) =>
      other is HostStatus &&
      other.phase == phase &&
      other.detail == detail &&
      other.attempt == attempt &&
      other.generation == generation;

  @override
  int get hashCode => Object.hash(phase, detail, attempt, generation);

  @override
  String toString() =>
      'HostStatus($phase, attempt=$attempt, gen=$generation, detail=$detail)';
}

/// Owns the singleton host process for this machine: discovery, liveness
/// verification, and single-flighted respawn. One per app process.
///
/// Seams are function-typed so the decision logic is unit-testable without a
/// real `bun`. The default constructor wires the real implementations.
class HostController {
  HostController({
    Future<HostFile?> Function()? readHost,
    Future<bool> Function(int pid)? pidAlive,
    Future<bool> Function(HostFile host)? ping,
    Future<void> Function(HostFile host)? notifyPeerResume,
    Future<HostFile> Function()? spawnHost,
    Future<void> Function(int pid)? terminate,
    Future<void> Function(int pid)? terminateTree,
    DateTime Function()? now,
    bool Function()? devMode,
    bool Function(String startedAtIso)? bridgeStale,
    Future<void> Function(Duration d)? delay,
    bool awaitBootstrap = false,
    Duration bootstrapWait = const Duration(seconds: 30),
  }) : _readHost = readHost ?? _defaultReadHost,
       _pidAlive = pidAlive ?? isPidAlive,
       _ping = ping ?? _defaultPing,
       _notifyPeerResume = notifyPeerResume ?? _defaultNotifyPeerResume,
       _terminate = terminate ?? terminatePid,
       _terminateTree = terminateTree ?? _defaultTerminateTree,
       _now = now ?? DateTime.now,
       _devMode = devMode ?? _defaultDevMode,
       _bridgeStale = bridgeStale ?? _defaultBridgeStale,
       _delay = delay ?? Future<void>.delayed,
       _awaitBootstrap = spawnHost == null || awaitBootstrap,
       _bootstrapWait = bootstrapWait,
       _spawnHost = spawnHost {
    // _spawnHost defaults to the real spawn only when not injected. We can't
    // reference an instance method in an initializer, so bind it here.
    _spawnHostFn = _spawnHost ?? _realSpawnHost;
  }

  final Future<HostFile?> Function() _readHost;
  final Future<bool> Function(int pid) _pidAlive;
  final Future<bool> Function(HostFile host) _ping;
  final Future<void> Function(HostFile host) _notifyPeerResume;
  final Future<void> Function(int pid) _terminate;
  final Future<void> Function(int pid) _terminateTree;
  final DateTime Function() _now;
  final bool Function() _devMode;
  final bool Function(String startedAtIso) _bridgeStale;
  final Future<void> Function(Duration d) _delay;
  final Future<HostFile> Function()? _spawnHost;
  late final Future<HostFile> Function() _spawnHostFn;

  /// Whether a spawn must hold for [bootstrapBuilder]: always for the real
  /// spawn, which cannot start a host without one; opt-in for an injected one.
  final bool _awaitBootstrap;
  final Duration _bootstrapWait;

  // Dev mode = we're running an UNBUNDLED bridge whose code can be stale across
  // a hot-restart (bun has no hot-reload), so a healthy prior-run host should be
  // terminated and respawned for fresh code. True for any non-release build
  // (debug/profile — including the repo-bridge-via-bun fallback in
  // resolveHostCommand, which sets no ANTGRID_AGENT_PREARGS), and also when a
  // dev launcher explicitly set ANTGRID_AGENT_PREARGS in a release build.
  static bool _defaultDevMode() =>
      !kReleaseMode ||
      (Platform.environment['ANTGRID_AGENT_PREARGS']?.isNotEmpty ?? false);

  /// True when `<repo>/bridge/src` changed since the running host started, so a
  /// respawn is needed to pick up edits. Conservative: true on any uncertainty
  /// so we never silently run stale bridge code. Scope is bridge/src only —
  /// after editing a sibling TS workspace, restart the app manually.
  static bool _defaultBridgeStale(String startedAtIso) {
    try {
      final started = DateTime.tryParse(startedAtIso);
      if (started == null) return true;
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final entry = _findRepoBridgeEntry(exeDir); // <repo>/bridge/src/index.ts
      if (entry == null) {
        return true; // bundled/installed build — shouldn't reach here
      }
      final srcDir = File(entry).parent; // <repo>/bridge/src
      for (final f in srcDir.listSync(recursive: true, followLinks: false)) {
        if (f is! File) continue;
        if (f.statSync().modified.isAfter(started)) return true;
      }
      return false;
    } catch (_) {
      return true; // any FS/parse error → respawn rather than risk stale code
    }
  }

  /// Cache of the last host verified live + when it was verified. Lets rapid
  /// project switches skip the disk-read + PID probe + control ping when the
  /// host was just confirmed (the PID probe shells out to `tasklist` on Windows,
  /// ~100-200ms). Bounded by [_verifyTtl]; dropped by [invalidate] on any
  /// control failure against the cached host.
  HostFile? _verified;
  DateTime? _verifiedAt;
  static const _verifyTtl = Duration(seconds: 3);

  /// How many CONSECUTIVE failed liveness pings condemn a host whose process is
  /// still alive, and how long to wait between them. One failed ping does not
  /// mean wedged: the bridge is a single-threaded bun process, so any burst of
  /// synchronous work on its event loop (a project open walks the file tree of
  /// the repo AND every managed worktree) stops it accept()ing on the loopback
  /// control plane for as long as the burst runs. Reaping on the first miss
  /// killed a HEALTHY host mid-open, and the respawn tore down the very session
  /// the user was starting — it failed with "SessionsService disposed" via
  /// hostRestartRebindProvider. Cheap to be patient: this only runs once the
  /// PID is known alive, and every attempt is bounded by projectList's own 2s
  /// timeout, so a genuinely wedged host still dies inside the grace window.
  static const _wedgeConfirmations = 3;
  static const _wedgeRetryDelay = Duration(milliseconds: 500);

  // --- Supervision -------------------------------------------------------
  // A host we spawned can die on its own (bridge crash, OOM, user kills it in
  // Task Manager). Without supervision that is silent to the desktop user until
  // the next thing that happens to call ensureHost. We watch the owned
  // process's exitCode and respawn with equal backoff, bounded by a crash-loop
  // guard so a bridge that dies on boot doesn't spin forever.
  //
  // Scope: only a host THIS app spawned (we hold its Process). A host we merely
  // ATTACHED to (prior app run) has no exit handle here — its death is still
  // caught lazily by ensureHost's stale-pid path.
  static const _restartWindow = Duration(seconds: 60);
  static const _maxRestartsPerWindow = 3;
  static const _restartBaseDelay = Duration(seconds: 1);
  static const _restartMaxDelay = Duration(seconds: 8);

  /// Bumped per spawn so a late `exitCode` from a superseded process can't
  /// drive supervision for the host that replaced it.
  int _spawnGeneration = 0;

  @visibleForTesting
  int get spawnGeneration => _spawnGeneration;

  /// Generation whose exit WE caused (teardown, forced respawn, reaping a
  /// wedged host, spawn-timeout kill) — consumed once, never restarted.
  int? _expectedExitGeneration;

  /// Bumped to abandon a restart that is sleeping out its backoff.
  int _restartEpoch = 0;
  bool _restartPending = false;
  int _restartsInWindow = 0;
  DateTime? _restartWindowStart;
  bool _disposed = false;

  /// True only while `_restartAfter` is driving a spawn — the reliable "is
  /// this spawn a supervised restart?" signal. (`_restartsInWindow > 0` is
  /// NOT that signal: the budget is deliberately not repaid on success, so a
  /// later ordinary spawn inside the 60s window would be mislabelled.)
  bool _supervisedSpawn = false;

  /// While true, nothing may bring a host up — see [sealSpawns].
  bool _spawnSealed = false;

  HostStatus _status = const HostStatus(HostPhase.idle);
  final _statusCtl = StreamController<HostStatus>.broadcast();

  /// Current supervision state (synchronous read for non-stream callers).
  HostStatus get status => _status;

  /// Supervision state, seeded with [status] then live. Each read returns a
  /// FRESH single-subscription stream (the seed is delivered per listen), so
  /// call the getter once per consumer — do not share one returned stream
  /// between listeners.
  Stream<HostStatus> get statusStream =>
      seededStream(() => _status, _statusCtl.stream);

  void _setStatus(HostStatus s) {
    if (s == _status) return;
    _status = s;
    if (!_statusCtl.isClosed) _statusCtl.add(s);
  }

  /// Builds the stdin bootstrap for a fresh host spawn. The launcher assigns it
  /// (it knows the first project + optional device record) before the first
  /// spawn — `openProject` with `??=` (first project to open wins), `warmHost`
  /// with `=` (a device-bearing warm-up overwrites a machine-less one). Mutable
  /// (not final / not a ctor param) so the launcher can assign it after
  /// constructing the shared host. Required for real spawns, and a spawn asked
  /// for before any builder exists WAITS for one (see [_waitForBootstrap])
  /// rather than failing.
  BootstrapPayload Function()? get bootstrapBuilder => _bootstrapBuilder;
  set bootstrapBuilder(BootstrapPayload Function()? builder) {
    _bootstrapBuilder = builder;
    if (builder != null && !_bootstrapReady.isCompleted) {
      _bootstrapReady.complete();
    }
  }

  BootstrapPayload Function()? _bootstrapBuilder;
  final _bootstrapReady = Completer<void>();

  /// PID of a host THIS app spawned (for owned-teardown on quit). Null when we
  /// attached to a host left running by a prior app run.
  int? ownedHostPid;

  /// Whether the build-stamp reap in [_ensureHostInner] has already fired. See
  /// the comment there — it is one-shot to keep two installs from reaping each
  /// other's replacement in turn.
  bool _reapedForeignHost = false;

  /// Broadcast of structured events parsed from the host's stderr JSON lines
  /// (e.g. `auth_revoked`). Empty stream until/unless this app spawns a host.
  Stream<AgentEvent> get hostEvents => _events.stream;
  final _events = StreamController<AgentEvent>.broadcast();

  Future<HostFile>? _inFlight;
  Process? _proc;

  static Future<HostFile?> _defaultReadHost() => readHostFile(hostFilePath());

  // Static so the top-level `terminateTree` is reachable: inside the ctor's
  // initializer list the same name is the (shadowing) parameter.
  static Future<void> _defaultTerminateTree(int pid) => terminateTree(pid);

  static Future<bool> _defaultPing(HostFile host) async {
    final client = HostControlClient(port: host.controlPort, token: host.token);
    try {
      await client.projectList();
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  static Future<void> _defaultNotifyPeerResume(HostFile host) async {
    final client = HostControlClient(port: host.controlPort, token: host.token);
    try {
      await client.peerResume();
    } finally {
      client.close();
    }
  }

  /// Discovery never starts or replaces a host during a resume notification.
  Future<void> notifyPeerResume() async {
    final host = await _readHost();
    if (host != null) await _notifyPeerResume(host);
  }

  /// Refuse to bring a host up until [unsealSpawns].
  ///
  /// A Windows Store install drains the host and then leaves the app fully
  /// interactive for the Store's whole window — two consent dialogs, the
  /// download, the deploy. Any [ensureHost] in that window spawns a fresh
  /// bridge and PTY tree that the update then force-kills, undoing the drain
  /// it was just given. Sealing is what makes the drain hold.
  ///
  /// The job object still sweeps such a tree ([encloseInAppLifetimeJob]), so
  /// this buys a graceful shutdown rather than package integrity — do not
  /// treat it as the backstop.
  void sealSpawns() => _spawnSealed = true;

  /// Lifts [sealSpawns]. Owed on every path where the install did NOT take the
  /// process with it, or the app is left unable to start an agent at all.
  void unsealSpawns() => _spawnSealed = false;

  @visibleForTesting
  bool get spawnSealed => _spawnSealed;

  /// Resolve a live host, respawning if stale. Single-flighted: concurrent
  /// cold-start callers share one spawn.
  ///
  /// Throws [HostSpawnSealed] while [sealSpawns] holds. Every caller already
  /// handles a throwing spawn (there is no host to fall back to), so the seal
  /// needs no per-caller degradation of its own.
  Future<HostFile> ensureHost() {
    if (_spawnSealed) return Future.error(const HostSpawnSealed());
    final existing = _inFlight;
    if (existing != null) return existing;
    final fut = _ensureHostInner();
    _inFlight = fut;
    return fut.whenComplete(() => _inFlight = null);
  }

  /// Resolve the live host ONLY if one is already running — NEVER spawns. Returns
  /// null when there's no host.json or the discovered host doesn't answer the
  /// liveness ping. For best-effort fire-and-forget verbs (e.g. project:forget on
  /// delete) that must not pay a cold host spawn just to reach the bridge.
  Future<HostFile?> peekHost() async {
    final disc = await _readHost();
    if (disc == null) return null;
    if (!await _ping(disc)) return null;
    return disc;
  }

  /// [_ping] with the [_wedgeConfirmations] grace window: true as soon as any
  /// attempt answers. Only [_ensureHostInner] uses it — the verdict there is
  /// "kill this process tree", so it has to be sure. [peekHost] stays a single
  /// ping (best-effort, nothing dies on a false) and so does the spawn
  /// readiness poll (already its own loop under a deadline).
  Future<bool> _pingWithGrace(HostFile host) async {
    for (var attempt = 1; ; attempt++) {
      if (await _ping(host)) return true;
      if (attempt >= _wedgeConfirmations) return false;
      // A dead process will never answer, so spending the window on it would
      // only delay the respawn that IS the recovery.
      if (!await _pidAlive(host.pid)) return false;
      await _delay(_wedgeRetryDelay);
    }
  }

  /// Drop the verified-host cache so the next [ensureHost] re-probes (and
  /// respawns if needed). Call after a control/transport failure against the
  /// host this controller last handed out.
  void invalidate() {
    _verified = null;
    _verifiedAt = null;
  }

  /// Called when a host process we spawned exits. Public for tests — production
  /// wiring is the `proc.exitCode` listener in [_realSpawnHost].
  ///
  /// [generation] identifies the spawn: a stale generation means this exit
  /// belongs to a host we already replaced, so it must not drive supervision.
  @visibleForTesting
  void handleHostExit({
    required int generation,
    required int pid,
    int? exitCode,
  }) {
    if (generation != _spawnGeneration) return;
    if (ownedHostPid == pid) ownedHostPid = null;
    // Whatever we last handed out pointed at this process.
    invalidate();

    if (_expectedExitGeneration == generation) {
      _expectedExitGeneration = null;
      // A verdict already on the board outranks the bare fact the process
      // died: a spawn-timeout kill publishes `failed` (and a queued restart
      // `restarting`) BEFORE this late exitCode callback lands — clobbering
      // either with `stopped` would hide the banner and its retry affordance.
      if (_status.phase != HostPhase.failed &&
          _status.phase != HostPhase.restarting) {
        _setStatus(const HostStatus(HostPhase.stopped));
      }
      return;
    }
    _log('host pid=$pid exited unexpectedly (code=$exitCode) — supervising');
    _scheduleRestart(exitCode);
  }

  /// Clear the crash-loop budget and try again now. Backs the UI's retry
  /// affordance on [HostPhase.failed]; rethrows so the caller can show the
  /// spawn error.
  ///
  /// Refused BEFORE the budget is touched while [sealSpawns] holds: the reset
  /// below abandons any restart still sleeping out its backoff, and the seal
  /// stops [_scheduleRestart] queueing another — so retrying into a seal would
  /// trade a refusal the caller can show for a supervision chain nothing
  /// re-arms.
  Future<void> retryNow() async {
    if (_spawnSealed) throw const HostSpawnSealed();
    _restartsInWindow = 0;
    _restartWindowStart = null;
    _restartEpoch++;
    _restartPending = false;
    invalidate();
    await ensureHost();
  }

  /// Mark the current spawn's exit as ours, so [handleHostExit] reports
  /// [HostPhase.stopped] instead of respawning.
  void _expectExit() {
    _expectedExitGeneration = _spawnGeneration;
    // A teardown also cancels any restart still sleeping out its backoff —
    // otherwise "quit the app" would race a respawn back to life.
    _restartEpoch++;
    _restartPending = false;
  }

  /// Like [_expectExit] but WITHOUT cancelling a pending supervised restart —
  /// for kills that are themselves part of a recovery (the spawn-timeout
  /// reap, the wedged-host reap), where the restart chain that triggered the
  /// spawn still owns what happens next. Using [_expectExit] here would bump
  /// `_restartEpoch` and make `_restartAfter`'s guard abandon its own chain
  /// after a single failed attempt.
  void _expectExitKeepRestart() {
    _expectedExitGeneration = _spawnGeneration;
  }

  void _scheduleRestart(int? exitCode) {
    // Belt and braces beside `_expectExit`: that only covers the generation we
    // drained, while the seal also covers a host someone raced up and lost
    // before the update landed.
    if (_disposed || _restartPending || _spawnSealed) return;

    final now = _now();
    final windowStart = _restartWindowStart;
    if (windowStart == null || now.difference(windowStart) > _restartWindow) {
      _restartWindowStart = now;
      _restartsInWindow = 0;
    }
    if (_restartsInWindow >= _maxRestartsPerWindow) {
      _setStatus(
        HostStatus(
          HostPhase.failed,
          detail:
              'The local bridge exited $_maxRestartsPerWindow times in a '
              'row (last exit code $exitCode). Automatic restart is paused.',
        ),
      );
      return;
    }

    final attempt = _restartsInWindow++;
    // Equal-jitter-free exponential backoff, capped: the host is local, so the
    // thing we're pacing is a crash loop, not a congested peer.
    final wait = Duration(
      milliseconds: min(
        _restartBaseDelay.inMilliseconds << attempt,
        _restartMaxDelay.inMilliseconds,
      ),
    );
    _restartPending = true;
    _setStatus(
      HostStatus(
        HostPhase.restarting,
        attempt: attempt + 1,
        detail: 'The local bridge stopped (exit code $exitCode). Restarting…',
      ),
    );
    unawaited(_restartAfter(wait, exitCode, _restartEpoch));
  }

  Future<void> _restartAfter(Duration wait, int? exitCode, int epoch) async {
    await _delay(wait);
    // Superseded by a teardown / manual retry / newer restart while we slept
    // (the canceller also cleared `_restartPending`).
    if (_disposed || epoch != _restartEpoch) return;
    // `_restartPending` stays true THROUGH the spawn attempt: it is what tells
    // `_spawn`'s catch that this failure already has an owner (us), so it must
    // not publish a transient `failed` between two `restarting` states.
    _supervisedSpawn = true;
    try {
      await ensureHost();
      _restartPending = false;
      _log('supervised respawn succeeded');
    } catch (e) {
      _restartPending = false;
      if (_disposed || epoch != _restartEpoch) return;
      _log('supervised respawn failed: $e');
      // Count the failed spawn against the same crash-loop budget so a bridge
      // that can't even start still converges on HostPhase.failed.
      _scheduleRestart(exitCode);
    } finally {
      _supervisedSpawn = false;
    }
  }

  /// Await any spawn already in flight (swallowing its outcome) so a caller that
  /// must spawn FRESH — `warmHost(forceRespawn: true)` — doesn't get joined to it
  /// by [ensureHost]'s single-flight and silently inherit its bootstrap. After
  /// this returns, `_inFlight` is null, so the next [ensureHost] starts anew.
  Future<void> drainInFlight() async {
    final pending = _inFlight;
    if (pending == null) return;
    try {
      await pending;
    } catch (_) {
      // A failed in-flight spawn is the forced-respawn caller's cue to retry,
      // not an error to propagate.
    }
  }

  /// Tear down the host THIS app spawned, on app close, so the machine-level
  /// daemon doesn't outlive the app. No-op when we merely attached to a host a
  /// prior run left running (`ownedHostPid == null`) — per the owned-only
  /// teardown policy — or when the live host is no longer the one we own.
  ///
  /// Sends a graceful `host:shutdown` (the host flushes state + kills its PTYs
  /// via the same path as SIGTERM), waits briefly for the process to exit, then
  /// force-kills the whole tree as a backstop if it overstays. Best-effort: a
  /// failure here must never block app exit.
  Future<void> shutdownOwnedHost() async {
    // We are the reason for whatever dies from here on — no supervised
    // respawn. Runs BEFORE the owned-pid check on purpose: a crash that
    // already cleared `ownedHostPid` may have a restart sleeping out its
    // backoff, and a teardown must cancel that too.
    _expectExit();
    final owned = ownedHostPid;
    if (owned == null) return;

    HostFile? disc;
    try {
      disc = await _readHost();
    } catch (_) {
      disc = null;
    }
    // Only act if the running host IS the one we own (pid match) — never kill a
    // host another run spawned, even if discovery now points at it.
    if (disc != null && disc.pid == owned) {
      final client = HostControlClient(
        port: disc.controlPort,
        token: disc.token,
      );
      try {
        await client.hostShutdown().timeout(const Duration(seconds: 2));
      } catch (_) {
        // Wedged or already gone — fall through to the force backstop.
      } finally {
        client.close();
      }
    }

    // Wait up to ~3s for graceful exit; force-kill the tree if it overstays
    // (a /T kill reaps the host's PTY grandchildren too).
    final deadline = _now().add(const Duration(seconds: 3));
    while (_now().isBefore(deadline)) {
      if (!await _pidAlive(owned)) {
        ownedHostPid = null;
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    await _terminateTree(owned);
    ownedHostPid = null;
  }

  HostFile _markVerified(HostFile h) {
    _verified = h;
    _verifiedAt = _now();
    return h;
  }

  Future<HostFile> _ensureHostInner() async {
    // Trust a host verified within the TTL without re-probing disk/PID/port.
    final cached = _verified;
    final at = _verifiedAt;
    if (cached != null && at != null && _now().difference(at) < _verifyTtl) {
      return cached;
    }

    final disc = await _readHost();
    if (disc != null) {
      // Ping first: a token-authenticated answer proves the host is alive AND
      // ours (the token gates `/control`), so we attach without the ~50-200ms
      // Windows `tasklist` probe — which now runs only on the ping-fail path.
      // A healthy host answers on the first attempt, so the grace window costs
      // this path nothing.
      if (await _pingWithGrace(disc)) {
        // A host stamped with a different build than ours belongs to another
        // install of the app — on Windows, the overwhelmingly common way to get
        // one is a Store update that replaced the app while its host survived
        // (the update force-kills the app, so no teardown runs, and the
        // owner-watchdog's ping still answers for seconds afterwards). Attaching
        // would silently drive the OLD bridge from the new app for the rest of
        // the session. A null stamp is a host from before this field existed,
        // which is the same verdict.
        //
        // Never a host WE spawned (`ownedHostPid`), whatever it stamped: our
        // own spawn always carries our build, so a mismatch there can only mean
        // the bridge binary is too old to echo the field — and reaping it would
        // kill and respawn our own host every `_verifyTtl` (3s), forever.
        //
        // The reap takes the whole TREE: the host being replaced is by
        // definition one nothing else will clean up (its app is gone, so its
        // job object — if it even had one — has already closed), and a bare
        // `taskkill /F` on the host alone orphans its PTY grandchildren, which
        // are exactly the survivors that keep a destaged MSIX package's silo
        // populated.
        //
        // At most ONCE per app run. Every release build resolves the same
        // `~/.antgrid` (hostDir() has no install scope in release), so a Store
        // install and a sideloaded one read each other's stamp as foreign
        // forever: each reap makes the other's supervisor respawn, which the
        // first then reaps in turn, until both exhaust `_maxRestartsPerWindow`
        // and land in HostPhase.failed with no bridge at all — every agent PTY
        // killed on each pass. Replacing a previous install's host is a
        // startup-time event, so one reap is all the intent needs; after that
        // we attach to whatever is there.
        if (!_reapedForeignHost &&
            disc.pid != ownedHostPid &&
            disc.ownerBuild != BuildInfo.summary) {
          _reapedForeignHost = true;
          _log(
            'host pid=${disc.pid} was spawned by a different build '
            '(${disc.ownerBuild ?? 'unstamped'} != ${BuildInfo.summary}); '
            'terminating before respawn',
          );
          await _terminateTree(disc.pid);
          return _markVerified(await _spawn());
        }
        // Dev mode respawns a prior-run host to pick up bridge edits (bun has no
        // hot-reload), but only when bridge/src actually changed — an
        // unconditional respawn cost ~1s bun boot + a starved readiness poll on
        // every launch. `ownedHostPid == null` avoids churning a host we just
        // spawned during in-session project switches.
        if (_devMode() &&
            ownedHostPid == null &&
            _bridgeStale(disc.startedAt)) {
          _log(
            'dev mode: bridge changed since host start — '
            'terminating pid=${disc.pid} for fresh code',
          );
          await _terminate(disc.pid);
          return _markVerified(await _spawn());
        }
        _log(
          'attached to running host pid=${disc.pid} port=${disc.controlPort}',
        );
        _setStatus(HostStatus(HostPhase.up, generation: _spawnGeneration));
        return _markVerified(disc);
      }
      // Every ping in the grace window failed: probe the PID to tell a wedged
      // host (alive → reap before respawn) from a stale dead one.
      if (await _pidAlive(disc.pid)) {
        _log(
          'unhealthy host pid=${disc.pid} '
          '($_wedgeConfirmations consecutive failed pings); '
          'terminating before respawn',
        );
        // Reaping our own wedged host is a deliberate exit — the respawn below
        // IS the recovery, so supervision must not schedule a second one. Keep
        // any pending restart alive: this ensureHost may BE that restart.
        if (disc.pid == ownedHostPid) _expectExitKeepRestart();
        // Tree, for the same reason the build-stamp reap above takes the tree:
        // a host that stopped answering its control plane can no longer be
        // asked to stop anything, so a bare `/F` leaves its PTY grandchildren
        // running, unreachable, and — under MSIX — still inside the silo.
        await _terminateTree(disc.pid);
      } else {
        _log('stale host (dead pid=${disc.pid}); respawning');
      }
    } else {
      _log('no host.json; spawning host');
    }
    return _markVerified(await _spawn());
  }

  static const _noBootstrap =
      'HostController: bootstrapBuilder is required to spawn';

  /// Hold a spawn until the launcher supplies its bootstrap.
  ///
  /// The warm-up only assigns one after resolving the device record — on a
  /// first signed-in launch that includes minting an endpoint key into secure
  /// storage — while anything that reads the host (the remote-access panel,
  /// the New Session agent list) can ask sooner. Failing that early ask
  /// published a `failed` phase for a host that was about to come up, and
  /// left the asker's own cached failure behind; waiting makes it join the
  /// warm-up's spawn instead. It holds before the generation bump and status
  /// change, so the wait itself is invisible.
  Future<void> _waitForBootstrap() async {
    _log('no bootstrap yet; holding the spawn for the warm-up');
    try {
      await _bootstrapReady.future.timeout(_bootstrapWait);
    } on TimeoutException {
      // Nothing ever supplied one: a wiring fault, not a slow launch.
      AbLog.warn('HostController', _noBootstrap);
      _setStatus(const HostStatus(HostPhase.failed, detail: _noBootstrap));
      throw StateError(_noBootstrap);
    }
    // The wait can span an update's drain, which must still hold.
    if (_spawnSealed) throw const HostSpawnSealed();
  }

  /// [_spawnHostFn] wrapped in status reporting, so every spawn — cold, dev
  /// refresh, or supervised restart — moves the UI-visible phase.
  Future<HostFile> _spawn() async {
    if (_awaitBootstrap && _bootstrapBuilder == null) {
      await _waitForBootstrap();
    }
    // Generation is bumped HERE, not in _realSpawnHost, so it advances for
    // injected spawns too — supervision's stale-exit guard is the same code in
    // tests as in production.
    _spawnGeneration++;
    final restarting = _supervisedSpawn;
    _setStatus(
      HostStatus(
        restarting ? HostPhase.restarting : HostPhase.starting,
        attempt: restarting ? _restartsInWindow : 0,
        detail: restarting ? _status.detail : null,
      ),
    );
    try {
      final h = await _spawnHostFn();
      _setStatus(HostStatus(HostPhase.up, generation: _spawnGeneration));
      return h;
    } catch (e) {
      AbLog.warn('HostController', 'spawn failed', fields: {'error': '$e'});
      // A restart already queued (the host died mid-boot) owns the phase —
      // reporting `failed` here would flap the banner between the two.
      if (!_restartPending) {
        _setStatus(HostStatus(HostPhase.failed, detail: '$e'));
      }
      rethrow;
    }
  }

  /// Real spawn: start the bridge binary, write the bootstrap to stdin, then
  /// wait for host.json to appear AND the control listener to answer.
  Future<HostFile> _realSpawnHost() async {
    final builder = bootstrapBuilder;
    if (builder == null) {
      throw StateError(_noBootstrap);
    }
    final payload = builder();
    // Read before the first await: _spawn() bumped it for exactly this spawn.
    final generation = _spawnGeneration;
    final proc = await spawnHostProcess(payload);
    _proc = proc;
    ownedHostPid = proc.pid;

    // Event-driven readiness: the host logs "host.json written" on stdout the
    // instant its control plane binds. Waking the poll below on that line skips
    // a delay tick — which matters during cold-start, when main-isolate
    // saturation can balloon a nominal 100ms `Future.delayed` to ~2s.
    final hostAnnouncedReady = Completer<void>();
    void signalReady() {
      if (!hostAnnouncedReady.isCompleted) hostAnnouncedReady.complete();
    }

    // Surfaces stderr structured events (auth_revoked) and the stdout ready marker.
    _tailHostStderr(proc, onHostReady: signalReady);

    // Local flag scoped to THIS spawn so a prior exit never poisons a retry.
    var exited = false;
    unawaited(
      proc.exitCode.then((code) {
        exited = true;
        handleHostExit(generation: generation, pid: proc.pid, exitCode: code);
      }),
    );

    const intervalMs = 100;
    final spawnedAt = _now();
    // Wall-clock ceiling, not an iteration count — each poll awaits a ping
    // bounded at ≤2s, so counting iterations could overshoot. 30s leaves
    // headroom for a cold bun (8-12s on Windows).
    final deadline = spawnedAt.add(const Duration(seconds: 30));
    while (_now().isBefore(deadline)) {
      if (exited) break;
      final h = await readHostFile(hostFilePath());
      if (h != null && await _ping(h)) {
        _log(
          'host ready after '
          '${_now().difference(spawnedAt).inMilliseconds}ms (port ${h.controlPort})',
        );
        return h;
      }
      // Wake on the ready announcement or the interval, whichever is first. Once
      // announced the completer stays resolved, so racing it would busy-spin —
      // fall back to a plain throttled tick.
      if (hostAnnouncedReady.isCompleted) {
        await Future<void>.delayed(const Duration(milliseconds: intervalMs));
      } else {
        await Future.any([
          hostAnnouncedReady.future,
          Future<void>.delayed(const Duration(milliseconds: intervalMs)),
        ]);
      }
    }
    // Killing a host that never came up is our own doing — let ensureHost's
    // caller (or the supervised restart loop) decide what happens next. The
    // keep-restart variant is load-bearing: this spawn may have been driven by
    // `_restartAfter`, whose chain a `_restartEpoch` bump would abandon.
    if (!exited && generation == _spawnGeneration) _expectExitKeepRestart();
    try {
      proc.kill();
    } catch (_) {}
    throw StateError(
      'host failed to start (no live control plane after 30s). '
      'See host.log in ${hostDir()} for details.',
    );
  }

  void _tailHostStderr(Process proc, {void Function()? onHostReady}) {
    // Open the host log file for tee-ing both stdout and stderr.
    final dir = Directory(hostDir());
    dir.createSync(recursive: true);
    final logPath = '${hostDir()}/host.log';
    // Cap host.log at spawn time (single .old generation). Checked on open —
    // simplest bound now that the log writes in every build mode.
    rotateLogIfNeeded(logPath);
    final logSink = File(logPath).openWrite(mode: FileMode.append);
    // An IOSink reports a failed open or write only through `done`, and
    // nothing else here awaits it; unhandled, a full disk or a locked log
    // would crash the app on every host spawn. The tee is best-effort.
    unawaited(
      logSink.done.catchError((Object error) {
        AbLog.warn(
          'HostController',
          'host.log write failed',
          fields: {'error': '$error'},
        );
      }),
    );
    logSink.writeln(
      '--- ${DateTime.now().toIso8601String()} host spawned pid=${proc.pid} ---',
    );

    // Per-stream UTF-8 decoders. Host log strings may contain em-dashes / arrows
    // / box-drawing chars; `allowMalformed: true` tolerates multi-byte chars
    // split across chunk boundaries.
    final stdoutDecoder = const Utf8Decoder(allowMalformed: true);
    final stderrDecoder = const Utf8Decoder(allowMalformed: true);

    var pendingDrains = 2;
    void onStreamDone() {
      if (--pendingDrains == 0) logSink.close();
    }

    void tee(String tag, List<int> chunk, Utf8Decoder decoder) {
      logSink.add(chunk);
      if (kDebugMode) {
        try {
          debugPrint('[host $tag] ${decoder.convert(chunk).trimRight()}');
        } catch (_) {}
      }
    }

    // Partial line buffer for stderr — chunks may not align to newlines.
    final stderrLineBuf = StringBuffer();

    // Partial line buffer for stdout — scanned for the ready marker. Fires
    // onHostReady at most once; the spawn poll re-verifies anyway.
    final stdoutLineBuf = StringBuffer();
    var firedReady = false;
    void scanStdoutForReady(List<int> chunk) {
      if (firedReady || onHostReady == null) return;
      stdoutLineBuf.write(stdoutDecoder.convert(chunk));
      final full = stdoutLineBuf.toString();
      // Key on "host.json written" (not "control plane ready", logged on the
      // same line) so the file is guaranteed on disk when we react.
      if (full.contains('host.json written')) {
        firedReady = true;
        stdoutLineBuf.clear();
        onHostReady();
        return;
      }
      final nl = full.lastIndexOf('\n');
      if (nl >= 0) {
        final tail = full.substring(nl + 1);
        stdoutLineBuf
          ..clear()
          ..write(tail);
      }
    }

    void parseStderrChunk(List<int> chunk) {
      final text = stderrDecoder.convert(chunk);
      stderrLineBuf.write(text);
      final full = stderrLineBuf.toString();
      final lines = full.split('\n');
      // Last element may be incomplete; keep it in the buffer.
      stderrLineBuf
        ..clear()
        ..write(lines.last);
      for (var i = 0; i < lines.length - 1; i++) {
        final line = lines[i].trim();
        if (line.isEmpty) continue;
        // Attempt JSON parse; silently ignore non-JSON lines.
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map<String, dynamic>) {
            final event = decoded['event'];
            if (event is String) {
              _events.add(AgentEvent(event, decoded));
            }
          }
        } catch (_) {
          // Not JSON — normal log line, already tee'd above.
        }
      }
    }

    proc.stdout.listen(
      (chunk) {
        tee('stdout', chunk, stdoutDecoder);
        scanStdoutForReady(chunk);
      },
      onDone: onStreamDone,
      onError: (e) => _log('stdout error: $e'),
    );
    proc.stderr.listen(
      (chunk) {
        tee('stderr', chunk, stderrDecoder);
        parseStderrChunk(chunk);
      },
      onDone: () {
        // Flush any remaining partial line before closing the controller.
        final remaining = stderrLineBuf.toString().trim();
        if (remaining.isNotEmpty) {
          try {
            final decoded = jsonDecode(remaining);
            if (decoded is Map<String, dynamic>) {
              final event = decoded['event'];
              if (event is String) {
                _events.add(AgentEvent(event, decoded));
              }
            }
          } catch (_) {}
        }
        // Do NOT close _events here. This controller (and its stream) outlives
        // any single host process — a respawn re-tails into the SAME stream.
        // Closing on first host exit would make a later spawn's _events.add
        // throw and permanently kill auth_revoked delivery. Closed only in
        // shutdown().
        onStreamDone();
      },
      onError: (e) => _log('stderr error: $e'),
    );
    _log('host log: $logPath');
  }

  Future<void> shutdown() async {
    _disposed = true;
    _expectExit();
    _setStatus(const HostStatus(HostPhase.stopped));
    try {
      _proc?.kill();
    } catch (_) {}
    await _events.close();
    await _statusCtl.close();
  }
}

/// A resolved host launch command: the executable plus any leading args (e.g.
/// the bridge entry script when we invoke `bun` directly in a dev build).
/// [sameBuild] says the bridge was built from the same source as this app, so
/// it can be relied on to speak this app's bootstrap contract.
typedef HostCommand = ({String binary, List<String> preargs, bool sameBuild});

/// Pure resolution of the host launch command, factored out of [Platform] so it
/// is unit-testable. Priority:
///   1. `ANTGRID_AGENT_BIN` env var (dev launchers — paired with the
///      `ANTGRID_AGENT_PREARGS` script; see scripts/dev.ts / aspire).
///   2. Bundled `antgrid-bridge[.exe]` next to the app (release builds).
///   3. Debug/profile only: the repo's `bridge/src/index.ts` run via `bun`
///      (lets a bare `flutter run` / IDE launch work with no env setup).
///   4. `antgrid` on PATH (installed CLI).
///
/// Step 4 is REFUSED on Windows: the app executable is itself `antgrid.exe`,
/// and CreateProcess searches the calling process's own directory before PATH,
/// so a bare `antgrid` resolves back to the app — the launcher would spawn a
/// second copy of itself as the "host", which writes no host.json and the
/// caller times out after 30s. Fail loudly with guidance instead.
@visibleForTesting
HostCommand resolveHostCommand({
  required Map<String, String> env,
  required String exeDir,
  required bool Function(String path) exists,
  required String? Function() findBridgeEntry,
  required String Function() resolveBun,
  required bool isWindows,
  required bool isRelease,
}) {
  final binEnv = env['ANTGRID_AGENT_BIN'];
  if (binEnv != null && exists(binEnv)) {
    // Dev launchers point it at this checkout's own bridge.
    return (binary: binEnv, preargs: const <String>[], sameBuild: true);
  }

  final bundled = isWindows
      ? '$exeDir/antgrid-bridge.exe'
      : '$exeDir/antgrid-bridge';
  if (exists(bundled)) {
    return (binary: bundled, preargs: const <String>[], sameBuild: true);
  }

  if (!isRelease) {
    final script = findBridgeEntry();
    if (script != null) {
      return (binary: resolveBun(), preargs: <String>[script], sameBuild: true);
    }
  }

  if (isWindows) {
    throw StateError(
      'No host bridge binary found. Set ANTGRID_AGENT_BIN (dev launchers '
      '`npm run dev` / `npm run aspire` do this), or bundle antgrid-bridge.exe '
      'next to the app. Refusing the bare "antgrid" PATH fallback: it resolves '
      "to this app's own executable (antgrid.exe) and would spawn a second copy "
      'of the app as the host.',
    );
  }
  // Whatever `antgrid` is installed, at whatever version.
  return (binary: 'antgrid', preargs: const <String>[], sameBuild: false);
}

/// Real resolution: wires [resolveHostCommand] to [Platform].
HostCommand _resolveHostCommand() {
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final cmd = resolveHostCommand(
    env: Platform.environment,
    exeDir: exeDir,
    exists: (p) => File(p).existsSync(),
    findBridgeEntry: () => _findRepoBridgeEntry(exeDir),
    resolveBun: _resolveBun,
    isWindows: Platform.isWindows,
    isRelease: kReleaseMode,
  );
  AbLog.info(
    'HostController',
    'host command',
    fields: {'binary': cmd.binary, 'preargs': cmd.preargs.join(' ')},
  );
  return cmd;
}

/// Walk up from [startDir] (the build-output exe dir) to the repo root, looking
/// for `bridge/src/index.ts`. Bounded so an installed app (no repo above it)
/// fails fast. Returns the absolute script path, or null if not found.
String? _findRepoBridgeEntry(String startDir) {
  var dir = Directory(startDir);
  for (var i = 0; i < 10; i++) {
    final entry = '${dir.path}/bridge/src/index.ts';
    if (File(entry).existsSync()) return entry;
    final parent = dir.parent;
    if (parent.path == dir.path) break; // filesystem root
    dir = parent;
  }
  return null;
}

/// Resolve `bun`: prefer the default install (`~/.bun/bin`), else bare `bun` on
/// PATH. Safe to PATH-resolve — `bun` has no name collision with the app.
String _resolveBun() {
  final home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  if (home != null) {
    final p = Platform.isWindows
        ? '$home/.bun/bin/bun.exe'
        : '$home/.bun/bin/bun';
    if (File(p).existsSync()) return p;
  }
  return Platform.isWindows ? 'bun.exe' : 'bun';
}

/// Spawns the singleton host process: resolves the binary, starts the process
/// (with the SAME Windows .cmd/.bat runInShell branch and ANTGRID_AGENT_PREARGS
/// handling as the old _spawn()), writes the bootstrap JSON line to stdin, then
/// returns the [Process].
///
/// NOTE: No `workingDirectory` is set — the host is machine-level (not
/// per-project). stdout/stderr tee-ing and event parsing are handled by the
/// caller's `_tailHostStderr`.
Future<Process> spawnHostProcess(BootstrapPayload payload) async {
  final cmd = _resolveHostCommand();
  final binary = cmd.binary;

  // Pre-args (newline-separated) prefix the agent command line — used in dev to
  // invoke bun directly with the agent script, skipping the .cmd wrapper (and
  // its visible cmd.exe popup on Windows). Env PREARGS (set by dev launchers
  // alongside ANTGRID_AGENT_BIN) take precedence; otherwise use the resolved
  // command's own preargs (e.g. the bridge entry script when we fell back to
  // invoking `bun` directly in a debug build).
  final preargsEnv = Platform.environment['ANTGRID_AGENT_PREARGS'];
  final envPreargs = (preargsEnv == null || preargsEnv.isEmpty)
      ? const <String>[]
      : preargsEnv
            .split('\n')
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
  // No subcommand args — the host reads stdin to learn its mode.
  final args = <String>[...(envPreargs.isNotEmpty ? envPreargs : cmd.preargs)];

  // Pin the host to the SAME data dir the app resolved. The app is the
  // authority on ANTGRID_DIR because only it knows the build mode: a debug
  // build resolves `~/.antgrid-dev` so it never shares pairing/relay-epoch/
  // device state with an installed release app on `~/.antgrid`. The bridge's
  // resolveAbDir() has no build-mode notion, so we must hand it the value here
  // rather than letting the child fall back to its own default.
  final abDir = hostDir();

  // Only export in non-release: a release build's abDir already equals what
  // the host's own resolveAbDir() resolves unprompted, and the host's PTY
  // sessions spread their environment into every user shell — exporting it
  // unconditionally would let a dev stack later launched from an Antgrid
  // terminal inherit ~/.antgrid as an "explicit override" and silently
  // collide with the release install.
  final hostEnv = kReleaseMode
      ? const <String, String>{}
      : {'ANTGRID_DIR': abDir};

  AbLog.info(
    'HostController',
    'spawning host',
    fields: {'binary': binary, 'args': args, 'abDir': abDir},
  );

  // .cmd/.bat on Windows requires runInShell. Direct .exe invocation does
  // not — and avoiding the shell skips the visible cmd.exe popup window
  // that Windows would otherwise create for a GUI parent.
  final isWindowsScript =
      Platform.isWindows &&
      (binary.toLowerCase().endsWith('.cmd') ||
          binary.toLowerCase().endsWith('.bat'));

  late Process proc;
  try {
    proc = await Process.start(
      binary,
      args,
      // Merged onto the inherited env (includeParentEnvironment defaults true).
      environment: hostEnv,
      // `normal` mode lets us watch exitCode and stream stdio.
      mode: ProcessStartMode.normal,
      runInShell: isWindowsScript,
      // No workingDirectory — the host is machine-level, not per-project.
    );
  } catch (e, st) {
    AbLog.error(
      'HostController',
      'Process.start threw',
      fields: {'error': '$e', 'stack': '$st'},
    );
    rethrow;
  }
  AbLog.info('HostController', 'spawned host', fields: {'pid': proc.pid});

  // Enclose BEFORE the bootstrap line: the host blocks on that line as its
  // first act (`readBootstrapPayload()` in bridge/src/index.ts), so it cannot
  // have spawned anything yet and the job catches the whole tree. Windows-only;
  // see windows_job_object.dart for why this exists.
  //
  // A job only captures processes created AFTER the assignment, so that
  // reasoning holds exactly while `proc` IS the host. It is not when
  // `isWindowsScript` sent us through `cmd.exe /c` (a .cmd/.bat
  // ANTGRID_AGENT_BIN — dev only; release bundles antgrid-bridge.exe): there
  // the shell's first act is to spawn the real bridge, which can win the race
  // and land outside the job. Dev keeps the owner-watchdog as its backstop.
  encloseInAppLifetimeJob(proc.pid);

  // Write the bootstrap line, then hold the pipe open for the app's whole
  // life: the kernel closes it however the app dies, SIGKILL included, and the
  // host shuts down on that EOF (bridge/src/owner-watchdog.ts). Nothing more is
  // ever written. A host that dies first breaks the pipe, so `done` is
  // silenced, and the pipe is released on its exit so respawns leak no fds.
  //
  // Only for a bridge of our own build: an older one reads stdin to EOF, and
  // would sit out its whole bootstrap timeout waiting for a close that never
  // comes. That one keeps the pid watchdog alone.
  //
  // Not in debug either: a hot restart may drop the old isolate's handles and
  // close the pipe, killing a host meant to outlive it. The pid is unchanged
  // across a restart, so the pid watchdog is the right backstop there.
  final holdStdin = cmd.sameBuild && !kDebugMode;
  unawaited(proc.stdin.done.catchError((_) {}));
  unawaited(proc.exitCode.then((_) => proc.stdin.close()).catchError((_) {}));
  try {
    proc.stdin.write(payload.toJsonLine(ownerHoldsStdin: holdStdin));
    await proc.stdin.flush();
    if (!holdStdin) await proc.stdin.close();
  } catch (e) {
    AbLog.error(
      'HostController',
      'stdin write failed',
      fields: {'error': '$e'},
    );
    proc.kill();
    rethrow;
  }

  return proc;
}
