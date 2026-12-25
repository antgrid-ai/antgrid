import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show SendOutcome;
import 'package:uuid/uuid.dart';

import '../analytics/events.dart';
import '../models/search_models.dart';
import '../models/ab_message.dart';
import '../project/inbound_frame.dart';
import '../project/project_session.dart';
import '../util/detached.dart';
import 'idle_action_guard.dart';

/// Per-project file search service.
///
/// Constructed at [ProjectSession] creation time. Subscribes to the session's
/// heavy stream in the constructor — `file:search-result` and
/// `file:search-done` arrive on the heavy tier. The service's lifetime is
/// bound to the session; calling [dispose] cancels the heavy subscription
/// and closes the state controller.
class SearchService {
  final ProjectSession session;
  final String checkoutId;

  StreamSubscription<InboundFrame>? _heavySub;
  StreamSubscription<bool>? _upSub;
  bool _disposed = false;

  /// A query cut off by the machine going away, before or after its send. Its
  /// notice promises it runs on reconnect, so the next up edge runs it, unless
  /// the user has searched or cleared since.
  String? _queryAwaitingUp;

  static const _awaitingUpCopy =
      'Not connected — search will run when the machine reconnects.';

  /// Idle-timeout for the in-flight search. A search that neither yields a
  /// result nor a `file:search-done` within this window has stranded (dropped
  /// send / session down): the reply that clears [SearchState.isSearching] is
  /// never coming. Not a wall-clock cap — a large repo search resets it on
  /// every result frame.
  final Duration searchIdleTimeout;
  IdleActionGuard? _searchGuard;

  final _stateController = StreamController<SearchState>.broadcast();
  SearchState _state = const SearchState();
  Map<String, int> _resultIndex = {};

  Stream<SearchState> get stateStream => _stateController.stream;
  SearchState get currentState => _state;

  String get projectId => session.projectId;

  SearchService.fromSession(
    this.session, {
    this.checkoutId = 'main',
    this.searchIdleTimeout = const Duration(seconds: 12),
  }) {
    _heavySub = session.checkoutHeavyStream(checkoutId).listen(_onHeavy);
    _upSub = session.upChanges.listen((up) {
      if (up) {
        _runQueryAwaitingUp();
      } else {
        _strandStreamingSearch();
      }
    });
  }

  void _setState(SearchState state) {
    if (_disposed) return;
    _state = state;
    _stateController.add(state);
  }

  void _onHeavy(InboundFrame f) {
    switch (f.parsed) {
      case final FileSearchResultMessage msg:
        _handleSearchResult(msg);
      case final FileSearchDoneMessage msg:
        _handleSearchDone(msg);
    }
  }

  // --- Public methods ---

  void search(String query) {
    if (_disposed) return;
    _queryAwaitingUp = null;
    if (query.isEmpty) {
      _cancelCurrent();
      _resultIndex = {};
      _setState(const SearchState());
      return;
    }

    session.analytics?.track(AnalyticsEvents.searchUsed);
    _start(query);
  }

  /// Results for a search already sent ride the link that just dropped, and a
  /// reconnect does not carry them on, so waiting out the idle window would
  /// only end in a "stalled" notice with nothing rerun. A search whose send is
  /// still pending is left to its send outcome.
  void _strandStreamingSearch() {
    if (_disposed || _searchGuard == null || !_state.isSearching) return;
    _searchGuard?.settle();
    _searchGuard = null;
    _awaitUp(_state.query);
  }

  void _awaitUp(String query) {
    _queryAwaitingUp = query;
    _setState(
      _state.copyWith(
        isSearching: false,
        clearCurrentRequestId: true,
        error: _awaitingUpCopy,
        awaitingUp: true,
      ),
    );
  }

  void _runQueryAwaitingUp() {
    final query = _queryAwaitingUp;
    if (_disposed || query == null || !session.isUp) return;
    _queryAwaitingUp = null;
    if (_state.query != query || _state.isSearching) return;
    _start(query);
  }

  void _start(String query) {
    _cancelCurrent();
    _resultIndex = {};

    final requestId = const Uuid().v4();
    _setState(
      _state.copyWith(
        query: query,
        isSearching: true,
        currentRequestId: requestId,
        results: [],
        totalMatches: 0,
        totalFiles: 0,
        clearDuration: true,
        clearEngine: true,
        clearError: true,
        awaitingUp: false,
      ),
    );

    detached('SearchService', 'file:search', () async {
      final outcome = await session.trySendForCheckout(
        checkoutId,
        createAbMessage('file:search', {
          'projectId': projectId,
          'query': query,
          'caseSensitive': _state.caseSensitive,
          'regex': _state.regex,
          'wholeWord': _state.wholeWord,
          'requestId': requestId,
        }),
      );
      // A newer search or a clear can land while the send is pending; its
      // state is not ours to touch.
      if (_disposed || _state.currentRequestId != requestId) return;
      if (outcome != SendOutcome.accepted) {
        // Refused with the session up (too large, a failed write) there is no
        // reconnect to run it on, so it reads as any other stalled search.
        if (!session.isUp) {
          _awaitUp(query);
          return;
        }
        _setState(
          _state.copyWith(
            isSearching: false,
            clearCurrentRequestId: true,
            error: 'Search stalled — no response from the agent',
          ),
        );
        return;
      }
      // Accepted just before a drop whose edge has already passed: no down
      // edge is left to end it, and its results cannot arrive.
      if (!session.isUp) {
        _awaitUp(query);
        return;
      }
      _armIdleGuard(requestId);
    });
  }

  /// Tier-2 streaming action: bound by inactivity, not wall-clock (a large
  /// search legitimately streams for a while). Armed only once the send is
  /// accepted, so time spent unable to send never reads as a stalled agent.
  /// Guarded on requestId so a superseding search's timeout can't clear the
  /// newer one.
  void _armIdleGuard(String requestId) {
    final guard = _searchGuard = IdleActionGuard(searchIdleTimeout);
    unawaited(
      guard.done.catchError((_) {
        if (_disposed || _state.currentRequestId != requestId) return;
        // A drop under the search is the reason it went quiet, and "no
        // response from the agent" would blame the wrong party. The down edge
        // normally ends it first; this covers the timer winning the race
        // against that edge's delivery.
        if (identical(_searchGuard, guard)) _searchGuard = null;
        if (!session.isUp) {
          _awaitUp(_state.query);
          return;
        }
        _setState(
          _state.copyWith(
            isSearching: false,
            clearCurrentRequestId: true,
            error: 'Search stalled — no response from the agent',
          ),
        );
      }),
    );
  }

  void toggleCaseSensitive() {
    _setState(_state.copyWith(caseSensitive: !_state.caseSensitive));
    if (_state.query.isNotEmpty) search(_state.query);
  }

  void toggleRegex() {
    _setState(_state.copyWith(regex: !_state.regex));
    if (_state.query.isNotEmpty) search(_state.query);
  }

  void toggleWholeWord() {
    _setState(_state.copyWith(wholeWord: !_state.wholeWord));
    if (_state.query.isNotEmpty) search(_state.query);
  }

  // --- Message handlers ---

  void _handleSearchResult(FileSearchResultMessage msg) {
    if (msg.requestId != _state.currentRequestId) return;

    final resultsCopy = [..._state.results];

    // Group by path first: addMatches copies the file's whole accumulated list,
    // so it runs once per path per batch rather than once per match.
    final batchByPath = <String, List<SearchMatch>>{};
    for (final match in msg.matches) {
      batchByPath
          .putIfAbsent(match.path, () => <SearchMatch>[])
          .add(
            SearchMatch(
              line: match.line,
              column: match.column,
              lineContent: match.lineContent,
              contextBefore: match.contextBefore,
              contextAfter: match.contextAfter,
            ),
          );
    }

    for (final MapEntry(key: path, value: matches) in batchByPath.entries) {
      final existingIndex = _resultIndex[path];
      if (existingIndex != null) {
        resultsCopy[existingIndex] = resultsCopy[existingIndex].addMatches(
          matches,
        );
      } else {
        _resultIndex[path] = resultsCopy.length;
        resultsCopy.add(SearchFileGroup(path: path, matches: matches));
      }
    }

    // Activity — the search is alive; reset the idle clock.
    _searchGuard?.poke();
    _setState(_state.copyWith(results: resultsCopy));
  }

  void _handleSearchDone(FileSearchDoneMessage msg) {
    if (msg.requestId != _state.currentRequestId) return;

    _searchGuard?.settle();
    _searchGuard = null;
    _setState(
      _state.copyWith(
        isSearching: false,
        totalMatches: msg.totalMatches,
        totalFiles: msg.totalFiles,
        duration: msg.duration,
        engine: msg.engine,
        error: msg.error,
        clearCurrentRequestId: true,
      ),
    );
  }

  void _cancelCurrent() {
    // Superseded / cleared — a clean end, not a strand.
    _searchGuard?.settle();
    _searchGuard = null;
    final requestId = _state.currentRequestId;
    if (requestId != null && _state.isSearching) {
      session.sendForCheckout(
        checkoutId,
        createAbMessage('file:search-cancel', {
          'projectId': projectId,
          'requestId': requestId,
        }),
      );
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _searchGuard?.settle();
    _searchGuard = null;
    await _upSub?.cancel();
    _upSub = null;
    await _heavySub?.cancel();
    _heavySub = null;
    await _stateController.close();
  }
}
