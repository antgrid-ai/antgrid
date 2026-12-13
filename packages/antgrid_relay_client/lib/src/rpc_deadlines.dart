/// How long a caller waits for an answer, by the kind of work being asked for.
///
/// Counted from the moment the send is accepted, never from the call: time
/// spent waiting for a connection is not time the bridge had to answer. A verb
/// whose own bridge-side budget is larger keeps its own duration.
abstract final class RpcDeadline {
  /// Cheap reads and small writes. The default for `AgentTransport.request`.
  static const Duration fast = Duration(seconds: 10);

  /// Reads that walk a lot of state, e.g. a transcript hydrate or a page of
  /// earlier turns.
  static const Duration heavy = Duration(seconds: 60);

  /// Work that talks to a remote, e.g. a git sync or commit.
  static const Duration long = Duration(seconds: 150);

  /// A `stream.ping` that decides whether a silent stream is dead.
  static const Duration probe = Duration(seconds: 5);
}
