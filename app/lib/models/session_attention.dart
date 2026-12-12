/// What a session in attention or error is waiting on, as the bridge's
/// `sessionAttention` advert field reports it.
///
/// [message] is the latest notification, question or error text and is absent
/// when the bridge has none; [since] is the epoch-millisecond instant the
/// session entered its current attention or error state.
class SessionAttention {
  final String? message;
  final int since;

  const SessionAttention({this.message, required this.since});

  /// Null for anything that is not an object with a numeric `since`: a newer or
  /// older bridge must cost one session its detail, never the whole advert.
  static SessionAttention? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final since = raw['since'];
    if (since is! num) return null;
    final message = raw['message'];
    return SessionAttention(
      message: message is String ? message : null,
      since: since.toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SessionAttention &&
      other.message == message &&
      other.since == since;

  @override
  int get hashCode => Object.hash(message, since);

  @override
  String toString() => 'SessionAttention($message, since: $since)';
}

/// Decode a wire `sessionAttention` object (`{sessionId: {message?, since}}`)
/// shared by the peer advert and the loopback `project:list`. Null in, null out:
/// absence means an older bridge, which callers must tell apart from `{}`.
/// Malformed entries are dropped individually.
Map<String, SessionAttention>? parseSessionAttention(Object? raw) {
  if (raw is! Map) return null;
  final out = <String, SessionAttention>{};
  for (final e in raw.entries) {
    final id = e.key;
    if (id is! String) continue;
    final parsed = SessionAttention.fromJson(e.value);
    if (parsed != null) out[id] = parsed;
  }
  return out;
}
