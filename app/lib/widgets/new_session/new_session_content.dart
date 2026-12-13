import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
// The one Material widget left on the phone canvas: Carbon has no
// pull-to-refresh, so the stock indicator is kept and recoloured from the
// Carbon theme.
import 'package:flutter/material.dart' show RefreshIndicator;
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/ab_carbon.dart';
import '../../design/app_toast.dart';
import '../../lead/lead_strings.dart';
import '../../lead/open_lead.dart';
import '../../models/project_catalog.dart' show kLocalMachineKey;
import '../../providers/lead.dart';
import '../../providers/new_session_picker.dart';
import '../../providers/new_session_start.dart';
import '../../providers/project_index.dart';
import '../../providers/projects.dart';
import '../../providers/recent_sessions.dart';
import '../docked_column.dart';
import '../lead/lead_first_run.dart';
import '../machine_scope_sheet.dart';
import '../mobile_home.dart';
import '../needs_you_card.dart';
import '../open_folder_button.dart';
import '../session_search_modal.dart';
import 'launch_pad_header.dart';
import 'new_session_composer.dart';
import 'new_session_remote_status.dart';
import 'picker_sources.dart';
import 'remote_access_nudge_banner.dart';
import 'worktree_setup_nudge.dart';
import '../ab_status_helpers.dart' show caughtErrorCopy;

/// Where the launch pad's composer top sits, as a share of the canvas height.
/// A fixed share (not a function of the cards below it) keeps the composer
/// under the pointer when sessions start or finish needing the user.
const double kLaunchPadComposerTopFraction = 0.32;

/// The least height the region under the composer keeps when the composer
/// grows, so the needs-you cards never vanish entirely behind it.
const double _kMinRegionExtent = CarbonSpacing.spacing09 * 2;

/// Widest the launch pad's column grows; a prompt line stays readable, two
/// needs-you cards still fit side by side, and the where line seats a realistic
/// project, machine and branch beside the worktree toggle's word.
const double _kLaunchPadMaxWidth = CarbonSpacing.spacing08 * 20;

/// The composer's resting height at its smallest, from tokens rather than a
/// measurement, so deciding whether the window is too short never depends on
/// layout that has not happened yet.
const double _kComposerNominalExtent =
    CarbonSpacing.spacing13 + CarbonSpacing.spacing09;

/// Height of the Session/Lead tab strip. Carbon sizes a tab to the larger of
/// 40 and the density's minimum target; the launch pad subtracts it from the
/// space above the header so the strip never moves what sits below it.
double leadTabsExtent(CarbonThemeData t) => math.max(
  t.isTouch ? t.touchTarget : CarbonSpacing.spacing08,
  t.minTarget,
);

/// Whether the visible target machine supports the Lead (`on`), and whether
/// the Lead tab is the one showing (`tab`).
({bool on, bool tab}) _leadTabState(WidgetRef ref) {
  final source = ref.watch(visiblePickerSourceProvider);
  final key = source == null
      ? null
      : (source.isLocal ? kLocalMachineKey : source.machineUuid);
  final on =
      key != null && leadSupportedOn(ref.watch(machineLeadSupportProvider), key);
  return (on: on, tab: on && ref.watch(newSessionLeadTabProvider));
}

class _LeadTabs extends ConsumerWidget {
  const _LeadTabs({required this.value});

  final bool value;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CarbonTabs<bool>(
      tabs: const [
        CarbonOption(value: false, label: kLeadTabSession),
        CarbonOption(value: true, label: kLeadTabLead),
      ],
      value: value,
      onChanged: (v) => ref.read(newSessionLeadTabProvider.notifier).set(v),
    );
  }
}

/// Canvas for the New Session page. A phone-width canvas keeps recent
/// sessions above a bottom-anchored composer; anything wider is the launch
/// pad: a heading and state line, the composer at a fixed height, and the
/// sessions that need the user below it. The composer is the start affordance
/// — there is no separate Start button. The one tab strip, Session and Lead,
/// appears only when the target machine supports the Lead; the Lead tab swaps
/// the composer for the Lead's first-run form.
///
/// [onOpenDrawer] is wired on mobile AND any touch platform (a tablet takes
/// the same branch, any width) so the canvas can surface a hamburger that
/// opens the slide-in `ProjectsDrawer`. [showSearchButton] is wired only on a
/// narrow, non-touch (mouse) desktop window, where the drawer is persistent
/// (no hamburger needed) but there's still no title-bar search field to fall
/// back on — see `new_session_screen.dart`.
class NewSessionContent extends ConsumerWidget {
  const NewSessionContent({
    super.key,
    this.onOpenDrawer,
    this.showSearchButton = false,
    this.phoneHome = false,
  });

  final VoidCallback? onOpenDrawer;
  final bool showSearchButton;

  /// Mounts the phone home instead of the launch pad. Set only where the
  /// sidebar is an overlay drawer: beside a docked sidebar, which already lists
  /// the sessions, a narrow canvas gets the launch pad with its cards in one
  /// column, so no session list appears twice.
  final bool phoneHome;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final showTopBar = onOpenDrawer != null || showSearchButton;
    // Watched here, not inside the LayoutBuilder below: a watch made during
    // layout is closed and re-opened on every rebuild of this widget.
    final needsYou = ref.watch(needsYouProvider);
    // The one Carbon scope for the canvas, with the Esc shortcut inside it so
    // the autofocus node and the bindings share a subtree. Everything the
    // canvas mounts (nudges, cards, composer and their popups) reads its
    // theme from here, so none of them adds a scope of its own.
    return AbCarbonScope(
      child: Builder(
        builder: (scoped) {
          final t = CarbonTheme.of(scoped);
          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () {
                // A running start owns Esc. Leaving would unmount the composer
                // while `startNewSession` kept going, so the session would
                // launch with the Stop the user just pressed Esc for still on
                // screen a moment ago and nothing left to report the outcome
                // to. Past the cancel boundary `requestCancel` refuses and Esc
                // does nothing — a start that can no longer be stopped must not
                // be walked away from either.
                if (ref.read(newSessionStartInFlightProvider)) {
                  ref
                      .read(newSessionStartProgressProvider.notifier)
                      .requestCancel();
                  return;
                }
                leaveNewSession(ref.container);
              },
            },
            child: Focus(
              autofocus: true,
              skipTraversal: true,
              child: ColoredBox(
                color: t.colors.background,
                child: LayoutBuilder(
                  builder: (context, canvas) {
                    final phone = phoneHome;
                    return Column(
                      children: [
                        // Full width: on a wide tablet the centred column
                        // starts well clear of the true left edge, which
                        // stranded the hamburger mid-screen instead of at the
                        // corner every other screen's menu button occupies.
                        // True desktop has no drawer button (the drawer is
                        // always on) and no search button (the title bar's
                        // field covers it), so the bar collapses away entirely.
                        if (showTopBar)
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              CarbonSpacing.spacing05,
                              // Zero on a touch platform: the buttons'
                              // `minTarget` already makes this row 44px tall,
                              // matching ProjectsDrawer's own fixed-44 header
                              // band exactly. The narrow-desktop search-button
                              // variant has no such band, so it keeps the
                              // breathing room.
                              onOpenDrawer != null
                                  ? 0
                                  : CarbonSpacing.spacing03,
                              CarbonSpacing.spacing05,
                              0,
                            ),
                            child: _TopBar(
                              onOpenDrawer: onOpenDrawer,
                              phone: phone,
                            ),
                          ),
                        Expanded(
                          child: phone
                              ? _phoneCanvas(context, ref, t)
                              : _launchPad(context, ref, t, needsYou),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _phoneCanvas(
    BuildContext context,
    WidgetRef ref,
    CarbonThemeData t,
  ) {
    final lead = _leadTabState(ref);
    return DockedColumn(
      header: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The desktop setup checklist lives in the sidebar; mobile's fills
          // MobileHome's empty slot below.
          RemoteAccessNudgeBanner(),
          // Self-gating: it renders only while the composer's isolation toggle
          // is on for a target that can actually make worktrees.
          WorktreeSetupNudge(),
        ],
      ),
      // The home fills the canvas. RefreshIndicator keeps the pull-to-refresh
      // contract (inventory + viewed machine advert).
      body: RefreshIndicator(
        onRefresh: () => _refresh(ref),
        color: t.colors.interactive,
        backgroundColor: t.layer(1),
        child: const MobileHome(),
      ),
      // Agent setup takes the composer's place and grows when custom entry or
      // troubleshooting opens, so the dock must scroll once the keyboard takes
      // the room.
      dock: SingleChildScrollView(
        child: Padding(
          // No bottom inset: SafeArea already clears the gesture bar.
          padding: const EdgeInsets.fromLTRB(
            CarbonSpacing.spacing05,
            CarbonSpacing.spacing05,
            CarbonSpacing.spacing05,
            0,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (lead.on) _LeadTabs(value: lead.tab),
              const NewSessionRemoteStatus(),
              if (lead.tab)
                LeadFirstRun(
                  compact: true,
                  onOpenFolder: () => _addProject(context, ref),
                )
              else
                NewSessionComposer(
                  compact: true,
                  onOpenFolder: () => _addProject(context, ref),
                ),
            ],
          ),
        ),
      ),
      pinned: const [],
    );
  }

  Widget _launchPad(
    BuildContext context,
    WidgetRef ref,
    CarbonThemeData t,
    List<NeedsYouItem> items,
  ) {
    final scaler = MediaQuery.textScalerOf(context);
    final headerExtent = launchPadHeaderExtent(t, textScaler: scaler);
    final lead = _leadTabState(ref);
    final tabsExtent = lead.on ? leadTabsExtent(t) : 0.0;
    return LayoutBuilder(
      builder: (context, canvas) {
        // From the canvas height and the header alone, never from the cards,
        // the nudges or the composer's own height.
        final composerTop = math.max(
          canvas.maxHeight * kLaunchPadComposerTopFraction,
          headerExtent + CarbonSpacing.spacing07 + tabsExtent,
        );
        // The fixed-y guarantee holds only while the window has room for it;
        // below that the whole column scrolls instead of overflowing.
        final short =
            canvas.maxHeight <
            composerTop + _kComposerNominalExtent + CarbonSpacing.spacing07;

        final region = _belowComposer(items);
        final composer = Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: CarbonSpacing.spacing05,
          ),
          child: lead.tab
              ? LeadFirstRun(onOpenFolder: () => _addProject(context, ref))
              : NewSessionComposer(
                  onOpenFolder: () => _addProject(context, ref),
                ),
        );
        final column = Column(
          mainAxisSize: short ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height:
                  composerTop -
                  headerExtent -
                  CarbonSpacing.spacing05 -
                  tabsExtent,
            ),
            if (lead.on)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: CarbonSpacing.spacing05,
                ),
                child: SizedBox(
                  height: tabsExtent,
                  child: _LeadTabs(value: lead.tab),
                ),
              ),
            // The first-run form carries its own heading in this slot.
            if (!lead.tab) ...[
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: CarbonSpacing.spacing05,
                ),
                child: LaunchPadHeader(needsYouCount: items.length),
              ),
              const SizedBox(height: CarbonSpacing.spacing05),
            ],
            if (short) ...[
              composer,
              region,
            ] else ...[
              // Only the region scrolls, so scrolling the cards never moves
              // the composer. A composer grown past its share (agent setup, a
              // long prompt, a stale-base advisory) scrolls inside its own box
              // instead of pushing the region off screen.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: math.max(
                    0,
                    canvas.maxHeight -
                        composerTop -
                        _kMinRegionExtent +
                        (lead.tab
                            ? headerExtent + CarbonSpacing.spacing05
                            : 0),
                  ),
                ),
                child: SingleChildScrollView(child: composer),
              ),
              Expanded(child: SingleChildScrollView(child: region)),
            ],
          ],
        );
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _kLaunchPadMaxWidth),
            child: short ? SingleChildScrollView(child: column) : column,
          ),
        );
      },
    );
  }

  /// Status, nudges and the needs-you cards: the scrolling region under the
  /// composer.
  Widget _belowComposer(List<NeedsYouItem> items) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing05),
          child: NewSessionRemoteStatus(),
        ),
        // The nudges pad themselves by spacing05.
        const RemoteAccessNudgeBanner(),
        const WorktreeSetupNudge(),
        if (items.isNotEmpty) _NeedsYouCards(items: items),
        const SizedBox(height: CarbonSpacing.spacing05),
      ],
    );
  }

  /// Pull-to-refresh handler for the phone canvas: re-fetch the machine
  /// inventory (newly-added remote machines arrive over HTTPS), connect every
  /// machine behind the cached recent-session rows and re-peek their session
  /// lists ([pullToRefreshRecentSessions]), and re-pull the picker-viewed
  /// remote machine's live project advert alongside (null for Local — its
  /// projects are local folders, no control-plane pull).
  Future<void> _refresh(WidgetRef ref) async {
    final source = ref.read(visiblePickerSourceProvider);
    await pullToRefreshRecentSessions(
      ref,
      extraMachineUuids: [source?.machineUuid],
    );
  }

  /// Opens the OS folder picker directly — on success the picked folder is
  /// set as the session target so the composer's project chip reflects the
  /// selection without a second tap.
  Future<void> _addProject(BuildContext context, WidgetRef ref) async {
    // openFolderPicker upserts the folder and hands back its id (null on
    // cancel), so there's no need to re-derive the pick from provider side
    // effects. select: false — the pick is a composer form input, not "open
    // this project": focusing it here flipped the route to WorkspaceShell
    // (visible flash) and unmounted this widget before the target was set.
    //
    // The container, not `ref`, for everything past the picker: the OS dialog
    // can outlive this widget (a desktop resize across the layout breakpoint
    // tears the canvas down), and a `WidgetRef` read after that throws — yet
    // the target write below must still land.
    final container = ref.container;
    final String? id;
    try {
      id = await openFolderPicker(container, select: false);
    } catch (e) {
      if (context.mounted) {
        showAppToast(
          context,
          "Couldn't open the folder. ${caughtErrorCopy(e, 'Try again.')}",
          kind: ToastKind.error,
        );
      }
      return;
    }
    if (id == null) return; // cancelled the OS picker

    final picked = container
        .read(projectsProvider)
        .where((p) => p.projectId == id)
        .firstOrNull;
    if (picked == null) return;

    container
        .read(selectedTargetProjectProvider.notifier)
        .set(
          PickerProject(
            id: picked.projectId,
            name: picked.displayName,
            detail: picked.folder,
            isLocal: true,
          ),
        );
  }
}

/// The "NEEDS YOU" label and every card, [needsYouCardColumns] to a row.
class _NeedsYouCards extends StatelessWidget {
  const _NeedsYouCards({required this.items});

  final List<NeedsYouItem> items;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        CarbonSpacing.spacing05,
        CarbonSpacing.spacing07,
        CarbonSpacing.spacing05,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'NEEDS YOU · ${items.length}',
            style: t.typography.label.copyWith(color: t.colors.supportWarning),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          LayoutBuilder(
            builder: (context, box) {
              final columns = needsYouCardColumns(box.maxWidth);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < items.length; i += columns) ...[
                    if (i > 0)
                      const SizedBox(height: CarbonSpacing.spacing05),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var c = 0; c < columns; c++) ...[
                          if (c > 0)
                            const SizedBox(width: CarbonSpacing.spacing05),
                          // A short last row keeps the cards' column width.
                          Expanded(
                            child: i + c < items.length
                                ? NeedsYouCard(
                                    key: ValueKey(
                                      '${items[i + c].row.origin.registrationId}/${items[i + c].row.session.id}',
                                    ),
                                    item: items[i + c],
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Top bar: the mobile drawer button and the session-search icon. At phone
/// width the machine scope button shares the row; a wider canvas has nothing
/// else on it, since the launch pad carries its own heading and state.
///
/// This bar is mobile's navigation bar, which is where both platforms' search
/// guidance puts a search icon — reachable without scrolling, and costing a
/// glyph rather than the full row an inline field would take from a phone.
///
/// Carries no breadcrumb — the composer's project chip already names the
/// target, and the route is self-evidently New Session.
class _TopBar extends StatelessWidget {
  const _TopBar({this.onOpenDrawer, required this.phone});

  final VoidCallback? onOpenDrawer;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (onOpenDrawer != null) ...[
              CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.menu),
                semanticLabel: 'Open drawer',
                onPressed: onOpenDrawer,
              ),
              const SizedBox(width: CarbonSpacing.spacing03),
            ],
            if (phone)
              const Expanded(child: MobileScopeButton())
            else
              const Spacer(),
            const SizedBox(width: CarbonSpacing.spacing03),
            const SessionSearchButton(),
          ],
        ),
        if (phone) ...[
          const SizedBox(height: CarbonSpacing.spacing03),
          SizedBox(
            height: CarbonBorders.hairline,
            child: ColoredBox(color: t.borderSubtle(1)),
          ),
        ],
      ],
    );
  }
}
