import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../demo/demo_identity.dart'
    show isDemoEntryId, kDemoBaseName, kDemoDisplayName;
import '../design/ab_carbon.dart';
import '../design/app_toast.dart';
import '../design/widgets/pulsing_opacity.dart';
import '../models/session_entry.dart';
import '../providers/agent_transport.dart';
import '../providers/lead_sidebar.dart' show leadProjectNameForEntry;
import '../providers/project_index.dart' show projectGroupsProvider;
import '../providers/providers.dart';
import '../providers/recent_sessions.dart';
import '../providers/session_setup.dart';
import '../providers/sessions.dart';
import '../providers/app_toaster.dart';
import '../util/ab_log.dart';
import '../util/detached.dart';
import 'carbon_session_badges.dart';
import 'carbon_session_rename_dialog.dart';
import 'remote_host_label.dart';
import 'session_action_notice.dart';
import 'yielding_pair.dart';

/// The agent name / session breadcrumb, followed by the computer the session
/// runs on when it is not this one. The branch lives in the session's overflow
/// menu instead, so the bar holds one place name rather than two.
///
/// Named for the row it used to live in; both its surfaces are now in
/// `agent_panel.dart` — the mobile header and the desktop `AgentBar` — kept as
/// one widget so the two cannot drift apart.
class TitleBarBreadcrumb extends ConsumerWidget {
  const TitleBarBreadcrumb({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final terminalState = ref.watch(terminalStateProvider).value;
    final activeId = ref.watch(selectedRegistrationIdProvider);
    // `agent:status` is pushed per checkout and never replayed, so an ISOLATED
    // session's bundle can miss the only frame that carries the name: the
    // worktree runtime emits it while being prepared, before the session is
    // announced and the app has built that checkout's TerminalService. Falling
    // straight through to the id then renders a 16-char hash as the project.
    final active = ref.watch(activeSessionProvider);
    // The bridge reports antgrid.yaml's name, which every copy of a project
    // shares; a Lead runs in one copy, and the sidebar names it by that copy.
    final leadName = active?.isLeadRow == true && activeId != null
        ? leadProjectNameForEntry(ref.watch(projectGroupsProvider), activeId)
        : null;
    final agentName =
        leadName ??
        terminalState?.agentInfo?.name ??
        (activeId == null
            ? 'Antgrid'
            : ref.watch(projectDisplayNameProvider(activeId)) ??
                  projectNameFromId(activeId));
    // The sample banner already labels the demo project; an ellipsized
    // "(sample)" suffix would only cut the word that explains it.
    final projectLabel =
        isDemoEntryId(activeId) && agentName == kDemoDisplayName
        ? kDemoBaseName
        : agentName;
    final host = focusedRemoteHost(ref);
    final title = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: active == null
              ? _Segment(text: projectLabel, secondary: false)
              : _Path(project: projectLabel, session: active),
        ),
        if (active != null) ...[
          CarbonSessionIsolationBadge(
            session: active,
            // The live list's answer, never `active.setup`: the entry can come
            // from the persisted cache, which carries no setup state at all.
            setup: ref.watch(activeSessionSetupProvider),
          ),
          CarbonSessionSharedWorkspaceBadge(session: active),
        ],
      ],
    );
    return AbCarbonScope(
      child: host == null
          ? title
          : YieldingPair(
              leading: title,
              trailing: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: CarbonSpacing.spacing03,
                ),
                child: _ShownFrom(child: FocusedRemoteHostLabel(host: host)),
              ),
              yielding: YieldingSide.trailing,
              keep: _kMachineKeepWidth + CarbonSpacing.spacing03,
              // Capped, so on a narrow bar the floor cannot squeeze the
              // session name down to a stub.
              keepFraction: 0.4,
            ),
    );
  }
}

/// Below this the label shows its icon and padding with no text, which reads
/// as a stray glyph, so it is left out instead.
const double _kMachineFloor = CarbonSpacing.spacing10;

/// Shows [child] only when it is offered at least [_kMachineFloor]: squeezed
/// past its padding and icon, the label's row overflows rather than shrinks.
class _ShownFrom extends StatelessWidget {
  const _ShownFrom({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) =>
        box.maxWidth < _kMachineFloor ? const SizedBox.shrink() : child,
  );
}

/// How much of the machine name survives before the title starts giving up
/// its own width for it. Past this it truncates first; below it the title
/// does.
const double _kMachineKeepWidth = CarbonSpacing.spacing13;

/// Below this width per segment the path drops the project and keeps only the
/// session, which is the part the user acts on.
const double _kMinSegmentWidth = 140;

/// `project / session`. Neither segment navigates, so this is plain text and
/// not a breadcrumb: link styling would promise a click that does nothing. Only
/// the session responds, by renaming.
class _Path extends StatelessWidget {
  const _Path({required this.project, required this.session});

  final String project;
  final SessionEntry session;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final leaf = EditableSessionLeaf(session: session);
        if (constraints.maxWidth < _kMinSegmentWidth * 2) return leaf;
        final t = CarbonTheme.of(context);
        // The session is what the user acts on, so the project truncates
        // first. A fixed project cap, or a flex share, would cut both names
        // on a phone-width header where either could be read whole.
        return YieldingPair(
          leading: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // longestLine shrinks the box to the text it paints, so a short
              // project leaves its slack to the session.
              Flexible(child: _Segment(text: project, secondary: true)),
              Text(
                ' / ',
                key: const Key('breadcrumb-separator'),
                style: t.typography.body.copyWith(
                  color: t.colors.textSecondary,
                ),
              ),
            ],
          ),
          trailing: leaf,
          yielding: YieldingSide.leading,
          keep: _kMinSegmentWidth,
          // On a phone header a 140 floor alone still truncated the session
          // beside it; a quarter keeps the project legible as a prefix there
          // and leaves the desktop's 140 untouched.
          keepFraction: 1 / 4,
        );
      },
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({required this.text, required this.secondary});

  final String text;
  final bool secondary;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Text(
      text,
      key: const Key('breadcrumb-project'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textWidthBasis: TextWidthBasis.longestLine,
      style: t.typography.body.copyWith(
        color: secondary ? t.colors.textSecondary : t.colors.textPrimary,
      ),
    );
  }
}

/// The breadcrumb leaf for the active session — tap to rename it via the
/// shared [showCarbonSessionRename] dialog (desktop and mobile alike). The active
/// session belongs to the focused project, so the commit resolves that
/// project's id up front and then routes through [warmServiceFor] — see
/// [_rename] for why the id is captured rather than re-read after the dialog.
class EditableSessionLeaf extends ConsumerStatefulWidget {
  final SessionEntry session;
  const EditableSessionLeaf({super.key, required this.session});

  @override
  ConsumerState<EditableSessionLeaf> createState() =>
      _EditableSessionLeafState();
}

class _EditableSessionLeafState extends ConsumerState<EditableSessionLeaf> {
  /// The name the user asked for while the rename is in flight, else null.
  ///
  /// Shown in place of the committed name and pulsing, the way
  /// `activeSessionModeProvider` hands out a pending mode: the breadcrumb reads as "being
  /// applied" without claiming it landed. A refusal clears it, so the old name
  /// comes back alongside the message rather than a wrong name sticking.
  ///
  /// Local state, not an app-wide provider like `pendingSessionModeProvider`:
  /// nothing outside this leaf renders a rename in flight, and the cost of
  /// losing it (the breadcrumb unmounted mid-rename, e.g. a panel-mode change)
  /// is a missing pulse, not a wrong name.
  String? _pendingName;

  /// [dialogContext] sits under the Carbon scope the dialog needs. Everything
  /// after the await uses `State.context` and guards every UI touch on `mounted`
  /// rather than taking a [BuildContext] parameter — the two are the same
  /// element here, and only the State's own flag is a valid guard for it.
  Future<void> _rename(BuildContext dialogContext) async {
    final session = widget.session;
    final id = session.id;
    // Container and entry id captured BEFORE the dialog: the breadcrumb can be
    // rebuilt away while it is open, and a `WidgetRef` touched past that point
    // throws. The id is read here rather than after, so the rename commits
    // against the project that owned this session when the dialog opened — a
    // focus switch behind an open dialog must not retarget it at another agent.
    final container = ref.container;
    final entryId = container.read(selectedRegistrationIdProvider);
    // The host's own toaster when there is one, like every other toast here;
    // the app-wide one otherwise. Taken before the dialog for the same reason
    // as the container.
    final AppToaster toaster =
        AppToaster.maybeOf(dialogContext) ?? container.read(appToasterProvider);
    final name = await showCarbonSessionRename(dialogContext, session.name);
    if (name == null || name == session.name) return;
    // The asked-for name goes up the moment the dialog closes and comes down in
    // the `finally` below, so every outcome ends with the breadcrumb telling the
    // truth: on success the `session:updated` push has already made
    // [widget.session] carry it (the swap back is invisible), and on a refusal
    // or a dropped reply the committed name returns alongside the message.
    // Guarded on `mounted` in both directions rather than bailing: a rename the
    // user confirmed still commits when the breadcrumb was rebuilt away behind
    // the dialog — it just has nowhere to show a pulse.
    if (mounted) setState(() => _pendingName = name);
    try {
      await _commit(container, entryId, id, name, toaster);
    } finally {
      if (mounted) setState(() => _pendingName = null);
    }
  }

  Future<void> _commit(
    ProviderContainer container,
    String? entryId,
    String id,
    String name,
    AppToaster toaster,
  ) async {
    // Resolved AFTER the dialog, and WARMED: the project can transiently
    // re-resolve while the dialog is open (transport reconnect, auth cascade),
    // which makes `sessionsServiceProvider` throw and the synchronous
    // `focusedServiceOrNull` answer null — dropping a rename the user already
    // confirmed. Warming waits that window out instead.
    final machine = sessionActionMachineName(container, entryId);
    final svc = entryId == null
        ? null
        : await warmServiceFor(container, entryId, (s) => s.sessionsService);
    // Surfaced to the user, not to the top-level error handler: the tap that
    // got us here discards this future, so a dropped reply (TimeoutException
    // after the service's 15s bound) escaping here is a fatal crash. The
    // breadcrumb still reads the old name, so say why — and the two failures get
    // different copy, since nothing is sent when the project never warms and
    // blaming the agent for not answering would describe a round trip that
    // never happened.
    void report(String reason) {
      if (mounted) {
        showAppToast(context, "Couldn't rename the session — $reason", kind: ToastKind.error);
      }
    }

    if (svc == null) {
      AbLog.error(
        'AgentPanel',
        'session rename skipped: project did not warm',
        fields: {'sessionId': id, 'entryId': entryId},
      );
      report("couldn't reach this project. Try again in a moment.");
      return;
    }
    await runSessionAction(
      toaster,
      machine: machine,
      unknownMessage:
          "Couldn't confirm the rename — the agent didn't answer. It may "
          'still go through.',
      run: (requestId) => svc.rename(id, name, requestId: requestId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pendingName;
    return AbCarbonScope(
      child: Builder(
        builder: (context) {
          final t = CarbonTheme.of(context);
          final Widget leaf = Text(
            pending ?? widget.session.name,
            key: const Key('breadcrumb-session'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.typography.body.copyWith(color: t.colors.textPrimary),
          );
          return MouseRegion(
            // Not a click target while committing — the dialog is the only way
            // in and a second one would race the first rename.
            cursor: pending == null
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: pending != null
                  ? null
                  : () => detached(
                      'AgentPanel',
                      'session rename failed',
                      () => _rename(context),
                    ),
              // The line box alone is under the touch floor; the extra height
              // is hit-testable because the detector is opaque.
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: t.minTarget),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: 1,
                  heightFactor: 1,
                  child: pending == null ? leaf : PulsingOpacity(child: leaf),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
