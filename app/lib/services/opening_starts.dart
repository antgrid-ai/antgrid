import 'package:clock/clock.dart';

import '../models/session_entry.dart';

/// Kept under the bridge's `IDEMPOTENCY_CACHE_TTL_MS` (10 minutes,
/// `bridge/src/idempotency-cache.ts`) so a resend of an opening start that did
/// land is always replayed, never run again.
const kOpeningStartReplayWindow = Duration(minutes: 9);

/// A `session:start` that carried the user's opening prompt.
///
/// The bridge takes the prompt as one-shot launch argv and the New Session
/// draft is cleared once the start is sent, so while the start goes unanswered
/// this is the only copy of what the user asked the agent to do. A bare start
/// of the session from anywhere else (its Start button, a row tap, the
/// project-open auto-start) would launch the agent without it.
///
/// Resent under the SAME [requestId], so the bridge replays its answer if the
/// first attempt did land instead of starting the session twice. A start made
/// while one is in flight joins [inflight]: two pending replies under one id
/// would overwrite each other and leave the first caller to time out.
class OpeningStart {
  OpeningStart(this.requestId, this.prompt) : firstSentAt = clock.now();

  final String requestId;
  final String prompt;

  /// Counted from the first send because the bridge's memory of the id starts
  /// when that send is handled and is not extended by a replay.
  final DateTime firstSentAt;
  Future<SessionEntry?>? inflight;

  /// Past this a start that DID land would run a second time on a resend.
  bool get outlivedReplay =>
      clock.now().difference(firstSentAt) >= kOpeningStartReplayWindow;
}

/// Opening starts the bridge has not answered, by project and session.
///
/// App-wide rather than held by one `SessionsService`: a redial rebuilds the
/// project session and every service on it (`agentTransportForProvider`
/// invalidates itself on `sessionReplacements`), and a dropped link is exactly
/// when a start goes unanswered. Never persisted: a prompt resent after an app
/// restart could relaunch work the user has since redirected.
class OpeningStarts {
  final Map<(String, String), OpeningStart> _byKey = {};

  OpeningStart? owed(String projectId, String sessionId) {
    final key = (projectId, sessionId);
    final start = _byKey[key];
    if (start == null || start.inflight != null || !start.outlivedReplay) {
      return start;
    }
    _byKey.remove(key);
    return null;
  }

  void remember(String projectId, String sessionId, OpeningStart start) {
    // Pruned here so starts no one ever retries cannot accumulate.
    _byKey.removeWhere((_, s) => s.inflight == null && s.outlivedReplay);
    _byKey[(projectId, sessionId)] = start;
  }

  /// Drops [start] unless a newer prompt has replaced it.
  void settle(String projectId, String sessionId, OpeningStart start) {
    final key = (projectId, sessionId);
    if (identical(_byKey[key], start)) _byKey.remove(key);
  }

  /// A session that is running, or whose agent has reported its conversation,
  /// has had its opening start land, whichever reply was lost. Resending the
  /// prompt then would at best replay a stale answer and at worst, once the
  /// bridge has forgotten the id, hand a resumed agent its first task again.
  void settleLaunched(String projectId, List<SessionEntry> sessions) {
    if (_byKey.isEmpty) return;
    for (final s in sessions) {
      if (s.running || s.agentSessionId != null) {
        _byKey.remove((projectId, s.id));
      }
    }
  }
}
