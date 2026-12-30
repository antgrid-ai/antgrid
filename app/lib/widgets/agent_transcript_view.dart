import 'dart:math' as math;

import 'package:flutter/material.dart'
    show SelectionArea, SelectableRegionState;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';

import '../design/ab_carbon.dart';
import '../models/agent_event.dart';
import '../models/fetch_status.dart';
import '../models/workspace_view.dart';
import '../providers/link_status.dart';
import '../providers/providers.dart';
import '../providers/sessions.dart';
import '../providers/visible_surface.dart';
import '../services/agent_session_service.dart';
import '../services/attach_hydration.dart';
import '../util/ab_log.dart';
import '../util/detached.dart';
import 'carbon_confirm.dart';
import 'carbon_empty_state.dart';
import 'transcript/background_tasks_strip.dart';
import 'transcript/pending_prompt_panel.dart';
import 'transcript/rows/compaction_divider.dart';
import 'transcript/rows/error_banner.dart';
import 'transcript/rows/explore_group_row.dart';
import 'transcript/rows/message_row.dart';
import 'transcript/rows/plan_checklist.dart';
import 'transcript/rows/prompt_marker_row.dart';
import 'transcript/rows/reasoning_block.dart';
import 'transcript/rows/subtask_row.dart';
import 'transcript/rows/tool_call_card.dart';
import 'transcript/rows/turn_fold_row.dart';
import 'transcript/rows/unknown_row.dart';
import 'transcript/rows/usage_footer_row.dart';
import 'transcript/rows/working_row.dart';
import 'transcript/selection/transcript_clipboard.dart';
import 'transcript/selection/transcript_selection_scope.dart';
import 'transcript/selection/transcript_selection_menu.dart';
import 'transcript/transcript_carbon_kit.dart';
import 'transcript/transcript_composer.dart';
import 'transcript/transcript_row_memo.dart';
import 'transcript/transcript_rows.dart';

// A readable measure for chat prose; wider and lines outrun the eye.
const double _kTranscriptMaxWidth = 680.0;

// Built-in rows pad their own content by spacing03, so adding spacing04 here
// puts touch text 20pt from the screen edge, and spacing03 on desktop a 16pt
// edge. Extension rows bring their own padding on top of this inset.
const double _kTouchListInset = CarbonSpacing.spacing04;
const double _kDesktopListInset = CarbonSpacing.spacing03;

/// Builds the widget for an [ExtensionRowData] of the kind it was registered
/// under.
typedef TranscriptRowBuilder =
    Widget Function(BuildContext context, String sessionId, Object payload);

final _rowBuilders = <String, TranscriptRowBuilder>{};

/// Registers the builder for rows made with `TranscriptRow.extension(kind, …)`.
/// Registering a kind again replaces its builder.
void registerTranscriptRowBuilder(String kind, TranscriptRowBuilder builder) =>
    _rowBuilders[kind] = builder;

/// Builds a [MessageRowData.footer] of the kind it was registered under.
typedef TranscriptFooterBuilder =
    MessageFooter Function(String sessionId, Object payload);

final _footerBuilders = <String, TranscriptFooterBuilder>{};

void registerTranscriptFooter(String kind, TranscriptFooterBuilder builder) =>
    _footerBuilders[kind] = builder;

/// Builds what a [MessageRowData.replyMenu] of the kind it was registered under
/// adds to the reply's Copy action, for the ref's target.
typedef TranscriptReplyMenuBuilder = ReplyMenuEntries Function(String target);

final _replyMenuBuilders = <String, TranscriptReplyMenuBuilder>{};

void registerTranscriptReplyMenu(
  String kind,
  TranscriptReplyMenuBuilder builder,
) => _replyMenuBuilders[kind] = builder;

ReplyMenuEntries? _replyMenuEntries(TranscriptReplyMenuRef? ref) =>
    ref == null ? null : _replyMenuBuilders[ref.kind]?.call(ref.target);

/// What one feature adds around a session's transcript; null leaves it
/// untouched.
class TranscriptSessionExtras {
  const TranscriptSessionExtras({
    this.rows,
    this.top,
    this.beforeComposer,
    this.composer,
    this.allowRevert = true,
    this.replyActionsAtEnd = false,
    this.wrap,
    this.showPermissionPrompts = true,
  });

  /// Must return the same list for the same inputs: the view keeps its row
  /// widgets for as long as this result is identical.
  final List<TranscriptRow> Function(List<TranscriptRow> base)? rows;

  /// Above the list.
  final Widget? top;

  /// Between the list and the existing strips.
  final Widget? beforeComposer;

  /// Replaces the transcript composer.
  final Widget? composer;
  final bool allowRevert;

  /// See [MessageRow.actionsAtEnd].
  final bool replyActionsAtEnd;
  final Widget Function(Widget column)? wrap;

  /// False where the feature shows the session's permission requests as its
  /// own cards, so the same request is not offered twice.
  final bool showPermissionPrompts;
}

typedef TranscriptExtrasFor =
    TranscriptSessionExtras? Function(
      WidgetRef ref,
      BuildContext context,
      String sessionId,
    );

TranscriptExtrasFor? _extrasFor;

/// One registrant owns the per-session extras.
void registerTranscriptExtras(TranscriptExtrasFor extrasFor) {
  assert(
    _extrasFor == null,
    'registerTranscriptExtras: a registrant is already installed',
  );
  _extrasFor = extrasFor;
}

@visibleForTesting
void debugResetTranscriptExtensions() {
  _rowBuilders.clear();
  _footerBuilders.clear();
  _replyMenuBuilders.clear();
  _extrasFor = null;
}

/// Structured-agent transcript, rendered as a flat list of [TranscriptRow]s
/// derived from [AgentSessionState] (see [deriveRows]). Sends prompts back
/// through [AgentSessionService].
class AgentTranscriptView extends ConsumerStatefulWidget {
  final String sessionId;

  const AgentTranscriptView({super.key, required this.sessionId});

  @override
  ConsumerState<AgentTranscriptView> createState() =>
      _AgentTranscriptViewState();
}

class _AgentTranscriptViewState extends ConsumerState<AgentTranscriptView> {
  final _scroll = ScrollController();
  final _panelFocus = FocusNode();
  final _selection = TranscriptSelectionController();
  final _expandedTurnIds = <String>{};
  final _expandedItemIds = <String>{};
  final _expandedReasoningIds = <String>{};
  final _expandedGroupIds = <String>{};
  final _dismissedErrorTurnIds = <String>{};

  /// Latest version whose update chip the user dismissed for this view. A newer
  /// `latest` re-surfaces the chip (the value won't match).
  String? _dismissedUpdateVersion;
  bool _following = true;
  bool _newSinceScroll = false;
  int _lastRowCount = 0;

  // Set when a "Load earlier" tap starts, so the rows that land above the
  // viewport do not move what the user is reading. See [_settleEarlierAnchor].
  _EarlierAnchor? _earlierAnchor;

  // Set when a reload replaces the rows under a reader who has scrolled away
  // from the bottom. See [_captureReloadAnchor].
  _ReloadAnchor? _reloadAnchor;

  // The service the transcript hydrator was registered on, pinned so dispose can
  // deregister the exact instance without ref.watch (illegal there). See
  // AgentSessionService.stopHydrating. Also the key [_armHydration] compares
  // against to detect a service swap.
  AgentSessionService? _hydratedOn;
  bool _armScheduled = false;

  // Load prior turns for this session, re-arming on every SERVICE SWAP rather
  // than once at mount. AgentPanel keys this view by session id, so a fresh
  // State mounts for whichever chat session becomes active — but the mount
  // instant is NOT when the service is necessarily resolved, and it is not the
  // only time the session this view must hydrate against changes:
  //
  //  - A reconnect (a supervisor block the user retried) invalidates
  //    `projectSessionProvider`, which builds a WHOLE new
  //    ProjectSession: new transport, new AgentSessionService, empty transcript.
  //    Its predecessor's hydrator dies with its transport.
  //  - Around that swap `sessionsStateProvider` serves the OUTGOING service's
  //    list for a frame (Riverpod retains the previous AsyncData while it
  //    re-subscribes — see freshSessionsStateProvider), so the view can mount,
  //    or remount, before the incoming session has resolved.
  //
  // A mount-only hydrate loses both: the pull is either never registered or
  // registered on a service whose transport is already dead, and the user is
  // left on "Send a message to start" with the history intact on the bridge
  // until they leave the session and reopen it. Keying off the resolved service
  // identity is what makes every one of those paths converge here.
  void _armHydration() {
    final svc = serviceWhenReady(ref, agentSessionServiceProvider);
    if (svc == null || identical(svc, _hydratedOn) || _armScheduled) return;
    _armScheduled = true;
    // Post-frame, not inline: hydrateIfNeeded publishes state synchronously, and
    // emitting into a provider mid-build is illegal.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _armScheduled = false;
      if (!mounted) return;
      final entry = ref.read(activeSessionProvider);
      if (entry == null || entry.id != widget.sessionId) return;
      final armed = hydrateAttachedChatIfNeeded(ref, entry);
      if (armed == null || identical(armed, _hydratedOn)) return;
      _hydratedOn?.stopHydrating(widget.sessionId);
      _hydratedOn = armed;
    });
  }

  // Rows are a pure function of (state, expansion/dismiss sets). This gate
  // skips re-deriving on rebuilds that changed neither (scroll-follow flips,
  // the update banner).
  // `_ephemeralVersion` bumps on every mutation of the five sets above (all
  // routed through _toggle / the dismiss handler), so a stale list can't
  // outlive a set change, and a new state object from the stream also misses.
  // A miss goes through TranscriptRowCache: it hands back the previous rows of
  // every turn whose object, fold state and usage are unchanged, and it reads
  // `_expandedTurnIds` at derive time. So an item or reasoning toggle
  // re-derives cheaply, and a fold toggle needs no reset of its own.
  final _rowCache = TranscriptRowCache();
  // Row widgets, reused across rebuilds. A State field the row builder starts
  // reading must be folded into [_rowVariant] or the memo renders it stale.
  final _rowWidgets = TranscriptRowWidgetMemo();
  // Keeps the list and composer mounted when an extra adds or drops a wrapper
  // around the column (a feature's first state arriving, or a layout change).
  final _columnKey = GlobalKey(debugLabel: 'transcript column');
  List<TranscriptRow>? _cachedRows;
  // What the extras made of [_cachedRows]; the memo is trimmed when it changes.
  List<TranscriptRow>? _lastShown;
  // [_cachedRows] without permission markers, kept identical while the rows
  // are, so the extras' memo and [_rowWidgets] see the same list.
  List<TranscriptRow>? _unmarkedFrom;
  List<TranscriptRow>? _unmarked;
  bool _allowRevert = true;
  bool _replyActionsAtEnd = false;
  AgentSessionState? _cachedState;
  int _ephemeralVersion = 0;
  int _cachedVersion = -1;

  @override
  void dispose() {
    // Stop re-pulling this session's transcript on every reconnect now that its
    // view is gone — the view is keyed per session id, so this fires exactly
    // when the user navigates off / switches to another session.
    _hydratedOn?.stopHydrating(widget.sessionId);
    _scroll.dispose();
    _panelFocus.dispose();
    super.dispose();
  }

  // A chronological prompt marker points at the always-pinned panel; tapping it
  // scrolls the newest content into view and pulls focus to the panel's field.
  void _focusPendingPanel() {
    _jumpToLatest();
    _panelFocus.requestFocus();
  }

  void _jumpToLatest() {
    if (_scroll.hasClients) {
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
    setState(() {
      _following = true;
      _newSinceScroll = false;
    });
  }

  // Capture the scroll offset before a fold/reasoning/card toggle rebuilds
  // the list with a different total extent, then restore it post-frame so
  // expanding a row above the viewport doesn't yank the scroll position.
  // Only while the user has scrolled away — stick-to-bottom already owns
  // the following case and this would otherwise fight it.
  void _toggleWithScrollStability(VoidCallback toggle) {
    final before = _scroll.hasClients ? _scroll.offset : null;
    setState(toggle);
    if (before == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients && !_following) {
        _scroll.jumpTo(before.clamp(0, _scroll.position.maxScrollExtent));
      }
    });
  }

  AgentSessionService? _service() =>
      serviceWhenReady(ref, agentSessionServiceProvider);

  // A diff block's path is already checkout-relative (git --relative / the
  // agent's own edit args), so this opens it the same way FileExplorerScreen
  // does — no terminalFilePath-style resolve step needed. The file viewer
  // routes by the bridge's reported mimeType, so this works for any file type
  // the viewer already renders, images included.
  void _openToolPath(String path) {
    final fileService = focusedCheckoutServiceOrNull(
      ref.container,
      (s) => s.fileService,
    );
    if (fileService == null) return;
    revealWorkspaceView(ref, WorkspaceView.files);
    fileService.selectFile(path);
  }

  void _loadEarlier() {
    final svc = _service();
    if (svc == null) return;
    if (_scroll.hasClients) {
      final p = _scroll.position;
      // The oldest row is the one just under the header the user tapped, so it
      // is built and on screen to measure.
      final firstKey = _cachedRows?.firstOrNull?.rowKey;
      _earlierAnchor = _EarlierAnchor(
        distFromBottom: p.maxScrollExtent - p.pixels,
        rowCount: _lastRowCount,
        rowKey: firstKey,
        rowTop: firstKey == null ? null : _rowTop(firstKey),
      );
    }
    if (_following) setState(() => _following = false);
    detached(
      'AgentTranscript',
      'load earlier',
      () => svc.loadEarlier(widget.sessionId),
    );
  }

  /// Global top of the built row keyed [rowKey], or null when it is not built.
  double? _rowTop(String rowKey) => _builtRowTops({rowKey})[rowKey];

  /// Global tops of the built rows among [rowKeys], in list order.
  Map<String, double> _builtRowTops(Set<String> rowKeys) {
    final tops = <String, double>{};
    void visit(Element e) {
      if (tops.length == rowKeys.length) return;
      final key = e.widget.key;
      if (e.widget is KeyedSubtree &&
          key is ValueKey<String> &&
          rowKeys.contains(key.value)) {
        final ro = e.renderObject;
        if (ro is RenderBox && ro.attached) {
          tops[key.value] = ro.localToGlobal(Offset.zero).dy;
        }
        return;
      }
      e.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
    return tops;
  }

  // A reload replaces the whole list, and it usually ends later than the one
  // it replaces: the agent moved on while we were away, so turns drop off the
  // top and the "Load earlier" header can come and go. The list keeps its
  // offset, not its content, so the rows the reader was looking at are
  // remembered here, from the layout still on screen, and put back after.
  void _captureReloadAnchor(
    List<TranscriptRow> oldRows,
    bool oldShowEarlier,
  ) {
    if (!_scroll.hasClients) return;
    final viewport = _scroll.position.context.notificationContext
        ?.findRenderObject();
    if (viewport is! RenderBox || !viewport.attached) return;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    final tops = _builtRowTops({for (final r in oldRows) r.rowKey});
    if (tops.isEmpty) return;
    // The first rows fully on screen first, then anything else built: an
    // earlier one may be among the turns the reload drops.
    final candidates = [
      for (final e in tops.entries)
        if (e.value >= viewportTop - 0.5) (e.key, e.value),
      for (final e in tops.entries)
        if (e.value < viewportTop - 0.5) (e.key, e.value),
    ];
    final header = oldShowEarlier ? 1 : 0;
    _reloadAnchor = _ReloadAnchor(candidates, {
      for (final (i, r) in oldRows.indexed) r.rowKey: i + header,
    });
  }

  // The list only estimates the extent of rows it has not laid out, so a row
  // pushed out of the built range is first brought near by its index and then
  // measured; a built one is measured straight away. A few frames at most.
  void _settleReloadAnchor(List<TranscriptRow> rows, bool showEarlier) {
    final anchor = _reloadAnchor;
    if (anchor == null) return;
    final header = showEarlier ? 1 : 0;
    final newIndex = {
      for (final (i, r) in rows.indexed) r.rowKey: i + header,
    };
    final itemCount = rows.length + header;
    var attempts = 0;
    void settle() {
      if (!mounted || !identical(_reloadAnchor, anchor)) return;
      if (!_scroll.hasClients || _following) {
        _reloadAnchor = null;
        return;
      }
      final survivor = anchor.candidates
          .where((c) => newIndex.containsKey(c.$1))
          .firstOrNull;
      if (survivor == null) {
        _reloadAnchor = null;
        return;
      }
      final (key, was) = survivor;
      final p = _scroll.position;
      final now = _rowTop(key);
      double target;
      if (now != null) {
        if ((now - was).abs() < 0.5) {
          _reloadAnchor = null;
          return;
        }
        target = p.pixels + now - was;
      } else {
        final perItem = (p.maxScrollExtent + p.viewportDimension) / itemCount;
        target = p.pixels + (newIndex[key]! - anchor.oldIndex[key]!) * perItem;
      }
      _scroll.jumpTo(target.clamp(0.0, p.maxScrollExtent));
      if (++attempts < 4) {
        WidgetsBinding.instance.addPostFrameCallback((_) => settle());
      } else {
        _reloadAnchor = null;
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => settle());
  }

  // Keeps what the user was reading where it was once earlier rows have landed
  // above the viewport. The list only estimates the extent of rows it has not
  // laid out, so a distance from the bottom is good for getting the old first
  // row built and no better; the frames after that measure that row itself and
  // close the remaining gap.
  void _settleEarlierAnchor(AgentSessionState state, int rowCount) {
    final anchor = _earlierAnchor;
    if (anchor == null) return;
    if (state.loadingEarlier) {
      anchor.sawLoading = true;
      return;
    }
    final grew = rowCount > anchor.rowCount;
    if (!grew && !anchor.sawLoading) return;
    _earlierAnchor = null;
    if (!grew) return;
    void restore() {
      if (!mounted || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      _scroll.jumpTo((max - anchor.distFromBottom).clamp(0.0, max));
    }

    void refine() {
      final key = anchor.rowKey;
      final was = anchor.rowTop;
      if (!mounted || !_scroll.hasClients || key == null || was == null) return;
      final now = _rowTop(key);
      if (now == null || (now - was).abs() < 0.5) return;
      final p = _scroll.position;
      _scroll.jumpTo((p.pixels + now - was).clamp(0.0, p.maxScrollExtent));
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      restore();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        refine();
        WidgetsBinding.instance.addPostFrameCallback((_) => refine());
      });
    });
  }

  void _retryHydration() {
    final svc = _service();
    _hydratedOn = svc ?? _hydratedOn;
    if (svc == null) return;
    detached(
      'AgentTranscript',
      'retry hydration',
      () => svc.hydrateIfNeeded(widget.sessionId),
    );
  }

  // Confirm the upgrade, then run it in-app via the gated agent:update verb:
  // the agent quiesces the running codex session(s) to release the machine-wide
  // binary lock, runs `codex update`, and restarts them. Progress and outcome
  // surface through AgentSessionState.updating / updateResult (see _UpdateBanner).
  Future<void> _showUpdateDialog(
    BuildContext context,
    AgentUpdateAvailable upd,
  ) async {
    final confirmed = await showCarbonConfirm(
      context,
      title: '${upd.tool} update available',
      body:
          'You have ${upd.tool} ${upd.installed}; ${upd.latest} is available. '
          'Antgrid will pause the running ${upd.tool} session(s) on the agent '
          'machine, run the update, and restart them. This replaces the '
          'machine-wide ${upd.tool} binary.',
      confirmLabel: 'Update now',
      cancelLabel: 'Later',
    );
    if (!confirmed) return;
    _service()?.requestUpdate(widget.sessionId, upd.tool);
  }

  Future<void> _confirmRevert(MessageRowData row) async {
    final confirmed = await showCarbonConfirm(
      context,
      title: 'Revert conversation',
      body:
          'This message and everything after it is removed from the chat. '
          'Files are not changed.',
      confirmLabel: 'Revert',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    _service()?.revert(
      widget.sessionId,
      turnId: row.turnId,
      itemId: row.item.itemId,
      messageId: row.item.revertMessageId,
      partId: row.item.revertPartId,
    );
  }

  void _toggle(Set<String> set, String id) {
    set.contains(id) ? set.remove(id) : set.add(id);
    _ephemeralVersion++;
  }

  void _stickToBottom() {
    if (_following && _scroll.hasClients) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  }

  // Twice, a frame apart, for the reason [_onComposerResized] gives: the first
  // jump lands on an estimated extent that the relayout it causes refines. The
  // second only if nothing has moved the list in between.
  void _followBottom() {
    if (!mounted || !_following || !_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    final landed = _scroll.position.pixels;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients && _scroll.position.pixels == landed) {
        _stickToBottom();
      }
    });
  }

  // The composer resizes on its own (a draft gaining a line, a suggestion panel
  // opening) without this State rebuilding, and the viewport shrinks with it:
  // keeping the newest row in view while following is this jump's whole job.
  // Post-frame only: the notification fires inside layout, where a jump would
  // mutate the viewport mid-layout. Repeated one frame later because the
  // list's extent is estimated for rows it has not laid out, and the first
  // jump's relayout refines it.
  bool _onComposerResized(SizeChangedLayoutNotification _) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _stickToBottom();
      WidgetsBinding.instance.addPostFrameCallback((_) => _stickToBottom());
    });
    return true;
  }

  List<TranscriptRow> _withoutPermissionMarkers(List<TranscriptRow> rows) {
    if (!identical(rows, _unmarkedFrom)) {
      _unmarkedFrom = rows;
      _unmarked = [
        for (final r in rows)
          if (r is! PromptMarkerRowData || !r.isPermission) r,
      ];
    }
    return _unmarked!;
  }

  @override
  Widget build(BuildContext context) {
    _armHydration();
    final stateAsync = ref.watch(agentSessionStateProvider(widget.sessionId));
    // `.value` (nullable), not `.value ?? const AgentSessionState()`: the
    // latter collapses AsyncValue.loading into the empty state, flashing
    // "Send a message to start" before a real session's history has loaded.
    final state = stateAsync.value;

    final extras = _extrasFor?.call(ref, context, widget.sessionId);
    // Without capabilities no agent is running, so nothing would revert.
    _allowRevert =
        (extras?.allowRevert ?? true) &&
        (state?.capabilities?.canRevert ?? false);
    _replyActionsAtEnd = extras?.replyActionsAtEnd ?? false;

    Widget body;
    if (state == null) {
      body = stateAsync.hasError
          ? const CarbonEmptyState.compact(
              heading: 'Could not load this session',
            )
          : const _BodyLoading(connectingAware: true);
    } else {
      final prev = _cachedState;
      final prevRows = _cachedRows;
      if (!identical(state, _cachedState) ||
          _cachedVersion != _ephemeralVersion ||
          _cachedRows == null) {
        _cachedRows = _rowCache.derive(
          state,
          expandedTurnIds: _expandedTurnIds,
          expandedGroupIds: _expandedGroupIds,
          dismissedErrorTurnIds: _dismissedErrorTurnIds,
        );
        _cachedState = state;
        _cachedVersion = _ephemeralVersion;
      }
      final base = (extras?.showPermissionPrompts ?? true)
          ? _cachedRows!
          : _withoutPermissionMarkers(_cachedRows!);
      final rows = extras?.rows?.call(base) ?? base;
      if (!identical(rows, _lastShown)) {
        _rowWidgets.retainOnly(rows);
        _lastShown = rows;
      }

      // What sits above the reader changed: the list was replaced (a reload,
      // or a pushed history) rather than grown at the bottom. "Load earlier"
      // has its own anchor. A fetch that finishes is counted too, for rows it
      // reshaped in place; one that failed changed nothing, and the anchor then
      // finds every row where it was.
      final reloaded =
          !_following &&
          _earlierAnchor == null &&
          prev != null &&
          !identical(prev, state) &&
          prevRows != null &&
          prevRows.isNotEmpty &&
          rows.isNotEmpty &&
          (prevRows.first.rowKey != rows.first.rowKey ||
              prev.hasEarlier != state.hasEarlier ||
              (prev.loading && !state.loading));
      if (reloaded) _captureReloadAnchor(prevRows, prev.hasEarlier);

      // Stick-to-bottom: jump after the frame that laid out any new rows, but
      // only while the user hasn't scrolled away to read earlier history. Only
      // register the callback when following so we don't schedule a closure
      // every build; the inner guard still re-checks in case state changed.
      if (_following) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _followBottom());
      } else if (reloaded) {
        _settleReloadAnchor(rows, state.hasEarlier);
      }

      // Read, not setState: this runs during build, and the pill below reads
      // the same field in this build pass. `_lastRowCount` is the prior
      // build's count, so growth here means new rows arrived while scrolled
      // away.
      // Rows prepended by "Load earlier" are not news, so the anchor claims
      // them first.
      final hadAnchor = _earlierAnchor != null;
      _settleEarlierAnchor(state, rows.length);
      final prepended = hadAnchor && _earlierAnchor == null;
      if (!_following && !prepended && rows.length > _lastRowCount) {
        _newSinceScroll = true;
      }
      _lastRowCount = rows.length;

      // `loading` is checked INSIDE the empty branch, not ahead of it: a
      // transcript refetch (the turn-end hydration retry) runs against a session
      // that already has rows, and a spinner must never replace history the user
      // is reading. It only ever stands in for an empty body.
      body = rows.isEmpty
          ? (state.fetchStatus == FetchStatus.waitingForConnection
                ? const _BodyLoading(connectingAware: true)
                : state.loading
                ? const _BodyLoading()
                : state.hydrationFailed
                ? _HydrationRetryRow(onRetry: _retryHydration)
                : const CarbonEmptyState.compact(
                    heading: 'Send a message to start',
                  ))
          : TranscriptSelectionScope(
              controller: _selection,
              // TODO(flutter#161010): pass selectionHeightStyle: BoxHeightStyle.strut
              // once SelectionArea exposes it (PR flutter#186802) for uniform-height
              // selection rects across mixed font sizes. Until then the painted
              // highlight is hardcoded to BoxHeightStyle.tight (per-glyph metrics),
              // so inline code / headings highlight at different heights than body
              // text. Inline code sits a step below the prose on both densities,
              // so its highlight is shorter.
              // Ctrl/Cmd+C hits SelectableRegion's built-in copy action, which
              // writes text/plain only and never reaches our resolver. That
              // action is registered via Action.overridable, so overriding
              // CopySelectionTextIntent from this parent Actions routes the
              // keyboard copy through the same rich path as the menu's Copy.
              child: Actions(
                actions: <Type, Action<Intent>>{
                  CopySelectionTextIntent:
                      CallbackAction<CopySelectionTextIntent>(
                        onInvoke: (_) {
                          _selection
                              .copy(CopyKind.rich)
                              .catchError(
                                (Object e) => AbLog.error(
                                  'AgentTranscript',
                                  'copy failed',
                                  fields: {'error': '$e'},
                                ),
                              );
                          return null;
                        },
                      ),
                },
                // SelectionArea must wrap ONLY the list, never the overlay
                // chrome: a widget (e.g. the jump-to-latest chip) appearing
                // inside the SelectionArea mid-selection re-registers a
                // selectable with its delegate, and the framework then replays
                // the drag-time screen coordinates against the new scroll
                // offset — visibly re-anchoring an active selection onto the
                // wrong text (StaticSelectionContainerDelegate.didChangeSelectables).
                child: LayoutBuilder(
                  builder: (context, box) {
                    final gutter = math.max(
                      0.0,
                      (box.maxWidth - _kTranscriptMaxWidth) / 2,
                    );
                    return Stack(
                      children: [
                        _transcriptList(state, rows, gutter: gutter),
                        if (!_following)
                          _JumpToLatest(
                            newMessages: _newSinceScroll,
                            gutter: gutter,
                            onPressed: _jumpToLatest,
                          ),
                      ],
                    );
                  },
                ),
              ),
            );
    }

    final effectiveState = state ?? const AgentSessionState();

    // Names the agent a Retry would update. Read here, not shared with the
    // composer, which resolves its own copy for catalog caching.
    final toolKey = ref.watch(
      freshSessionsStateProvider.select(
        (s) =>
            s?.sessions.firstWhereOrNull((e) => e.id == widget.sessionId)?.tool,
      ),
    );

    // The update strip surfaces three mutually-exclusive states (precedence
    // updating > result > available inside _UpdateBanner): an in-flight update,
    // its outcome, or a dismissible "newer CLI available" advisory.
    final availableUpdate = switch (effectiveState.updateAvailable) {
      final upd? when upd.latest != _dismissedUpdateVersion => upd,
      _ => null,
    };
    final showUpdateBanner =
        effectiveState.updating ||
        effectiveState.updateResult != null ||
        availableUpdate != null;
    // Which agent a Retry would update. Everything that could name it, in
    // descending confidence: the failed run itself, the advisory that offered
    // the update, then the session's own tool. All three null (a custom launch
    // command) disables the button — firing an update for an agent nobody named
    // is worse than not offering one.
    final retryTool = [
      effectiveState.updateResult?.tool,
      availableUpdate?.tool,
      toolKey,
    ].firstWhereOrNull((t) => t != null && t.isNotEmpty);


    return AbCarbonScope(
      child: NotificationListener<SizeChangedLayoutNotification>(
        onNotification: _onComposerResized,
        child: _wrapColumn(
          extras,
          Column(
          key: _columnKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Both slots always exist, so the list keeps its position among
            // the children when an extra appears or goes.
            _ReadingWidth(child: extras?.top ?? const SizedBox.shrink()),
            // Full width, unlike its siblings: the scrollbar is painted at the
            // list's own edge, so the list insets its rows instead.
            Expanded(child: body),
            _ReadingWidth(
              child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
              extras?.beforeComposer ?? const SizedBox.shrink(),
              BackgroundTasksStrip(
                tasks: effectiveState.backgroundTasks?.tasks ?? const [],
                onStop: (task) =>
                    _service()?.stopTask(widget.sessionId, task.taskId),
              ),
              // The State's own context sits above AbCarbonScope; the confirm
              // modal needs one beneath it.
              if (showUpdateBanner)
                Builder(builder: (scopedContext) => _UpdateBanner(
                  updating: effectiveState.updating,
                  result: effectiveState.updateResult,
                  available: availableUpdate,
                  onUpdate: availableUpdate == null
                      ? null
                      : () => _showUpdateDialog(scopedContext, availableUpdate),
                  onRetry: retryTool == null
                      ? null
                      : () => _service()?.requestUpdate(
                          widget.sessionId,
                          retryTool,
                        ),
                  onDismissResult: () =>
                      _service()?.dismissUpdateResult(widget.sessionId),
                  onDismissAvailable: availableUpdate == null
                      ? null
                      : () => setState(
                          () => _dismissedUpdateVersion = availableUpdate.latest,
                        ),
                )),
              PendingPromptPanel(
                permissions: (extras?.showPermissionPrompts ?? true)
                    ? effectiveState.pendingPermissions
                    : const [],
                questions: effectiveState.pendingQuestions,
                inputFocusNode: _panelFocus,
                onPermission: (request, optionId, {note}) =>
                    _service()?.resolvePermission(
                      request.sessionId,
                      request.permissionId,
                      optionId,
                      note: note,
                    ),
                onQuestion: (question, answer) => _service()?.resolveQuestion(
                  question.sessionId,
                  question.questionId,
                  answer,
                ),
              ),
              extras?.composer ??
                  TranscriptComposer(sessionId: widget.sessionId),
            ],
            ),
            ),
          ],
          ),
        ),
      ),
    );
  }

  static Widget _wrapColumn(TranscriptSessionExtras? extras, Widget column) =>
      extras?.wrap?.call(column) ?? column;

  @override
  void reassemble() {
    super.reassemble();
    // A hot reload must rebuild rows with the new code rather than hand back
    // the widgets the old code built.
    _rowWidgets.clear();
  }

  /// The per-row inputs the row builder reads from this State rather than from
  /// the row itself, packed for [TranscriptRowWidgetMemo]'s key.
  int _rowVariant(TranscriptRow row, Set<String> backgroundItemIds) =>
      switch (row) {
        ReasoningRowData r =>
          _expandedReasoningIds.contains(r.item.itemId) ? 1 : 0,
        ToolCallRowData r =>
          (_expandedItemIds.contains(r.item.itemId) ? 1 : 0) |
              (backgroundItemIds.contains(r.item.itemId) ? 2 : 0),
        TurnFoldRowData r => _expandedTurnIds.contains(r.turnId) ? 1 : 0,
        // Neither the revert affordance nor the place of the actions is part
        // of the row, so a memoised row must not survive a switch.
        MessageRowData r when r.isUser => _allowRevert ? 0 : 1,
        MessageRowData() => _replyActionsAtEnd ? 1 : 0,
        _ => 0,
      };

  /// The selectable, scrolling transcript list. Row widgets come from
  /// [_rowWidgets], so a rebuild of the list re-runs the item builder but only
  /// builds the rows whose inputs changed.
  Widget _transcriptList(
    AgentSessionState state,
    List<TranscriptRow> rows, {
    required double gutter,
  }) {
    final backgroundItemIds = <String>{
      for (final t
          in state.backgroundTasks?.tasks ?? const <AgentBackgroundTask>[])
        if (t.itemId != null) t.itemId!,
    };
    return Builder(
      builder: (scoped) {
        return SelectionArea(
          onSelectionChanged: (content) =>
              _selection.onSelectionChanged(content?.plainText),
          // The menu opens from the list's own context: the toolbar overlay
          // sits above AbCarbonScope.
          contextMenuBuilder: (_, s) => _selectionMenu(scoped, s),
          child: _listBody(
            state,
            rows,
            backgroundItemIds,
            horizontalInset:
                gutter +
                (CarbonTheme.of(scoped).isTouch
                    ? _kTouchListInset
                    : _kDesktopListInset),
          ),
        );
      },
    );
  }

  Widget _listBody(
    AgentSessionState state,
    List<TranscriptRow> rows,
    Set<String> backgroundItemIds, {
    required double horizontalInset,
  }) {
    final showEarlier = state.hasEarlier && rows.isNotEmpty;
    return NotificationListener<UserScrollNotification>(
        onNotification: (notification) {
          // A sideways drag on a wide fence or table notifies from the nested
          // horizontal scrollable; only the list's own vertical scroll counts.
          if (notification.depth != 0) return false;
          if (notification.direction == ScrollDirection.forward) {
            if (_following) setState(() => _following = false);
          } else if (_scroll.hasClients &&
              _scroll.position.maxScrollExtent - _scroll.position.pixels <=
                  40) {
            if (!_following || _newSinceScroll) {
              setState(() {
                _following = true;
                _newSinceScroll = false;
              });
            }
          }
          return false;
        },
        child: ListView.builder(
          controller: _scroll,
          padding: EdgeInsets.symmetric(
            vertical: CarbonSpacing.spacing03,
            horizontal: horizontalInset,
          ),
          itemCount: rows.length + (showEarlier ? 1 : 0),
          itemBuilder: (context, index) {
            if (showEarlier && index == 0) {
              return SelectionContainer.disabled(
                child: _LoadEarlierRow(
                  loading: state.loadingEarlier,
                  failed: state.earlierFailed,
                  onLoad: _loadEarlier,
                ),
              );
            }
            // Rows keep their own index: it feeds selection order and the
            // row memo, and the header is not one of them.
            final i = showEarlier ? index - 1 : index;
            final row = rows[i];
            return _rowWidgets.widgetFor(
              row,
              i,
              _rowVariant(row, backgroundItemIds),
              () => KeyedSubtree(
                key: ValueKey(row.rowKey),
                child: _buildRow(context, row, i, backgroundItemIds),
              ),
            );
          },
        ),
    );
  }

  Widget _selectionMenu(BuildContext host, SelectableRegionState state) =>
      TranscriptSelectionMenu(
        host: host,
        anchors: state.contextMenuAnchors,
        onDismissed: () => state.hideToolbar(false),
        onCopy: (kind) {
          // Fire-and-forget, but never let a clipboard write reject
          // unobserved: an unhandled async error crashes the debug zone and
          // tells the user nothing.
          _selection
              .copy(kind)
              .catchError(
                (Object e) => AbLog.error(
                  'AgentTranscript',
                  'copy failed',
                  fields: {'error': '$e'},
                ),
              );
          state.hideToolbar();
        },
      );

  // Lines a group's children up under the header's title, past its chevron.
  Widget _nestedInset(bool nested, Widget child) => nested
      ? Padding(
          padding: const EdgeInsetsDirectional.only(
            start:
                TranscriptDisclosureRow.iconSlot + CarbonSpacing.spacing03,
          ),
          child: child,
        )
      : child;

  Widget _buildRow(
    BuildContext context,
    TranscriptRow row,
    int rowIndex,
    Set<String> backgroundItemIds,
  ) => switch (row) {
    MessageRowData r => MessageRow(
      data: r,
      rowIndex: rowIndex,
      replyMenu: _replyMenuEntries(r.replyMenu),
      footer: switch (r.footer) {
        final f? => _footerBuilders[f.kind]?.call(widget.sessionId, f.payload),
        null => null,
      },
      actionsAtEnd: _replyActionsAtEnd,
      onRevert: r.isUser && _allowRevert
          ? () => detached(
              'AgentTranscriptView',
              'revert',
              () => _confirmRevert(r),
            )
          : null,
    ),
    ReasoningRowData r => _nestedInset(
      r.nested,
      ReasoningBlock(
        data: r,
        rowIndex: rowIndex,
        expanded: _expandedReasoningIds.contains(r.item.itemId),
        onToggle: () => _toggleWithScrollStability(
          () => _toggle(_expandedReasoningIds, r.item.itemId),
        ),
      ),
    ),
    ToolCallRowData r => _nestedInset(
      r.nested,
      ToolCallCard(
        data: r,
        rowIndex: rowIndex,
        expanded: _expandedItemIds.contains(r.item.itemId),
        isBackground: backgroundItemIds.contains(r.item.itemId),
        onToggle: () => _toggleWithScrollStability(
          () => _toggle(_expandedItemIds, r.item.itemId),
        ),
        onOpenPath: _openToolPath,
      ),
    ),
    ExploreGroupRowData r => ExploreGroupRow(
      data: r,
      onToggle: () => _toggleWithScrollStability(
        () => _toggle(_expandedGroupIds, r.groupKey),
      ),
    ),
    PlanRowData r => PlanChecklist(data: r, rowIndex: rowIndex),
    SubtaskRowData r => SubtaskRow(data: r),
    CompactionRowData r => CompactionDivider(data: r),
    UnknownRowData r => UnknownRow(data: r),
    TurnFoldRowData r => TurnFoldRow(
      data: r,
      expanded: _expandedTurnIds.contains(r.turnId),
      onToggle: () =>
          _toggleWithScrollStability(() => _toggle(_expandedTurnIds, r.turnId)),
    ),
    WorkingRowData r => WorkingRow(
      data: r,
      onStop: () => _service()?.cancel(widget.sessionId),
    ),
    ErrorRowData r => ErrorBanner(
      data: r,
      onDismiss: () => setState(() {
        _dismissedErrorTurnIds.add(r.turnId);
        _ephemeralVersion++;
      }),
    ),
    PromptMarkerRowData r => PromptMarkerRow(
      data: r,
      onTap: _focusPendingPanel,
    ),
    // Phones show no per-message token usage, so a turn with no reply to
    // carry it shows none either.
    UsageRowData r => Builder(
      builder: (context) => CarbonTheme.of(context).isTouch
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(
                left: CarbonSpacing.spacing03,
                right: CarbonSpacing.spacing03,
                top: CarbonSpacing.spacing01,
                bottom: CarbonSpacing.spacing03,
              ),
              child: UsageFooterRow(usage: r.usage),
            ),
    ),
    ExtensionRowData r =>
      _rowBuilders[r.kind]?.call(context, widget.sessionId, r.payload) ??
          const SizedBox.shrink(),
  };
}

class _ReadingWidth extends StatelessWidget {
  const _ReadingWidth({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _kTranscriptMaxWidth),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );
}

class _EarlierAnchor {
  _EarlierAnchor({
    required this.distFromBottom,
    required this.rowCount,
    required this.rowKey,
    required this.rowTop,
  });

  final double distFromBottom;
  final int rowCount;
  final String? rowKey;
  final double? rowTop;
  bool sawLoading = false;
}

class _ReloadAnchor {
  _ReloadAnchor(this.candidates, this.oldIndex);

  /// Row keys with their global tops before the reload, best first.
  final List<(String, double)> candidates;

  /// Each old row's list index, the "Load earlier" header counted.
  final Map<String, int> oldIndex;
}

class _BodyLoading extends ConsumerWidget {
  const _BodyLoading({this.connectingAware = false});

  /// Names the link being waited on instead of a bare spinner, but only while
  /// it is actually coming up: a session that is merely resolving is not
  /// "connecting", and a machine that is offline or blocked is not either;
  /// those have their own surfaces.
  final bool connectingAware;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final phase = connectingAware ? ref.watch(focusedLinkPhaseProvider) : null;
    final label =
        phase == LinkPhase.connectingMachine ||
            phase == LinkPhase.startingProject
        ? ref.watch(focusedConnectingLabelProvider)
        : null;
    return Center(
      child: CarbonInlineLoading(
        status: CarbonInlineLoadingStatus.active,
        description: label,
      ),
    );
  }
}

class _LoadEarlierRow extends StatelessWidget {
  const _LoadEarlierRow({
    required this.loading,
    required this.failed,
    required this.onLoad,
  });

  final bool loading;
  final bool failed;
  final VoidCallback onLoad;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final Widget child;
    if (loading) {
      child = const CarbonInlineLoading(
        status: CarbonInlineLoadingStatus.active,
        description: 'Loading earlier messages…',
      );
    } else if (failed) {
      child = Column(
        mainAxisSize: MainAxisSize.min,
        spacing: CarbonSpacing.spacing03,
        children: [
          Text(
            "Couldn't load earlier messages",
            style: t.typography.helper.copyWith(color: t.colors.textHelper),
          ),
          CarbonButton(
            label: 'Retry',
            kind: CarbonButtonKind.ghost,
            size: CarbonButtonSize.small,
            onPressed: onLoad,
          ),
        ],
      );
    } else {
      child = CarbonButton(
        label: 'Load earlier messages',
        kind: CarbonButtonKind.ghost,
        size: CarbonButtonSize.small,
        onPressed: onLoad,
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing03),
      child: Center(child: child),
    );
  }
}

class _HydrationRetryRow extends StatelessWidget {
  final VoidCallback onRetry;

  const _HydrationRetryRow({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: CarbonSpacing.spacing03,
        children: [
          Text(
            "Couldn't load earlier messages",
            style: t.typography.helper.copyWith(color: t.colors.textHelper),
          ),
          CarbonButton(
            label: 'Retry',
            kind: CarbonButtonKind.ghost,
            size: CarbonButtonSize.small,
            onPressed: onRetry,
          ),
        ],
      ),
    );
  }
}

/// Jump back to the live end of the transcript. Desktop keeps the labelled
/// pill; touch shrinks it to a 44pt square so it covers as little text as
/// possible, with a square dot standing in for "new messages".
class _JumpToLatest extends StatelessWidget {
  const _JumpToLatest({
    required this.newMessages,
    required this.gutter,
    required this.onPressed,
  });

  final bool newMessages;

  /// Space between the list's edge and the reading column.
  final double gutter;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    if (!theme.isTouch) {
      return Positioned(
        bottom: CarbonSpacing.spacing03,
        left: 0,
        right: 0,
        child: Center(
          // A tertiary button has no fill of its own, and this one floats
          // over the text.
          child: ColoredBox(
            color: theme.colors.background,
            child: CarbonButton(
              label: newMessages
                  ? 'New messages · Jump to latest'
                  : 'Jump to latest',
              kind: CarbonButtonKind.tertiary,
              size: CarbonButtonSize.small,
              icon: const CarbonIcon(CarbonIcons.arrowDown),
              onPressed: onPressed,
            ),
          ),
        ),
      );
    }
    return PositionedDirectional(
      end: gutter + _kTouchListInset + CarbonSpacing.spacing03,
      bottom: CarbonSpacing.spacing03,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // The tile supplies its own fill so the ghost glyph stays legible
          // over the text scrolling beneath it.
          ColoredBox(
            color: theme.colors.layer01,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: Border.all(color: theme.colors.borderSubtle01),
              ),
              child: CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.arrowDown),
                semanticLabel: newMessages
                    ? 'Jump to latest, new messages'
                    : 'Jump to latest',
                kind: CarbonButtonKind.ghost,
                size: CarbonButtonSize.small,
                onPressed: onPressed,
              ),
            ),
          ),
          if (newMessages)
            PositionedDirectional(
              top: 0,
              end: 0,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: SizedBox.square(
                    dimension: CarbonSpacing.spacing03,
                    child: ColoredBox(color: theme.colors.backgroundBrand),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Update notice above the composer. Renders one of three mutually-exclusive
/// states (precedence updating > result > available):
///   - updating: in-flight `agent:update`, not dismissible;
///   - result: the outcome, a success confirmation or a failure with Retry;
///   - available: advisory "newer CLI available" with an Update action that
///     opens the confirm.
/// Closing dismisses the result or the advisory version (see
/// `_dismissedUpdateVersion`).
class _UpdateBanner extends StatelessWidget {
  const _UpdateBanner({
    required this.updating,
    required this.result,
    required this.available,
    required this.onUpdate,
    required this.onRetry,
    required this.onDismissResult,
    required this.onDismissAvailable,
  });

  final bool updating;
  final AgentUpdateResult? result;
  final AgentUpdateAvailable? available;

  /// Opens the confirm for [available]; null when there is nothing to offer.
  final VoidCallback? onUpdate;

  /// Re-runs the failed update; null when nothing names the agent it would
  /// update, which renders Retry disabled rather than guessing one.
  final VoidCallback? onRetry;
  final VoidCallback onDismissResult;

  /// Dismisses the [available] advisory; null when there is none.
  final VoidCallback? onDismissAvailable;

  @override
  Widget build(BuildContext context) {
    final child = _content();
    if (child == null) return const SizedBox.shrink();
    return Padding(
      // Matches the transcript rows' inset.
      padding: const EdgeInsets.symmetric(
        horizontal: CarbonSpacing.spacing03,
        vertical: CarbonSpacing.spacing02,
      ),
      child: child,
    );
  }

  Widget? _content() {
    if (updating) {
      return const CarbonInlineLoading(
        status: CarbonInlineLoadingStatus.active,
        description: 'Updating… pausing and restarting the session.',
      );
    }

    final res = result;
    if (res != null) {
      final ok = res.ok;
      final label = ok
          ? (res.installed != null
                ? '${res.tool} updated to ${res.installed}.'
                : '${res.tool} updated.')
          : '${res.tool} update failed.';
      return CarbonNotification(
        kind: ok
            ? CarbonNotificationKind.success
            : CarbonNotificationKind.error,
        title: label,
        action: ok
            ? null
            : CarbonNotificationAction(label: 'Retry', onPressed: onRetry),
        // Only a failure is worth interrupting for; a success is already
        // visible and may sit on screen across rebuilds.
        announce: !ok,
        onClose: onDismissResult,
      );
    }

    final info = available;
    if (info == null) return null;
    return CarbonNotification(
      kind: CarbonNotificationKind.info,
      title: '${info.tool} ${info.latest} is available',
      subtitle: 'You have ${info.installed}.',
      action: CarbonNotificationAction(label: 'Update', onPressed: onUpdate),
      announce: false,
      onClose: onDismissAvailable,
    );
  }
}
