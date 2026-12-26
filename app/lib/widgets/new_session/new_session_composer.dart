import 'dart:math' as math;

import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcException;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/widgets/ab_agent_mark.dart';
import '../../design/app_toast.dart';
import '../../launcher/host_control_client.dart' show HostControlException;
import '../../providers/agent_catalog.dart';
import '../../providers/agent_setup.dart';
import '../../providers/demo_mode.dart';
import '../../providers/machine_directory.dart';
import '../../providers/new_session_action.dart';
import '../../providers/new_session_attachments.dart';
import '../../providers/new_session_model_pick.dart';
import '../../providers/new_session_picker.dart';
import '../../providers/new_session_start.dart';
import '../../services/sessions_service.dart' show SessionOperationException;
import '../../utils/platform_utils.dart';
import '../../util/ab_log.dart';
import '../../util/detached.dart';
import '../ab_status_helpers.dart'
    show agentsCheckingCopy, agentsUnlistedCopy, sessionRefusalCopy;
import '../carbon_bottom_sheet.dart';
import '../carbon_confirm.dart';
import '../carbon_inline_confirm.dart';
import '../composer/carbon_composer_frame.dart';
import '../composer/carbon_prompt_parts.dart';
import '../composer/composer_summary.dart';
import '../pending_file.dart';
import '../transcript/composer_selectors.dart';
import 'attachment_chips.dart';
import 'composer_drop_zone.dart';
import 'new_session_agent_setup.dart';
import 'branch_menu.dart';
import 'branch_remote_advisory.dart';
import 'context_picker.dart';
import 'environment_menu.dart';
import 'picker_sources.dart';
import 'project_menu.dart';

typedef StartNewSessionCallback =
    Future<void> Function(ProviderContainer ref, {bool allowActiveSessions});

/// Whether the Start/Send affordance is enabled. Single source of truth for
/// both the reactive `canSend` (built from watched values in `build`) and the
/// on-demand `_canStart` recheck at submit time — one predicate so the two
/// read/watch call sites can't drift.
bool newSessionCanStart({
  required bool starting,
  required bool hasValidTarget,
  required bool isCustom,
  required String customCmd,
  bool isolated = false,
  bool isolationReady = false,
  bool agentMissing = false,
  bool hasTooLargeAttachment = false,
}) =>
    !starting &&
    !hasTooLargeAttachment &&
    hasValidTarget &&
    !agentMissing &&
    (!isCustom || customCmd.trim().isNotEmpty) &&
    (!isolated || isolationReady);

/// What to say when a start ended without producing a session.
///
/// A completed checkout is appended to every reason rather than replacing any
/// of them: it is a second fact about the same outcome, and the one the user
/// cannot see from the form they are looking at. Without it a Stop during the
/// checkout reads as "Start cancelled." over a working tree that has moved
/// under every session in the folder.
String _abortCopy(NewSessionStartAbort abort) {
  final switched = abort.branchSwitchedTo;
  final detail = abort.detail;
  return [
    _abortReasonCopy(abort),
    if (detail != null) detail.endsWith('.') ? detail : '$detail.',
    if (switched != null) 'The folder was already switched to "$switched".',
  ].where((part) => part.isNotEmpty).join(' ');
}

/// [NewSessionStartAbortReason.cancelled] is the user's own doing, so it reads
/// as a confirmation; the rest describe something that happened TO the start,
/// and each names what was and wasn't left behind on the machine.
///
/// An unanswered create is resent under the same id, so its copy says a retry
/// is safe instead of sending the user to check for a duplicate first. An
/// unanswered start is not an abort at all: its session exists, and it is
/// offered a same-id Retry on the app-wide toaster by `startNewSession`.
String _abortReasonCopy(NewSessionStartAbort abort) => switch (abort.reason) {
  NewSessionStartAbortReason.cancelled => 'Start cancelled.',
  NewSessionStartAbortReason.intentChanged =>
    'The setup changed while the session was starting, so nothing was '
        'created. Start again when the form says what you want.',
  NewSessionStartAbortReason.createRefused => 'Could not create the session.',
  NewSessionStartAbortReason.startRefused =>
    'The session was created but did not start.',
  NewSessionStartAbortReason.isolationUnavailable =>
    "This machine can't create sessions with their own worktree — check that its Antgrid is "
        'up to date.',
  NewSessionStartAbortReason.abandonedAfterCreate =>
    'You switched projects while the session was starting, so it was created '
        'but never launched.',
  NewSessionStartAbortReason.startedAfterSwitch =>
    'You switched projects while the session was starting. It launched — find '
        'it in the project you started it from.',
  NewSessionStartAbortReason.replyTimedOut when abort.createUnanswered =>
    "The machine didn't answer in time. If the desktop app restarted, check "
        "that project's sessions before retrying.",
  NewSessionStartAbortReason.replyTimedOut =>
    "The machine didn't answer in time. Check that project's sessions before "
        'starting another one.',
  NewSessionStartAbortReason.sessionDown when abort.createUnanswered =>
    'The connection to the machine dropped while starting. If the desktop '
        "app restarted, check that project's sessions before retrying.",
  NewSessionStartAbortReason.sessionDown =>
    'The connection to the machine dropped while starting. Check that '
        "project's sessions before starting another one.",
  NewSessionStartAbortReason.copyFailed =>
    "Couldn't copy the attached files, so the session wasn't started.",
  // The detail is the whole sentence: nothing left the device.
  NewSessionStartAbortReason.notSent => '',
};

/// Minimum row slack (hint intrinsic width + trailing gap, with margin)
/// before the Enter-to-start hint is worth rendering at all.
const double _enterHintMinWidth = 96;

/// The same floor for the phase status line, set lower because the two are not
/// worth the same: the hint restates a shortcut, while the phase copy is the
/// only account of a wait that can run 30s. An ellipsized stage name beats no
/// stage name, so this only has to leave room for the dot and a few characters.
const double _statusLineMinWidth = 44;

/// Row width below which the controls degrade: attach and the mode trigger drop
/// to their glyph, the desktop Enter hint goes, and the agent label ellipsizes
/// in the slack rather than dropping.
const double _composerRowRoomyMinWidth = 460;

/// Row width from which the send key carries its "Start" label. The label
/// needs a label's width more than the controls alone, so it has its own
/// threshold instead of raising [_composerRowRoomyMinWidth] for everything.
const double _composerRowLabelledSendMinWidth = 540;

/// Inset of the context and control rows. Ghost triggers carry their own
/// spacing05 padding, so their glyphs land on [_textInset].
const double _rowInset = CarbonSpacing.spacing03;

/// Inset of the prompt and the branch advisory: the column the row triggers'
/// glyphs sit on.
const double _textInset = CarbonSpacing.spacing03 + CarbonSpacing.spacing05;

/// Lines the prompt grows to before it scrolls internally.
const int _promptMaxLines = 7;

/// Gap between a chip and the word beside it in the where line's sentence.
const double _whereWordGap = CarbonSpacing.spacing02;

/// Gaps the one-line where line seats around "on" and "from": two beside each.
const double _whereWordGapsWidth = _whereWordGap * 4;

/// Gap before the worktree toggle.
const double _whereToggleGap = CarbonSpacing.spacing03;

/// Where "from" starts on the folded line's second row, so it sits under the
/// project trigger's glyph rather than at the row's edge.
const double _whereFoldIndent = CarbonSpacing.spacing05;

/// The widest a ghost picker trigger grows, however long its label.
const double _whereTriggerMaxWidth = CarbonSpacing.spacing13 * 2;

/// What the where line decided: whether it folds at "from", whether the
/// worktree toggle keeps its word, and the width each picker is capped to.
class WhereLinePlan {
  const WhereLinePlan({
    required this.folded,
    required this.showWord,
    required this.capP,
    required this.capM,
    required this.capB,
  });

  final bool folded;
  final bool showWord;
  final double capP;
  final double capM;
  final double capB;
}

/// Shrinks [caps] in order, each no lower than its floor, until they fit
/// [budget]. A budget below the floors squeezes them again, in the same order,
/// down to [hardFloor] so the row never overflows; the pickers shed to their
/// glyph there.
List<double> _shrinkInOrder(
  double budget,
  List<double> caps,
  List<double> floors,
  double hardFloor,
) {
  final out = [...caps];
  for (final lowest in [floors, List.filled(caps.length, hardFloor)]) {
    var excess = out.fold<double>(0, (a, b) => a + b) - budget;
    for (var i = 0; i < out.length && excess > 0; i++) {
      final give = math.min(excess, out[i] - math.min(out[i], lowest[i]));
      if (give > 0) {
        out[i] -= give;
        excess -= give;
      }
    }
  }
  return out;
}

/// Decides the where line's shape from widths alone.
///
/// Folding depends on [row] and the floors only, never on the labels, so the
/// composer's height cannot jump while a branch loads or a name changes. When
/// space is short the machine name shrinks first, then the branch, then the
/// project, and the toggle's word goes before any name does. The project keeps
/// its name longest because it is what the session is about.
///
/// [words] is "on" and "from" with their gaps and [gap] the one before the
/// toggle; [onWidth] is "on" with its two gaps and [fromPrefix] the folded
/// second row's indent, "from" and the gap after it. [box] is the toggle
/// without its word, [fullMin] the narrowest labelled trigger and [nameFloor]
/// the narrowest a project or branch is squeezed to. Every cap is at least
/// [fullMin] so a short name never trips a picker's glyph shed, except when
/// the row cannot hold even the floors: then they give way down to [box].
///
/// [projectValid] decides folding; [targetPresent] says the branch and toggle
/// are drawn at all, which they are for any chosen target, valid or stale.
@visibleForTesting
WhereLinePlan planWhereLine({
  required double row,
  required double words,
  required double gap,
  required double box,
  required double isoWord,
  required double fullMin,
  required double nameFloor,
  required double natP,
  required double natM,
  required double natB,
  required double onWidth,
  required double fromPrefix,
  required bool projectValid,
  bool? targetPresent,
}) {
  final present = targetPresent ?? projectValid;
  final p0 = math.max(natP, fullMin);
  final m0 = math.max(natM, fullMin);
  // The branch and toggle are absent until a project is chosen.
  final b0 = present ? math.max(natB, fullMin) : 0.0;
  // With no target the line is the folded first row's two pickers, so the
  // project may give way as far as there, before the machine sheds its name.
  final floorP = present
      ? math.max(fullMin, math.min(natP, nameFloor))
      : fullMin;
  final floorB = present ? math.max(fullMin, math.min(natB, nameFloor)) : 0.0;
  final floorM = fullMin;

  final folded =
      projectValid && row < words + gap + box + fullMin + 2 * nameFloor;

  if (folded) {
    // The first row holds only two pickers, so both may squeeze to the
    // narrowest labelled trigger rather than stop at the unfolded floors.
    final line1 = _shrinkInOrder(row - onWidth, [m0, p0], [fullMin, fullMin], box);
    final showWord = b0 + fromPrefix + gap + isoWord <= row;
    final toggle = showWord ? isoWord : box;
    // Below the narrowest labelled trigger the branch sheds to its glyph,
    // as the unfolded caps do, rather than overflow the row.
    final roomB = row - fromPrefix - gap - toggle;
    final capB = roomB >= fullMin ? math.min(b0, roomB) : box;
    return WhereLinePlan(
      folded: true,
      showWord: showWord,
      capP: line1[1],
      capM: line1[0],
      capB: capB,
    );
  }

  final showWord = present && p0 + m0 + b0 + words + gap + isoWord <= row;
  final toggle = !present ? 0.0 : (showWord ? isoWord : box);
  // "from" and the toggle's gap are drawn only beside a branch.
  final room = present ? row - words - gap - toggle : row - onWidth;
  final caps = _shrinkInOrder(
    room,
    [m0, b0, p0],
    [floorM, floorB, floorP],
    box,
  );
  return WhereLinePlan(
    folded: false,
    showWord: showWord,
    capP: caps[2],
    capM: caps[0],
    capB: caps[1],
  );
}

/// Share of the toolbar the trailing slot (hint or phase line) may claim.
const double _trailingSlotShare = 0.4;

/// Prompt placeholder. The paste/drop sentence is appended only where the
/// composer actually accepts those gestures.
const String _promptPlaceholder = 'Describe a task or ask a question (optional)';
const String _promptPlaceholderWithFiles =
    '$_promptPlaceholder. Paste or drop files to attach them.';

/// The phone's placeholder, short enough for one line. It drops the
/// "(optional)" because Start is live without a prompt, which already says so.
const String _compactPromptPlaceholder = 'Describe a task';

/// Gap between the prompt text and the chips under it.
const double _attachmentsGap = CarbonSpacing.spacing03;

/// The New Session composer.
///
/// Assembles the where line ([ProjectChip], [EnvironmentChip], [BranchChip],
/// worktree toggle), a multiline prompt, and the toolbar (attach, agent, mode,
/// Session settings, send button). Also owns the form listeners (target -> seed agent,
/// agent -> mode default, detection -> installed-agent snap) and the submit
/// handler.
class NewSessionComposer extends ConsumerStatefulWidget {
  const NewSessionComposer({
    super.key,
    required this.onOpenFolder,
    this.submit = startNewSession,
    this.pickFiles,
    this.readClipboardFiles,
    this.compact = false,
  });

  final VoidCallback onOpenFolder;

  /// Phone layout: the prompt leads and every other choice collapses into one
  /// summary line that opens a sheet, because the where line and the toolbar
  /// together would otherwise bury the prompt under pickers on a narrow screen.
  final bool compact;

  /// Injectable seams for the native file dialog and the system clipboard;
  /// production callers leave them null.
  final Future<List<PendingFile>> Function()? pickFiles;
  final Future<List<PendingFile>> Function()? readClipboardFiles;

  /// Injectable seam for tests; production callers never pass this — it
  /// defaults to the real [startNewSession].
  final StartNewSessionCallback submit;

  @override
  ConsumerState<NewSessionComposer> createState() => _NewSessionComposerState();
}

class _NewSessionComposerState extends ConsumerState<NewSessionComposer> {
  late final TextEditingController _prompt;
  late final FocusNode _promptFocus;
  bool _promptFocused = false;
  bool _restorePromptFocus = false;
  // Scope node of the Start/Stop slot; it never takes focus itself.
  final FocusNode _sendSlotFocus = FocusNode(debugLabel: 'new-session-send');
  ({bool stop, bool labelled})? _sendSwap;
  late final _FilePasteAction _pasteAction;

  @override
  void initState() {
    super.initState();
    _pasteAction = _FilePasteAction(
      attachEnabled: () => _desktopAttachEnabled,
      read: _readClipboardFiles,
      onFiles: _addFiles,
      isMounted: () => mounted,
    );
    _prompt = TextEditingController(text: ref.read(newSessionPromptProvider));
    _promptFocus = FocusNode();
    // Intercepts Enter/Shift+Enter before the field's own key handling —
    // same pattern as the transcript's RichComposer.
    _promptFocus.onKeyEvent = _onPromptKeyEvent;
    _promptFocus.addListener(_onPromptFocusChanged);
    // Establish the initial mode for whatever agent the form already carries
    // (e.g. re-entering New Session with a seeded agent), mirroring the
    // per-change default applied in the agent listener below. Deferred a
    // frame: Riverpod disallows writing a provider mid-build, which
    // initState counts as. Ported from `_SessionConfigState.initState`.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _applyModeDefault(ref.read(newSessionAgentProvider));
    });
  }

  @override
  void dispose() {
    _promptFocus.onKeyEvent = null;
    _promptFocus.removeListener(_onPromptFocusChanged);
    _promptFocus.dispose();
    _sendSlotFocus.dispose();
    _prompt.dispose();
    super.dispose();
  }

  void _onPromptFocusChanged() {
    if (_promptFocus.hasFocus == _promptFocused) return;
    setState(() => _promptFocused = _promptFocus.hasFocus);
  }

  /// Point an untouched agent pick at a tool the target actually has
  /// installed. Custom and user-touched picks are left alone
  /// ([firstInstalledAgent] keeps them).
  ///
  /// Never while a start is on the wire: `startNewSession` reads the agent
  /// AFTER its awaits, so a detection landing mid-start would relabel a chip
  /// the user was told is locked and launch a tool the status line never
  /// named. The in-flight listener re-runs this once the start ends, because
  /// the suppressed detection is dropped rather than queued.
  void _snapToInstalledAgent() {
    if (ref.read(newSessionStartInFlightProvider)) return;
    if (ref.read(newSessionAgentTouchedProvider)) return;
    final detected = ref.read(newSessionDetectedToolsProvider).value;
    if (detected == null || detected.isEmpty) return;
    final current = ref.read(newSessionAgentProvider);
    ref
        .read(newSessionAgentProvider.notifier)
        .set(firstInstalledAgent(detected, current));
  }

  /// Terminal is the default for EVERY agent — the mode all of them can run,
  /// and the one chat (still alpha) has to be chosen over deliberately. A
  /// chat-capable agent no longer opts the session into chat behind the user.
  ///
  /// A pick already made survives an agent change unless the new agent can't
  /// do chat, in which case it is forced back to Terminal.
  void _applyModeDefault(NewSessionAgent agent) {
    final key = newSessionAgentToolKey(agent);
    final supports = agentSupportsChatResolved(
      agent,
      wireChatCapable: ref.read(newSessionChatCapableToolsProvider).value,
      descriptor: key == null ? null : ref.read(agentCatalogProvider)[key],
    );
    if (supports == true) return;
    ref.read(newSessionModeProvider.notifier).set('terminal');
  }

  /// Drop and paste are desktop gestures; a phone attaches from the picker.
  /// All three are off in the demo, which has no bridge to copy to and must not
  /// read the user's clipboard on its behalf.
  bool get _desktopAttachEnabled =>
      !ref.read(demoModeProvider) && !isMobilePlatform;

  Future<List<PendingFile>> _readClipboardFiles() =>
      widget.readClipboardFiles?.call() ??
      readClipboardPendingFiles(
        maxFiles: _attachRoom() + 1,
        onError: (message) {
          if (mounted) showAppToast(context, message, kind: ToastKind.warning);
        },
      );

  /// How many more files the draft takes. Pick, paste and drop each read one
  /// past it, so an oversized selection still trips the cap toast without
  /// every extra file being read into memory first.
  int _attachRoom() =>
      kMaxNewSessionAttachments - ref.read(newSessionAttachmentsProvider).length;

  void _pickFiles() {
    detached('new-session', 'attach files', () async {
      final room = _attachRoom();
      final files = await (widget.pickFiles ??
          () => pickPendingFiles(maxFiles: room + 1))();
      if (!mounted) return;
      _addFiles(files);
    });
  }

  void _addFiles(List<PendingFile> files) {
    if (ref.read(newSessionStartInFlightProvider)) return;
    final attachments = ref.read(newSessionAttachmentsProvider.notifier);
    for (final f in files) {
      if (!attachments.add(f.name, f.size, f.bytes, f.mimeType)) {
        showAppToast(context, kAttachmentCapMessage, kind: ToastKind.warning);
        return;
      }
    }
  }

  /// Enter submits; Shift+Enter inserts a newline at the caret. Esc is left
  /// untouched here so it keeps bubbling to whatever ancestor
  /// `CallbackShortcuts` binds the canvas-leave shortcut, even while the
  /// field is focused and empty.
  ///
  /// The newline is inserted manually rather than left to fall through to
  /// the field's default key handling: a hardware Enter's default multiline
  /// behavior depends on platform-specific text-editing shortcuts that this
  /// composer shouldn't have to depend on.
  KeyEventResult _onPromptKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    // Swallowed, not ignored, while a start runs: the field is read-only by
    // then, but this handler writes the controller directly, so read-only
    // alone would still let Shift+Enter edit a prompt already on the wire.
    if (ref.read(newSessionStartInFlightProvider)) {
      return KeyEventResult.handled;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      _insertPromptNewline();
      return KeyEventResult.handled;
    }
    _submit();
    return KeyEventResult.handled;
  }

  void _insertPromptNewline() {
    final value = _prompt.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final newText = value.text.replaceRange(
      selection.start,
      selection.end,
      '\n',
    );
    _prompt.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: selection.start + 1),
    );
    ref.read(newSessionPromptProvider.notifier).set(newText);
  }

  /// On-demand recheck at submit time (ref.read-based). Shares
  /// [newSessionCanStart] with the reactive `canSend` in `build` so the two
  /// can't diverge.
  bool get _canStart => newSessionCanStart(
    starting: ref.read(newSessionStartInFlightProvider),
    hasValidTarget: ref.read(newSessionHasValidTargetProvider),
    isCustom: ref.read(newSessionAgentProvider) == const CustomAgent(),
    customCmd: ref.read(newSessionCustomCmdProvider),
    isolated: ref.read(newSessionIsolatedProvider),
    isolationReady: ref.read(newSessionIsolationReadyProvider),
    agentMissing:
        ref.read(newSessionNeedsAgentSetupProvider) ||
        ref.read(newSessionRemoteWaitingProvider),
    hasTooLargeAttachment:
        ref.read(newSessionAttachmentTooLargeProvider) != null,
  );

  /// The reason [_reportAbort] last consumed. The abort reason is consume-once
  /// and the listener below can take it while `_submit` is still unwinding, so
  /// the arms that have to know whether the user pressed Stop cannot ask the
  /// provider alone.
  NewSessionStartAbort? _reportedAbort;

  /// Whether this start ended because the user asked it to. Both sources are
  /// consulted because either one may hold the answer depending on whether the
  /// listener has run yet.
  bool get _endedByCancel =>
      _reportedAbort?.reason == NewSessionStartAbortReason.cancelled ||
      ref.read(newSessionStartAbortProvider)?.reason ==
          NewSessionStartAbortReason.cancelled;

  /// Ported verbatim from `_SessionFooterState.build`'s Start button `onTap`.
  Future<void> _submit() async {
    if (!_canStart) return;
    _reportedAbort = null;
    try {
      var allowActiveSessions = false;
      while (true) {
        try {
          await widget.submit(
            ref.container,
            allowActiveSessions: allowActiveSessions,
          );
          break;
        } on ActiveSessionsBranchSwitchException catch (e) {
          if (allowActiveSessions) {
            rethrow;
          }
          // Mounted FIRST: `_endedByCancel` reads `ref`, and a WidgetRef read
          // on a State that a mid-start resize already disposed throws out of a
          // fire-and-forget `_submit()` with nowhere to land.
          if (!mounted) return;
          // A Stop press the throw outran already ended this start. Asking the
          // user to confirm a working-tree switch they just cancelled would act
          // on the opposite of what they last said.
          if (_endedByCancel) return;
          final confirm = await showCarbonConfirm(
            context,
            title: 'Switch branch and start',
            body:
                'One or more sessions in this folder are working or need you. Switching to "${e.branch}" changes the working tree for all of them.',
            confirmLabel: 'Switch and start',
          );
          if (!confirm || !mounted) return;

          final target = ref.read(selectedTargetProjectProvider);
          final selection = ref.read(newSessionBranchSelectionProvider);
          if (target == null ||
              target.id != e.targetId ||
              selection == null ||
              selection.targetId != e.targetId ||
              selection.branch != e.branch) {
            return;
          }
          allowActiveSessions = true;
        }
      }
    } on SessionOperationException catch (e) {
      // The bridge's create/start refusal is already user-facing text and the
      // coded arms replace it where its wording names something the reader
      // can't act on; either beats the raw exception the generic arm prints.
      // No navigation — the user stays here with the form intact.
      if (mounted && !_endedByCancel) {
        showAppToast(
          context,
          sessionRefusalCopy(
            e.errorCode,
            e.message,
            'Could not start the session.',
          ),
          kind: ToastKind.error,
          duration: const Duration(seconds: 8),
        );
      }
    } on HostControlException catch (e) {
      // A local branch checkout's refusal (e.g. DIRTY_WORKTREE — uncommitted
      // changes the switch would overwrite) is already user-facing text from
      // the bridge, naming the files in the way; showing `e.toString()`
      // instead would print the exception's type and code as if they were
      // part of the sentence.
      if (mounted && !_endedByCancel) {
        showAppToast(
          context,
          sessionRefusalCopy(e.code, e.message, 'Could not switch branch.'),
          kind: ToastKind.error,
          duration: const Duration(seconds: 8),
        );
      }
    } on RpcException catch (e) {
      // Same refusal, over the remote control plane.
      if (mounted && !_endedByCancel) {
        showAppToast(
          context,
          sessionRefusalCopy(e.code, e.message, 'Could not switch branch.'),
          kind: ToastKind.error,
          duration: const Duration(seconds: 8),
        );
      }
    } catch (e, stack) {
      // A start the user stopped reports the cancel and nothing else: the
      // failure it raced is not an outcome they asked about.
      if (mounted && !_endedByCancel) {
        AbLog.error(
          'NewSessionComposer',
          'session start failed',
          fields: {'error': '$e', 'stack': '$stack'},
        );
        showAppToast(
          context,
          'Couldn’t start the session. Check the selected agent and try again.',
          kind: ToastKind.error,
          duration: const Duration(seconds: 8),
        );
      }
    } finally {
      // In a `finally` so the early returns above — an unconfirmed branch
      // switch, a form that drifted while the dialog was up — report like every
      // other end of a start rather than leaving the dot to just stop.
      _reportAbort();
    }
  }

  /// Say why a start ended without a session, exactly once.
  ///
  /// Driven from a listener as well as from `_submit`, because a start outlives
  /// the composer that began it: the New Session screen builds a different tree
  /// either side of the compact breakpoint, so the `_submit` continuation can
  /// resolve on a State that a resize already disposed. Whichever composer is
  /// mounted when the reason lands is the one that says it; `takeAbort`
  /// CONSUMES, so the other call is a no-op rather than a second snackbar.
  void _reportAbort() {
    // Mounted first: reading `ref` on a disposed State throws, and consuming
    // the reason there would swallow the only record of why the start ended.
    if (!mounted) return;
    final abort = ref
        .read(newSessionStartProgressProvider.notifier)
        .takeAbort();
    if (abort == null) return;
    _reportedAbort = abort;
    if (abort.createUnanswered) {
      _offerCreateRetry(abort);
      return;
    }
    showAppToast(
      context,
      _abortCopy(abort),
      kind: switch (abort.reason) {
        NewSessionStartAbortReason.cancelled =>
          abort.branchSwitchedTo == null ? ToastKind.info : ToastKind.warning,
        NewSessionStartAbortReason.startedAfterSwitch => ToastKind.info,
        _ => ToastKind.error,
      },
      // A cancel the user asked for is a confirmation, not something to read —
      // unless it also has to account for a checkout it could not take back.
      duration:
          abort.reason == NewSessionStartAbortReason.cancelled &&
              abort.branchSwitchedTo == null
          ? null
          : const Duration(seconds: 8),
    );
  }

  /// Retry sends the same draft again, which reuses the unanswered create's id
  /// (`newSessionUnknownCreateProvider`), so the bridge answers from the first
  /// attempt instead of making a second session.
  ///
  /// The toast can outlive this composer — a resize or a navigation rebuilds
  /// it — so a Retry pressed after that runs the start without it, and the
  /// composer then mounted reports how it ended.
  void _offerCreateRetry(NewSessionStartAbort abort) {
    final container = ref.container;
    final submit = widget.submit;
    AppToaster.maybeOf(context)?.show(
      AppToast(
        title: _abortCopy(abort),
        kind: ToastKind.error,
        actionLabel: 'Retry',
        onAction: () {
          if (mounted) {
            detached('NewSessionComposer', 'retry the unanswered create', _submit);
            return;
          }
          if (container.read(newSessionStartInFlightProvider)) return;
          detached(
            'NewSessionComposer',
            'retry the unanswered create',
            () => submit(container),
          );
        },
      ),
    );
  }


  @override
  Widget build(BuildContext context) {
    // Picking a project (local folder or remote) hands focus straight to the
    // prompt field so the next keystroke describes the task — the
    // composer's analogue of the old SessionConfig's name-field grab.
    ref.listen(selectedTargetProjectProvider, (previous, next) {
      if (previous?.id != next?.id) {
        ref.read(newSessionIsolatedProvider.notifier).set(false);
        ref.read(newSessionBranchSelectionProvider.notifier).set(null);
      }
      seedNewSessionAgentForTarget(ref.container, next);
      // Not on touch: focus raises the keyboard over the list being browsed,
      // and a tap on the field is what asks for it.
      if (next != null && !isMobilePlatform) _promptFocus.requestFocus();
    });
    ref.listen(newSessionAgentProvider, (_, next) => _applyModeDefault(next));
    ref.listen(newSessionBypassSupportProvider, (_, next) {
      if (next == null &&
          ref.read(newSessionApprovalPolicyProvider) == 'bypass') {
        ref.read(newSessionApprovalPolicyProvider.notifier).set('default');
      }
    });
    // Re-apply the mode default EXACTLY ONCE, when the wire chat-capability
    // future FIRST resolves (loading -> has-value). This closes a startup
    // race where initState's postFrameCallback (and a target switch's agent
    // seed) can run before this data lands, defaulting off the static
    // fallback list instead of the true advert.
    //
    // The guard is load-bearing: newSessionChatCapableToolsProvider re-emits
    // on EVERY control-plane push (controlPlaneStateProvider rebuilds a fresh
    // ControlPlaneState — no `==` — on each agent:projects/agent:tools, and
    // chatCapableSetOrNull allocates a new Set each time), so a project on
    // the machine starting/stopping or a heartbeat would re-fire this. Firing
    // on every emission would silently rewrite the mode back to the agent
    // default, discarding a user's manual toggle. The has-value transition
    // fires only at first resolution: on later re-runs the FutureProvider
    // retains its previous value (copyWithPrevious), so prev.hasValue stays
    // true and this body is skipped. A later agent change gets its own correct
    // default via the agent listener above (which reads the resolved value).
    ref.listen(newSessionChatCapableToolsProvider, (prev, next) {
      if (next.hasValue && !(prev?.hasValue ?? false)) {
        _applyModeDefault(ref.read(newSessionAgentProvider));
      }
    });
    // When detection resolves, snap the (untouched) default to an installed
    // tool so the default is actually runnable. Custom and user-touched
    // picks are left alone ([firstInstalledAgent] keeps them).
    ref.listen(newSessionDetectedToolsProvider, (_, _) {
      // Detection also arrives before a project exists. Defer the selection
      // until capability providers have finished the current notification.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _snapToInstalledAgent();
      });
    });
    ref.listen(newSessionNeedsAgentSetupProvider, (previous, next) {
      if (next) {
        _restorePromptFocus = _promptFocus.hasFocus;
        _promptFocus.unfocus();
      } else if (previous == true && _restorePromptFocus) {
        _restorePromptFocus = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !ref.read(newSessionNeedsAgentSetupProvider)) {
            _promptFocus.requestFocus();
          }
        });
      }
    });
    // Keep the controller in sync with external writes to the prompt
    // provider (e.g. resetNewSessionForm clearing it on exit). Guarded on
    // inequality so user typing — which writes the same value back via
    // onChanged — doesn't reset the cursor.
    ref.listen(newSessionPromptProvider, (_, next) {
      if (_prompt.text != next) _prompt.text = next;
    });
    // The reason lands while `startNewSession` is still unwinding, which is
    // before the `_submit` that began the start resumes — and that `_submit`
    // may belong to a composer a mid-start resize already disposed. Listening
    // here means whichever composer is mounted reports it.
    ref.listen(newSessionStartAbortProvider, (_, next) {
      if (next != null) _reportAbort();
    });
    // Flipping the prompt to readOnly closes the platform input connection on
    // a touch platform (EditableText._shouldCreateInputConnection), so the soft
    // keyboard collapses when the start begins and — because nothing dropped
    // focus — springs back up the moment the field is writable again, over a
    // form the user was not typing in and over the snackbar explaining why the
    // start ended. Dropping focus makes the close deliberate and one-way; the
    // user taps back in to retry. Desktop keeps focus, where Enter-to-start is
    // the retry.
    ref.listen(newSessionStartInFlightProvider, (previous, next) {
      if (next && previous != true && isMobilePlatform) _promptFocus.unfocus();
      // Re-run the snap the start suppressed. A detection that resolved
      // mid-start was dropped, not queued, and nothing re-delivers it: the
      // provider only re-emits on a control-plane push, which a start against a
      // LOCAL target never makes — so without this the form stays parked on an
      // agent the machine does not have.
      if (!next && previous == true) _snapToInstalledAgent();
    });

    final agent = ref.watch(newSessionAgentProvider);
    final customCmd = ref.watch(newSessionCustomCmdProvider);
    final hasValidTarget = ref.watch(newSessionHasValidTargetProvider);
    final isCustom = agent == const CustomAgent();
    // Derived bool, not the raw chat-capable future: that future re-emits a
    // fresh Set on every control-plane heartbeat, and watching it here would
    // rebuild the whole composer subtree each time. The provider only notifies
    // when the resolved value flips.
    final supportsChat = ref.watch(newSessionSupportsChatProvider);
    final isolated = ref.watch(newSessionIsolatedProvider);
    final isolationReady = ref.watch(newSessionIsolationReadyProvider);
    // The in-flight start, watched rather than held in this State: the New
    // Session screen builds a different tree either side of the compact
    // breakpoint, so a resize mid-start disposes this widget — and a local
    // flag would unlock the form while the start it was guarding ran on.
    final progress = ref.watch(newSessionStartProgressProvider);
    final starting = progress != null;
    final agentMissing = ref.watch(newSessionNeedsAgentSetupProvider);
    if (agentMissing) return const NewSessionAgentSetup();
    // A remote machine that has not reported its agents has nothing to start
    // yet; the status above the composer says why.
    final remoteWaiting = ref.watch(newSessionRemoteWaitingProvider);
    // Reactive form of `_canStart`, built from the values already watched
    // above so the button reacts to every one of them; both go through
    // [newSessionCanStart] so the watch and read paths stay in lockstep.
    final canSend = newSessionCanStart(
      starting: starting,
      hasValidTarget: hasValidTarget,
      isCustom: isCustom,
      customCmd: customCmd,
      isolated: isolated,
      isolationReady: isolationReady,
      agentMissing: agentMissing || remoteWaiting,
      hasTooLargeAttachment:
          ref.watch(newSessionAttachmentTooLargeProvider) != null,
    );

    final t = CarbonTheme.of(context);
    final c = t.colors;
    final target = ref.watch(selectedTargetProjectProvider);
    final projectLabel = projectChipLabel(hasValidTarget ? target?.name : null);
    final machineLabel = machineChipLabel(
      ref.watch(visiblePickerSourceProvider),
      ref.watch(machineDirectoryProvider),
    );
    final branchLabel = branchChipLabel(
      ref.watch(newSessionBranchCatalogProvider),
      ref.watch(newSessionEffectiveBranchProvider),
    );
    // One "armed instrument" surface: where line, prompt and controls share a
    // single frame around a chromeless editable.
    const gap = SizedBox(width: CarbonSpacing.spacing03);
    final demo = ref.watch(demoModeProvider);
    final attachments = ref.watch(newSessionAttachmentsProvider);
    final copyProgress = ref.watch(newSessionCopyProgressProvider);
    final tooLarge = ref.watch(newSessionAttachmentTooLargeProvider);
    final filesByGesture = !demo && !isMobilePlatform;
    final attachSlot = attachments.isEmpty
        ? const SizedBox.shrink(key: Key('new-session-attachments-slot'))
        : Padding(
            key: const Key('new-session-attachments-slot'),
            padding: const EdgeInsets.only(top: _attachmentsGap),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                AttachmentChips(
                  items: [
                    for (final a in attachments)
                      AttachmentChipData(
                        id: a.id,
                        name: a.fileName,
                        sizeLabel: attachmentSizeLabel(a.sizeBytes),
                        thumbnailBytes: _isImage(a) ? a.bytes : null,
                        error: a.tooLarge,
                        progress: copyProgress[a.id]?.fraction,
                      ),
                  ],
                  removable: !starting,
                  onRemove: (id) => ref
                      .read(newSessionAttachmentsProvider.notifier)
                      .remove(id),
                ),
                if (tooLarge != null)
                  Padding(
                    padding: const EdgeInsets.only(top: _attachmentsGap),
                    child: Text(
                      attachmentTooLargeMessage(tooLarge),
                      key: const Key('new-session-attachment-error'),
                      style: t.typography.helper.copyWith(color: c.textError),
                    ),
                  ),
              ],
            ),
          );

    // Where line: the session's target stated as a sentence. Every label
    // is data of unbounded width, so [planWhereLine] decides what gives:
    // the worktree toggle sheds its word, then the machine, branch and
    // project ellipsize in that order. When even their floors do not fit
    // the sentence folds at "from"; it folds on width alone so the
    // composer never changes height as labels load. Narrow windows fold too:
    // folded, each row seats only two pickers, so every label stays
    // readable where one line could only cut them to a letter.
    final whereLine = widget.compact
        ? const SizedBox.shrink()
        : DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: t.borderSubtle(1),
                  width: CarbonBorders.hairline,
                ),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(_rowInset),
              child: LayoutBuilder(
                builder: (context, rowConstraints) {
                  // Guards against Infinity - Infinity = NaN below: the only
                  // production ancestor bounds this row (see
                  // new_session_content.dart's ConstrainedBox), but an
                  // unbounded one must degrade to the narrowest state rather
                  // than poison every constraint downstream.
                  final row = rowConstraints.maxWidth.isFinite
                      ? rowConstraints.maxWidth
                      : 0.0;
                  final project = ProjectChip(
                    onOpenFolder: widget.onOpenFolder,
                    enabled: !starting,
                  );
                  final environment = EnvironmentChip(enabled: !starting);
                  final branch = BranchChip(enabled: !starting);
                  final isolation = _IsolationChip(enabled: !starting);
                  final wordStyle = t.typography.body.copyWith(
                    color: c.textSecondary,
                  );
                  final on = Text('on', maxLines: 1, style: wordStyle);
                  final from = Text('from', maxLines: 1, style: wordStyle);
                  const wordGap = SizedBox(width: _whereWordGap);
                  final wordWidth = _isolationWordWidth(context, t);
                  final boxWidth = contextPickerGlyphWidth(t);
                  final fullMin = contextPickerFullMinWidth(t);
                  final chrome = contextPickerWidth(t, 0);
                  double nat(String label) => math.min(
                    _whereTriggerMaxWidth,
                    chrome +
                        measureTextWidth(
                          context,
                          label,
                          t.typography.control,
                        ).ceilToDouble(),
                  );
                  final onWidth = measureTextWidth(context, 'on', wordStyle);
                  final fromWidth = measureTextWidth(context, 'from', wordStyle);
                  final plan = planWhereLine(
                    row: row,
                    words: onWidth + fromWidth + _whereWordGapsWidth,
                    gap: _whereToggleGap,
                    box: boxWidth,
                    isoWord: wordWidth,
                    fullMin: fullMin,
                    nameFloor: chrome + CarbonSpacing.spacing10,
                    natP: nat(projectLabel),
                    natM: nat(machineLabel),
                    natB: nat(branchLabel),
                    onWidth: onWidth + _whereWordGap * 2,
                    fromPrefix: _whereFoldIndent + fromWidth + _whereWordGap,
                    projectValid: hasValidTarget,
                    targetPresent: target != null,
                  );
                  Widget capped(double cap, Widget child) => ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: cap),
                    child: child,
                  );
                  final toggle = capped(
                    plan.showWord ? wordWidth : boxWidth,
                    isolation,
                  );
                  if (plan.folded) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            capped(plan.capP, project),
                            wordGap,
                            on,
                            wordGap,
                            capped(plan.capM, environment),
                          ],
                        ),
                        Row(
                          children: [
                            const SizedBox(width: _whereFoldIndent),
                            from,
                            wordGap,
                            capped(plan.capB, branch),
                            const Spacer(),
                            gap,
                            toggle,
                          ],
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      capped(plan.capP, project),
                      wordGap,
                      on,
                      wordGap,
                      capped(plan.capM, environment),
                      if (target != null) ...[
                        wordGap,
                        from,
                        wordGap,
                        capped(plan.capB, branch),
                        const Spacer(),
                        gap,
                        toggle,
                      ],
                    ],
                  );
                },
              ),
            ),
          );
    // Advisory about the branch the session starts from. It explains the
    // where line (or, compact, the summary), not the prompt; it is absent
    // (zero height) in every state but a stale base. Inset to the chips'
    // glyph column, as the prompt is. On a phone it heads the composer: the
    // prompt starts one line tall there, and a warning between it and the
    // summary reads as the field itself.
    final advisory = Padding(
      padding: const EdgeInsets.symmetric(horizontal: _textInset),
      child: widget.compact
          ? const BranchRemoteAdvisory(top: CarbonSpacing.spacing04)
          : const BranchRemoteAdvisory(),
    );
    final promptBlock = Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              _textInset,
              CarbonSpacing.spacing04,
              _textInset,
              0,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Overrides the field's own paste so a clipboard holding files
                // or an image attaches them; both the default shortcut and the
                // Windows key fix reach the field through this Actions entry.
                Actions(
                  actions: <Type, Action<Intent>>{
                    PasteTextIntent: _pasteAction,
                  },
                  child: CarbonTextInput(
                    key: const Key('new-session-prompt-field'),
                    bare: true,
                    variant: CarbonTextInputVariant.multiline,
                    controller: _prompt,
                    focusNode: _promptFocus,
                    semanticLabel: 'Task prompt',
                    enabled: !isCustom,
                    readOnly: starting,
                    // Grows, then scrolls internally so a long prompt cannot
                    // crowd out the region below the composer. The phone form
                    // starts at one line, as the chat composer does.
                    minLines: widget.compact ? 1 : 3,
                    maxLines: _promptMaxLines,
                    placeholder: isCustom
                        ? customCmd.trim().isEmpty
                              ? 'Starts a terminal session — set the command in '
                                    'Session settings'
                              : 'Starts a terminal session with your custom command'
                        : widget.compact
                        ? _compactPromptPlaceholder
                        : filesByGesture
                        ? _promptPlaceholderWithFiles
                        : _promptPlaceholder,
                    prefix: widget.compact
                        ? null
                        : CarbonPromptMarker(
                            focused: _promptFocused,
                            enabled: !isCustom,
                          ),
                    onChanged: (v) =>
                        ref.read(newSessionPromptProvider.notifier).set(v),
                  ),
                ),
                attachSlot,
              ],
            ),
          );
    final toolbar = DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: t.borderSubtle(1),
                  width: CarbonBorders.hairline,
                ),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(_rowInset),
              child: LayoutBuilder(
                builder: (context, rowConstraints) {
                  final width = rowConstraints.maxWidth.isFinite
                      ? rowConstraints.maxWidth
                      : 0.0;
                  // Tight rows (phones, narrow desktop panes) degrade before
                  // overflowing: attach and the mode trigger drop to their
                  // glyph, and the agent label ellipsizes in the slack.
                  final roomy = width >= _composerRowRoomyMinWidth;
                  final labelledSend = width >= _composerRowLabelledSendMinWidth;
                  // The Enter hint is desktop-only (a soft keyboard has no
                  // meaningful Enter-to-send) but the phase line is not: a
                  // cold remote start is a 30s wait, and a phone is where it
                  // is most often watched.
                  final showTrailingSlot =
                      starting || (roomy && !isMobilePlatform);
                  final glyph = contextPickerGlyphWidth(t);
                  final sendWidth = labelledSend
                      ? CarbonSpacing.spacing08 * 3
                      : t.minTarget;
                  // What the left cluster keeps no matter what the trailing
                  // slot wants: the agent trigger's floor, the glyph-sized
                  // mode trigger, the gear and the gaps between them. A
                  // locked agent selector has nothing left to say, so while
                  // starting it keeps no floor and the phase line, which a
                  // phone is where a cold start is most often watched on,
                  // takes its room.
                  // Attach leaves with the agent selector while a start runs:
                  // it is disabled then, and the phase line needs the room.
                  final showAttach = !demo && !starting;
                  final leftFloor =
                      (starting ? 0 : _agentTriggerFloor(t)) +
                      glyph +
                      t.minTarget +
                      (showAttach ? glyph + CarbonSpacing.spacing03 : 0) +
                      CarbonSpacing.spacing03 * 4;
                  final slotRoom = width - sendWidth - leftFloor;
                  final slotMax = math.min(slotRoom, width * _trailingSlotShare);
                  final slotVisible =
                      showTrailingSlot &&
                      slotMax >=
                          (starting ? _statusLineMinWidth : _enterHintMinWidth);
                  // Attach keeps its label only while half of the room the
                  // agent trigger shares with it holds the label, so it never
                  // squeezes the mode trigger or the phase line.
                  final attachLabelled =
                      showAttach &&
                      !isMobilePlatform &&
                      (width -
                                      sendWidth -
                                      leftFloor -
                                      (slotVisible ? slotMax : 0)) /
                                  2 +
                              glyph >=
                          _attachLabelledWidth(context, t);
                  final slot = KeyedSubtree(
                    key: const Key('new-session-trailing-slot'),
                    child: _SlotFade(
                      // Re-keyed on WHICH of the two the slot holds. The fade
                      // animates one child, so without this the swap and the
                      // visibility change land on the same frame and it is
                      // the newly substituted child that plays the other
                      // one's animation: a start ending with the prompt
                      // unfocused faded the Enter hint out, text the user
                      // never had. A new key mounts a fresh tween already
                      // settled at its target.
                      key: ValueKey(progress == null),
                      visible: starting || (_promptFocused && canSend),
                      child: progress == null
                          ? Text(
                              'Enter to start',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.typography.helper.copyWith(
                                color: c.textHelper,
                              ),
                            )
                          : _StatusLine(label: phaseLabel(progress)),
                    ),
                  );
                  return Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            if (showAttach) ...[
                              // Flexible only in its labelled form: a loose
                              // Flexible keeps its whole share even when the
                              // glyph uses a sliver of it, which would starve
                              // the agent trigger into scaling down.
                              if (attachLabelled)
                                Flexible(
                                  child: CarbonButton(
                                    key: const Key('new-session-attach-button'),
                                    label: 'Attach files',
                                    kind: CarbonButtonKind.ghost,
                                    leading: const CarbonIcon(
                                      CarbonIcons.attachment,
                                    ),
                                    onPressed: _pickFiles,
                                  ),
                                )
                              else
                                CarbonButton.iconOnly(
                                  key: const Key('new-session-attach-button'),
                                  icon: const CarbonIcon(
                                    CarbonIcons.attachment,
                                  ),
                                  semanticLabel: 'Attach files',
                                  onPressed: _pickFiles,
                                ),
                              gap,
                            ],
                            // Flexible so a long agent name ellipsizes instead
                            // of overflowing. It takes the whole remainder
                            // except while the model pickers show, which are
                            // the cluster's only other flexible child.
                            Flexible(
                              child: LayoutBuilder(
                                // A locked selector has nothing left to say,
                                // so it gives way to the phase line instead of
                                // holding a floor of its own.
                                builder: (context, slot) =>
                                    starting &&
                                        slot.maxWidth < _agentTriggerFloor(t)
                                    ? const SizedBox.shrink()
                                    : _AgentSelector(enabled: !starting),
                              ),
                            ),
                            gap,
                            _ModeSelector(
                              supportsChat: supportsChat,
                              enabled: !starting,
                              glyphOnly: !roomy,
                            ),
                            // Below roomy the row cannot seat a model name
                            // beside the agent's without cutting both to
                            // letters.
                            if (roomy)
                              _ModelPickers(
                                supportsChat: supportsChat,
                                enabled: !starting,
                              ),
                            gap,
                            CarbonButton.iconOnly(
                              key: const Key('new-session-gear-button'),
                              icon: const CarbonIcon(CarbonIcons.settings),
                              semanticLabel: 'Session settings',
                              onPressed: starting ? null : _openSessionSettings,
                            ),
                          ],
                        ),
                      ),
                      if (slotVisible)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                            end: CarbonSpacing.spacing04,
                          ),
                          // The phase line needs a bounded slot; the hint
                          // sizes to its text.
                          child: starting
                              ? SizedBox(
                                  width: slotMax - CarbonSpacing.spacing04,
                                  child: Align(
                                    alignment: AlignmentDirectional.centerEnd,
                                    child: slot,
                                  ),
                                )
                              : ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: slotMax - CarbonSpacing.spacing04,
                                  ),
                                  child: slot,
                                ),
                        ),
                      if (!slotVisible) gap,
                      _sendKey(
                        stop: progress != null && progress.isCancellable,
                        labelled: labelledSend,
                        starting: starting,
                        canSend: canSend,
                      ),
                    ],
                  );
                },
              ),
            ),
          );
    final compactRow = widget.compact
        ? _compactRow(
            progress: progress,
            starting: starting,
            canSend: canSend,
            demo: demo,
            projectLabel: projectLabel,
            machineLabel: machineLabel,
            branchLabel: target == null ? null : branchLabel,
            isolated: isolated && target != null,
            supportsChat: supportsChat,
          )
        : const SizedBox.shrink();

    return _AttachDropZone(
      enabled: !starting && filesByGesture,
      onFiles: _addFiles,
      child: CarbonComposerFrame(
        focusNode: _promptFocus,
        // The Custom agent's prompt cannot take input, so the frame offers none.
        enabled: !isCustom,
        quiet: widget.compact,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: widget.compact
              ? [advisory, promptBlock, compactRow]
              : [whereLine, advisory, promptBlock, toolbar],
        ),
      ),
    );
  }

  /// Stop is the same key in the same slot, so the send affordance keeps its
  /// test key across both; the outer key is what tells the two variants apart.
  Widget _sendKey({
    required bool stop,
    required bool labelled,
    required bool starting,
    required bool canSend,
  }) {
    final swap = (stop: stop, labelled: labelled);
    // A swap remounts the key, which drops the focus it held; build still
    // sees the old tree, so this is the one moment that knows whether focus
    // has to be handed to the new key.
    if (swap != _sendSwap) {
      final hadFocus = _sendSlotFocus.hasFocus;
      _sendSwap = swap;
      if (hadFocus) _restoreSendFocusAfterFrame();
    }
    return Focus(
      focusNode: _sendSlotFocus,
      canRequestFocus: false,
      skipTraversal: true,
      child: stop
          ? KeyedSubtree(
              key: const Key('new-session-stop-button'),
              child: CarbonComposerStopKey(
                buttonKey: const Key('new-session-send-button'),
                label: labelled ? 'Stop' : null,
                semanticLabel: 'Stop starting session',
                onPressed: () => ref
                    .read(newSessionStartProgressProvider.notifier)
                    .requestCancel(),
              ),
            )
          : CarbonComposerSendKey(
              buttonKey: const Key('new-session-send-button'),
              label: labelled ? 'Start' : null,
              semanticLabel: 'Start session',
              busy: starting,
              // Kept live while busy so the key keeps its primary fill —
              // working, not off; `busy` swallows the press.
              onPressed: canSend
                  ? _onSendPressed
                  : (starting ? _noop : null),
            ),
    );
  }

  /// The compact bottom row, laid out as the phone chat composer's is: attach,
  /// the summary (or, while a start runs, its phase line — a cold remote start
  /// is watched on a phone), and the key at the far edge.
  Widget _compactRow({
    required NewSessionStartProgress? progress,
    required bool starting,
    required bool canSend,
    required bool demo,
    required String projectLabel,
    required String machineLabel,
    required String? branchLabel,
    required bool isolated,
    required bool? supportsChat,
  }) {
    return Padding(
      padding: const EdgeInsets.all(_rowInset),
      child: Row(
        children: [
          if (!demo && !starting)
            CarbonButton.iconOnly(
              key: const Key('new-session-attach-button'),
              icon: const CarbonIcon(CarbonIcons.attachment),
              semanticLabel: 'Attach files',
              onPressed: _pickFiles,
            ),
          // No gap after attach: the summary's own padding spaces it, and a
          // phone row has no width to spare for the summary's text. The
          // summary hugs its text and ellipsizes only once the text outgrows
          // the whole row, leaving the rest of the row empty.
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: progress == null
                  ? _WhereSummaryButton(
                      projectLabel: projectLabel,
                      machineLabel: machineLabel,
                      branchLabel: branchLabel,
                      isolated: isolated,
                      supportsChat: supportsChat,
                      onPressed: _openSessionSheet,
                    )
                  : Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: CarbonSpacing.spacing03,
                      ),
                      child: _StatusLine(label: phaseLabel(progress)),
                    ),
            ),
          ),
          const SizedBox(width: CarbonSpacing.spacing03),
          _sendKey(
            stop: progress != null && progress.isCancellable,
            labelled: false,
            starting: starting,
            canSend: canSend,
          ),
        ],
      ),
    );
  }

  void _openSessionSheet() {
    detached('new-session', 'open session sheet', () async {
      await showCarbonModal<void>(
        context,
        presentation: const CarbonBottomSheetPresentation(),
        builder: (_) => _SessionSheet(
          onOpenFolder: widget.onOpenFolder,
          // The sheet's own context is gone once it pops, so the settings
          // modal opens from the composer's.
          onOpenSettings: () {
            if (mounted) _openSessionSettings();
          },
        ),
      );
    });
  }

  void _restoreSendFocusAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _sendSlotFocus.hasFocus) return;
      for (final node in _sendSlotFocus.traversalDescendants) {
        if (node.canRequestFocus) {
          node.requestFocus();
          return;
        }
      }
    });
  }

  void _onSendPressed() {
    detached('new-session', 'start session', _submit);
  }

  void _openSessionSettings() {
    detached('new-session', 'open session settings', () async {
      await showCarbonModal<void>(
        context,
        builder: (_) => const _SessionSettingsModal(),
      );
    });
  }
}

void _noop() {}

/// The compact composer's one line for every choice but the prompt. It is a
/// button, not text with pickers in it, so a phone gets one full-height target
/// where the where line would have seated six small ones.
///
/// It names only what tells sessions apart at a glance (project, branch,
/// agent) on a single line; the sheet it opens, and its semantics label,
/// carry the rest.
///
/// It reads the agent and mode providers itself so the control plane's
/// heartbeat-driven tool adverts rebuild this button and not the composer.
class _WhereSummaryButton extends ConsumerWidget {
  const _WhereSummaryButton({
    required this.projectLabel,
    required this.machineLabel,
    required this.branchLabel,
    required this.isolated,
    required this.supportsChat,
    required this.onPressed,
  });

  final String projectLabel;
  final String machineLabel;
  final String? branchLabel;
  final bool isolated;
  final bool? supportsChat;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final agentLabel = newSessionAgentLabel(
      ref.watch(newSessionAgentProvider),
      ref.watch(newSessionDetectedToolsProvider).value,
      ref.watch(agentCatalogProvider),
    );
    // Same rule as [_ModeSelector]: the mode on show is Terminal whenever chat
    // is not known to be supported, whatever the provider still carries.
    final chat =
        supportsChat == true && ref.watch(newSessionModeProvider) == 'chat';
    final details = [
      ?branchLabel,
      if (isolated) 'Own worktree',
      agentLabel,
      chat ? 'Chat' : 'Terminal',
    ].join(' · ');
    return ComposerSummaryButton(
      key: const Key('new-session-where-summary'),
      onPressed: onPressed,
      requestFocusOnTap: true,
      label: 'Session target: $projectLabel on $machineLabel, $details',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CarbonIcon(CarbonIcons.folder, color: t.colors.iconSecondary),
          const SizedBox(width: CarbonSpacing.spacing02),
          Flexible(
            child: Text(
              [projectLabel, ?branchLabel, agentLabel].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ComposerSummaryButton.textStyle(t),
            ),
          ),
        ],
      ),
    );
  }
}

/// The compact composer's sheet: every choice the summary line stands for,
/// each as the same trigger the desktop where line and toolbar use, so their
/// menus, keys and frozen states stay one implementation.
class _SessionSheet extends ConsumerWidget {
  const _SessionSheet({
    required this.onOpenFolder,
    required this.onOpenSettings,
  });

  final VoidCallback onOpenFolder;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final hasTarget = ref.watch(selectedTargetProjectProvider) != null;
    final labelWidth = composerSheetLabelWidth(context, _sheetLabels);
    Widget row(String label, Widget trigger) => ComposerSheetRow(
      label: label,
      labelWidth: labelWidth,
      trigger: trigger,
    );
    return CarbonModal.informational(
      title: 'New session',
      size: CarbonModalSize.lg,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row('Project', ProjectChip(onOpenFolder: onOpenFolder)),
          row('Machine', const EnvironmentChip()),
          if (hasTarget) ...[
            row('Branch', const BranchChip()),
            // The row label already says it; the chip keeps only its box so the
            // words are not printed twice.
            row(
              'Own worktree',
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: contextPickerGlyphWidth(t),
                ),
                child: const _IsolationChip(),
              ),
            ),
          ],
          row('Agent', const _AgentSelector()),
          row(
            'Mode',
            _ModeSelector(supportsChat: ref.watch(newSessionSupportsChatProvider)),
          ),
          for (final (label, trigger) in _modelPickers(
            ref,
            supportsChat: ref.watch(newSessionSupportsChatProvider),
            enabled: true,
            preferAbove: false,
          ))
            row(label, trigger),
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: t.minTarget),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              // A link, not a ghost button: its text sits flush under the
              // left-aligned row labels instead of inside button padding.
              child: CarbonLink(
                key: const Key('new-session-sheet-settings'),
                label: 'Session settings…',
                button: true,
                icon: const CarbonIcon(CarbonIcons.settings),
                onPressed: () {
                  Navigator.of(context).pop();
                  onOpenSettings();
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const _sheetLabels = [
  'Project',
  'Machine',
  'Branch',
  'Own worktree',
  'Agent',
  'Mode',
  'Model',
  'Effort',
];

/// The chat session's model and effort triggers, or none outside chat mode or
/// before this machine's agent has listed its models.
List<(String, Widget)> _modelPickers(
  WidgetRef ref, {
  required bool? supportsChat,
  required bool enabled,
  required bool preferAbove,
}) {
  final chat =
      supportsChat == true && ref.watch(newSessionModeProvider) == 'chat';
  final caps = chat ? ref.watch(newSessionModelCapabilitiesProvider) : null;
  if (caps == null) return const [];
  return composerSettingPickers(
    caps,
    (key, value) => setNewSessionModelPick(ref, key, value),
    preferAbove: preferAbove,
    enabled: enabled,
  );
}

/// The toolbar's form of [_modelPickers]. Its own widget so a catalog or
/// draft change rebuilds these triggers and not the composer.
///
/// Must sit directly in the toolbar row: it supplies its own [Flexible] only
/// when it has triggers, because a Flexible around nothing still holds a share
/// of the row and would cap the agent selector at half the remainder.
class _ModelPickers extends ConsumerWidget {
  const _ModelPickers({required this.supportsChat, required this.enabled});

  final bool? supportsChat;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pickers = _modelPickers(
      ref,
      supportsChat: supportsChat,
      enabled: enabled,
      preferAbove: true,
    );
    if (pickers.isEmpty) return const SizedBox.shrink();
    return Flexible(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (_, trigger) in pickers) ...[
            const SizedBox(width: CarbonSpacing.spacing03),
            Flexible(child: trigger),
          ],
        ],
      ),
    );
  }
}

bool _isImage(NewSessionAttachment a) {
  final mime = a.mimeType;
  if (mime != null) return mime.startsWith('image/');
  final dot = a.fileName.lastIndexOf('.');
  if (dot < 0) return false;
  return const {
    'png',
    'jpg',
    'jpeg',
    'gif',
    'webp',
    'bmp',
  }.contains(a.fileName.substring(dot + 1).toLowerCase());
}

/// Wraps the composer in its drop target. Reads the project and machine here,
/// not in the composer, so the heartbeat-driven machine directory never
/// rebuilds the whole composer for a sentence only a drag ever shows.
class _AttachDropZone extends ConsumerWidget {
  const _AttachDropZone({
    required this.enabled,
    required this.onFiles,
    required this.child,
  });

  final bool enabled;
  final ValueChanged<List<PendingFile>> onFiles;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final target = ref.watch(selectedTargetProjectProvider);
    final source = ref.watch(visiblePickerSourceProvider);
    final directory = ref.watch(machineDirectoryProvider);
    final machine = source == null || source.isLocal
        ? directory.firstWhereOrNull((m) => m.isLocal)?.name ?? 'This machine'
        : directory.firstWhereOrNull((m) => m.id == source.machineUuid)?.name ??
              source.label;
    return ComposerDropZone(
      enabled: enabled,
      hint: target == null
          ? 'Copied when the session starts'
          : 'Copied to ${target.name} on $machine when the session starts',
      onFiles: onFiles,
      maxFiles: () =>
          kMaxNewSessionAttachments -
          ref.read(newSessionAttachmentsProvider).length +
          1,
      child: child,
    );
  }
}

/// Paste that attaches files or an image from the clipboard and otherwise
/// defers to the field's own text paste, keeping its undo and formatters.
class _FilePasteAction extends Action<PasteTextIntent> {
  _FilePasteAction({
    required this.attachEnabled,
    required this.read,
    required this.onFiles,
    required this.isMounted,
  });

  final bool Function() attachEnabled;
  final Future<List<PendingFile>> Function() read;
  final ValueChanged<List<PendingFile>> onFiles;
  final bool Function() isMounted;

  // Mirrors the field's own paste enablement: an overridable action takes its
  // enabled flag from the nearest override, so reporting disabled here would
  // disable text paste too.
  @override
  bool isEnabled(PasteTextIntent intent) =>
      callingAction?.isEnabled(intent) ?? true;

  @override
  Object? invoke(PasteTextIntent intent) {
    if (!attachEnabled()) return callingAction?.invoke(intent);
    // Captured now: the dispatcher clears callingAction when invoke returns,
    // and the clipboard read finishes later.
    final fallback = callingAction;
    detached('new-session', 'paste', () async {
      final files = await read();
      if (!isMounted()) return;
      if (files.isNotEmpty) {
        onFiles(files);
      } else {
        fallback?.invoke(intent);
      }
    });
    return null;
  }
}

/// The phase of a running start: a spinner and one ellipsized line, announced
/// as it changes.
class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Semantics(
      liveRegion: true,
      child: Row(
        key: const Key('new-session-status-line'),
        mainAxisSize: MainAxisSize.min,
        children: [
          CarbonSpinner(color: t.colors.iconSecondary),
          const SizedBox(width: CarbonSpacing.spacing03),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: t.typography.helper.copyWith(
                color: t.colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fades [child] in and out while keeping it laid out. Plain [Opacity] driven
/// by a tween composites only while the fade runs, where `AnimatedOpacity`
/// would keep a layer alive at rest.
class _SlotFade extends StatelessWidget {
  const _SlotFade({super.key, required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      // No `begin`: TweenAnimationBuilder seeds it from `end` on the first
      // build, so the widget mounts already settled instead of fading in.
      tween: Tween<double>(end: visible ? 1 : 0),
      duration: CarbonMotion.resolve(context, CarbonMotion.fast02),
      curve: CarbonMotion.standard,
      child: child,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
    );
  }
}

const String _isolationWord = 'Own worktree';

/// What the labelled Attach button needs: glyph, gap, label and its padding,
/// with slack so a font that measures a little wide drops to the glyph rather
/// than clipping the label.
double _attachLabelledWidth(BuildContext context, CarbonThemeData t) =>
    t.iconSize +
    CarbonSpacing.spacing03 +
    measureTextWidth(context, 'Attach files', t.typography.control) +
    CarbonSpacing.spacing05 * 2 +
    CarbonSpacing.spacing05;

/// The width the isolation checkbox needs to keep its word.
double _isolationWordWidth(BuildContext context, CarbonThemeData t) {
  // The checkbox seats its box and the gap before its label in under
  // spacing07.
  return CarbonSpacing.spacing07 +
      measureTextWidth(context, _isolationWord, t.typography.control);
}

/// Isolation opt-in, as the last term of the context row's sentence:
/// `Local · my-repo · main · Own worktree`.
///
/// Last on purpose — it modifies the picker before it. Switching it on
/// re-labels the branch to `Base: main`, which is the entire explanation of
/// what isolation does to the current selection, delivered by the row itself.
///
/// Labelled "Own worktree" because that is the one term every surface uses for
/// a session that works in its own copy of the project; the word hides first
/// when the row is narrow, leaving the checkbox alone.
class _IsolationChip extends ConsumerWidget {
  const _IsolationChip({this.enabled = true});

  /// Handed down by the composer rather than read from the start model here,
  /// so one owner decides when the row is frozen.
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Same gate as [BranchChip]: with no project chosen the Git-shaped
    // controls have nothing to describe, and a dead one beside "Select
    // project…" is noise rather than discovery.
    if (ref.watch(selectedTargetProjectProvider) == null) {
      return const SizedBox.shrink();
    }

    final catalog = ref.watch(newSessionBranchCatalogProvider);
    final ready = ref.watch(newSessionIsolationReadyProvider);
    final isolated = ref.watch(newSessionIsolatedProvider);

    // The frozen arm comes FIRST: a control dead only because a start is
    // running must not blame the project's Git or the machine's bridge, and
    // must not send the reader off to update anything.
    final reason = !enabled
        ? 'Locked while the session starts'
        : ready
        ? 'Give this session its own branch and workspace, separate from '
              'your main tree'
        : catalog.isLoading
        ? 'Checking this project…'
        : catalog.value?.isRepository == false
        ? 'Requires a Git repository'
        // Two causes collapse into this one false: the build-time
        // WORKTREE_SESSIONS_SUPPORTED kill switch, which updating cannot
        // clear, and a bridge predating the capability field, which updating
        // is the only fix for (GitBranchCatalog reads it by exclusion). So it
        // may neither promise an update works nor read as permanent.
        : 'This machine can\'t create sessions with their own worktree — check that its '
              'Antgrid is up to date';

    return LayoutBuilder(
      builder: (context, constraints) {
        final t = CarbonTheme.of(context);
        final showWord =
            constraints.maxWidth >= _isolationWordWidth(context, t);
        return KeyedSubtree(
          // The key addresses the isolation toggle, not the word printed on it.
          key: const Key('new-session-worktree-chip'),
          child: CarbonTooltip(
            message: reason,
            // A disabled checkbox leaves the focus order, so the tooltip never
            // shows for a keyboard or screen-reader user; the reason rides the
            // semantics hint instead.
            child: Semantics(
              hint: enabled && ready ? null : reason,
              child: CarbonCheckbox(
                value: isolated,
                labelText: showWord ? _isolationWord : null,
                semanticLabel: showWord ? null : _isolationWord,
                onChanged: enabled && ready
                    ? (next) => ref
                          .read(newSessionIsolatedProvider.notifier)
                          .set(next ?? false)
                    : null,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Session-mode dropdown ([ Terminal v ]) — Terminal is the default for every
/// agent and Chat is opened into deliberately, so the control shows the current
/// mode and hides the alternative behind a tap rather than presenting both as
/// equals.
///
/// "This agent can't do chat" is still said in place: the Chat row renders
/// greyed under a heading giving its reason instead of vanishing, so a missing
/// option and an unsupported one never look alike.
class _ModeSelector extends ConsumerWidget {
  const _ModeSelector({
    required this.supportsChat,
    this.enabled = true,
    this.glyphOnly = false,
  });

  /// Null when neither the target machine nor the persisted catalog has
  /// described the selected agent — a third state, not a `false`.
  final bool? supportsChat;

  /// See [_IsolationChip.enabled].
  final bool enabled;

  /// Shows only the mode's glyph, for a row too narrow to name it.
  final bool glyphOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final mode = ref.watch(newSessionModeProvider);
    final agent = ref.watch(newSessionAgentProvider);
    final label = newSessionAgentLabel(
      agent,
      ref.watch(newSessionDetectedToolsProvider).value,
      ref.watch(agentCatalogProvider),
    );
    final chatEnabled = supportsChat == true;
    // Pin the DISPLAYED selection to Terminal whenever chat isn't supported,
    // rather than trusting `mode` to already carry 'terminal' — detection
    // (newSessionChatCapableToolsProvider) can resolve a frame after the
    // agent-default heuristic runs, so `mode` briefly lags the true support
    // state. The provider itself still gets corrected by the agent listener.
    final displayMode = chatEnabled ? mode : 'terminal';
    final isChat = displayMode == 'chat';
    // Longer than the mid-session toggle's "Not supported": at create time the
    // agent is still being chosen, so the string has to name it. An unanswered
    // capability says so instead of blaming the agent — and it names both ways
    // it can be unanswered, because the same null covers the ordinary wait for
    // a target's first advert and a bridge too old to send one, and only the
    // second is the user's to fix.
    final chatDisabledReason = supportsChat == null
        ? "This machine hasn't said whether $label supports chat sessions — "
              'it may still be connecting, or its bridge may be too old to '
              'answer'
        : "$label doesn't support chat sessions";
    // App Review rejected the iOS build under 2.2 for pre-release wording, so
    // the App Store build carries no alpha marker; other platforms keep it.
    final markChatAlpha = defaultTargetPlatform != TargetPlatform.iOS;
    // Captured before the menu opens: agent setup can replace the composer
    // while it is up, and a pick must still land.
    final container = ref.container;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Always the same SizedBox, so dropping to the glyph never remounts
        // the trigger (and closes its menu).
        SizedBox(
          width: glyphOnly ? contextPickerGlyphWidth(t) : null,
          child: ContextPicker(
            key: const Key('new-session-mode-chip'),
            icon: isChat ? CarbonIcons.chat : CarbonIcons.terminal,
            label: isChat ? 'Chat' : 'Terminal',
            field: 'Session mode',
            enabled: enabled,
            entries: [
              CarbonMenuRadioGroup<String>(
                label: chatEnabled ? null : chatDisabledReason,
                value: displayMode,
                options: [
                  const CarbonOption(value: 'terminal', label: 'Terminal'),
                  CarbonOption(
                    value: 'chat',
                    label: markChatAlpha ? 'Chat (alpha)' : 'Chat',
                    enabled: chatEnabled,
                  ),
                ],
                onChanged: (picked) =>
                    container.read(newSessionModeProvider.notifier).set(picked),
              ),
            ],
          ),
        ),
        // Carried on the trigger too, not only in the menu: once the menu is
        // closed the trigger is the only thing still saying which mode the
        // session will start in.
        if (isChat && markChatAlpha) ...[
          const SizedBox(width: CarbonSpacing.spacing02),
          const CarbonTag(
            label: 'Alpha',
            size: CarbonTagSize.small,
            color: CarbonTagColor.purple,
          ),
        ],
      ],
    );
  }
}

/// Bottom-right agent selector. Its menu rows are the target's detected tools,
/// and they arrive while the menu is open: detection can still be under way
/// when it opens, and this widget rebuilds the menu's entries as it answers.
class _AgentSelector extends ConsumerWidget {
  const _AgentSelector({this.enabled = true});

  /// See [_IsolationChip.enabled].
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final agent = ref.watch(newSessionAgentProvider);
    final tools = ref.watch(newSessionDetectedToolsProvider);
    final detected = tools.value;
    final catalog = ref.watch(agentCatalogProvider);
    final status = _agentListStatus(
      tools,
      ref.watch(selectedTargetProjectProvider),
    );

    final label = newSessionAgentLabel(agent, detected, catalog);
    final t = CarbonTheme.of(context);
    // See [_ModeSelector]: the pick must land even if setup replaces this.
    final container = ref.container;
    return ContextPicker(
      key: const Key('new-session-agent-selector'),
      label: label,
      mark: switch (agent) {
        KnownAgent(:final toolKey) => AbAgentMark(
          toolKey: toolKey,
          label: label,
          size: t.iconSize,
          color: enabled ? t.colors.iconSecondary : t.colors.iconDisabled,
        ),
        CustomAgent() => null,
      },
      field: 'Agent',
      enabled: enabled,
      entries: [
        CarbonMenuRadioGroup<NewSessionAgent>(
          // Why the list offers nothing beyond the current pick, while the
          // target has not answered or could not be asked.
          label: status,
          value: agent,
          options: [
            for (final a in _buildAgentOptions(detected, agent))
              CarbonOption(
                value: a,
                label: newSessionAgentLabel(a, detected, catalog),
              ),
          ],
          onChanged: (picked) {
            container.read(newSessionAgentProvider.notifier).set(picked);
            container.read(newSessionAgentTouchedProvider.notifier).set(true);
          },
        ),
      ],
    );
  }
}

/// The narrowest slot the agent trigger still reads in. It has no leading
/// glyph, so it needs one glyph and its gap less than a picker that has one;
/// the brand mark is dropped below that floor-plus-mark rather than raising it.
double _agentTriggerFloor(CarbonThemeData t) =>
    contextPickerFullMinWidth(t) - t.iconSize - CarbonSpacing.spacing03;

/// Why the agent menu offers nothing beyond the current pick, or null when the
/// target has answered (or there is no target to ask).
String? _agentListStatus(
  AsyncValue<Map<String, String?>?> tools,
  PickerProject? target,
) {
  if (target == null) return null;
  if (tools.hasError) {
    return target.isLocal ? agentsUnlistedCopy : 'Machine offline';
  }
  if (tools.value == null) return agentsCheckingCopy;
  return null;
}

/// Build the agent menu's options from the tools detected on the target.
///
/// The options ARE the advertised tools, in the bridge's order — an agent this
/// app predates still appears, which the app-side enum this replaced could not
/// do. Until the target has answered ([detected] null) no agent is offered
/// beyond the current pick: the persisted catalog would stand in with every
/// agent any bridge has described, installed on this machine or not. `Custom`
/// is always last, and the current [selected] agent is always included so the
/// trigger never renders a hidden option.
List<NewSessionAgent> _buildAgentOptions(
  Map<String, String?>? detected,
  NewSessionAgent selected,
) {
  final options = <NewSessionAgent>[
    for (final key in detected?.keys ?? const <String>[]) KnownAgent(key),
    const CustomAgent(),
  ];
  if (!options.contains(selected)) return [selected, ...options];
  return options;
}

/// Session settings: session name, approval policy, CLI args, and (custom
/// agent only) the custom command. Fields commit as they change, so the modal
/// has nothing to cancel. Owns its own controllers, guarded on inequality so
/// user typing (which writes the same value back via `onChanged`) doesn't reset
/// the cursor.
class _SessionSettingsModal extends ConsumerStatefulWidget {
  const _SessionSettingsModal();

  @override
  ConsumerState<_SessionSettingsModal> createState() =>
      _SessionSettingsModalState();
}

class _SessionSettingsModalState extends ConsumerState<_SessionSettingsModal> {
  late final TextEditingController _name;
  late final TextEditingController _cliArgs;
  late final TextEditingController _customCmd;
  final _bypassFocus = FocusNode(debugLabel: 'session settings bypass');
  final _bypassQuestionKey = GlobalKey();
  bool _askingBypass = false;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: ref.read(newSessionNameProvider));
    _cliArgs = TextEditingController(text: ref.read(newSessionCliArgsProvider));
    _customCmd = TextEditingController(
      text: ref.read(newSessionCustomCmdProvider),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _cliArgs.dispose();
    _customCmd.dispose();
    _bypassFocus.dispose();
    super.dispose();
  }

  void _askBypass() {
    setState(() => _askingBypass = true);
    // The question grows the body below the toggle; on a short screen its
    // buttons would otherwise open out of view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final question = _bypassQuestionKey.currentContext;
      if (question == null) return;
      Scrollable.ensureVisible(
        question,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  void _answerBypass({required bool enable}) {
    if (enable) {
      ref.read(newSessionApprovalPolicyProvider.notifier).set('bypass');
    }
    setState(() => _askingBypass = false);
    _bypassFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(newSessionNameProvider, (_, next) {
      if (_name.text != next) _name.text = next;
    });
    ref.listen(newSessionCliArgsProvider, (_, next) {
      if (_cliArgs.text != next) _cliArgs.text = next;
    });
    ref.listen(newSessionCustomCmdProvider, (_, next) {
      if (_customCmd.text != next) _customCmd.text = next;
    });

    final t = CarbonTheme.of(context);
    final agent = ref.watch(newSessionAgentProvider);
    final bypassDescriptor = ref.watch(newSessionBypassSupportProvider);
    final bypass = ref.watch(newSessionApprovalPolicyProvider) == 'bypass';
    const fieldGap = SizedBox(height: CarbonSpacing.spacing05);

    return CarbonModal(
      title: 'Session settings',
      size: CarbonModalSize.xs,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CarbonTextInput(
            key: const Key('new-session-gear-name'),
            controller: _name,
            label: 'Session name',
            showOptional: true,
            placeholder: 'untitled session',
            onChanged: (v) => ref.read(newSessionNameProvider.notifier).set(v),
          ),
          fieldGap,
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CarbonToggle(
              key: const Key('new-session-gear-yolo'),
              labelText: 'YOLO / Skip approvals',
              focusNode: _bypassFocus,
              value: bypass && bypassDescriptor != null,
              onChanged: bypassDescriptor == null
                  ? null
                  : (next) {
                      if (!next) {
                        ref
                            .read(newSessionApprovalPolicyProvider.notifier)
                            .set('default');
                        return;
                      }
                      _askBypass();
                    },
            ),
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            bypassDescriptor == null
                ? 'Not supported for this agent and mode'
                : 'Launch this session without approval prompts',
            style: t.typography.helper.copyWith(color: t.colors.textHelper),
          ),
          if (_askingBypass && bypassDescriptor != null) ...[
            fieldGap,
            CarbonInlineConfirm(
              key: _bypassQuestionKey,
              title: 'Enable YOLO mode',
              body:
                  bypassDescriptor.approvalPolicyRisk ==
                      'bypasses-approvals-and-sandbox'
                  ? 'This agent will bypass approval prompts and disable sandboxing for this session.'
                  : 'This agent will bypass approval prompts for this session.',
              confirmLabel: 'Enable YOLO',
              danger: true,
              onConfirm: () => _answerBypass(enable: true),
              onCancel: () => _answerBypass(enable: false),
            ),
          ],
          fieldGap,
          CarbonTextInput(
            key: const Key('new-session-gear-cli-args'),
            controller: _cliArgs,
            label: 'CLI arguments',
            showOptional: true,
            placeholder: '--flag value',
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (v) =>
                ref.read(newSessionCliArgsProvider.notifier).set(v),
          ),
          if (agent == const CustomAgent()) ...[
            fieldGap,
            CarbonTextInput(
              key: const Key('new-session-gear-custom-cmd'),
              controller: _customCmd,
              label: 'Custom command',
              required: true,
              placeholder: 'e.g. my-agent --serve',
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (v) =>
                  ref.read(newSessionCustomCmdProvider.notifier).set(v),
            ),
          ],
        ],
      ),
      actions: [
        CarbonModalAction(
          label: 'Done',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
