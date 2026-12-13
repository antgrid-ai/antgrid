/// Where a view-state fetch stands, for surfaces that must tell "asking" from
/// "not asked yet because the machine is still connecting".
enum FetchStatus {
  idle,
  fetching,

  /// The fetch could not be sent because the connection is not up. It re-runs
  /// on the next establishment, so no error or Retry is shown meanwhile.
  waitingForConnection,
}
