// app/lib/widgets/projects_drawer.dart
import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart' show RefreshIndicator, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import 'docked_column.dart';
import 'drawer/drawer_metrics.dart';
import '../screens/leads_screen.dart' show leadsNeedingYouCountProvider, openLeadsScreen;
import '../lead/lead_strings.dart' show kLeadsNav;
import '../providers/lead.dart' show machineLeadSupportProvider;
import '../screens/memory_screen.dart' show openMemoryScreen;
import '../navigation/nav_controller.dart';
import '../navigation/nav_location.dart';
import '../providers/ui_attention_providers.dart';
import '../providers/account_machines.dart'
    show kLocalMachineKey, machinePickProvider;
import '../providers/control_plane.dart';
import '../providers/demo_mode.dart';
import '../providers/memory.dart';
import '../providers/new_session_picker.dart' show enterNewSession;
import '../providers/providers.dart' show sessionsServiceProvider;
import '../providers/machine_directory.dart'
    show machineDirectoryProvider, scopeCandidates;
import '../services/app_settings_service.dart'
    show SidebarGroupBy, sidebarGroupByProvider;
import '../util/ab_log.dart';
import '../util/detached.dart';
import '../utils/platform_utils.dart';
import 'account_footer.dart';
import 'first_run_checklist.dart';
import 'machine_scope_menu.dart';
import 'sidebar/sidebar_group_by_menu.dart';
import 'sidebar/sidebar_leads.dart';
import 'sidebar/sidebar_needs_you.dart';
import 'sidebar/sidebar_section_header.dart';
import 'sidebar/sidebar_sessions.dart';
import 'update_row.dart';

/// How much of the sidebar a drawer shows beyond its navigation.
enum DrawerContent {
  /// Desktop and touch tablets: the session list, the machine scope switch and
  /// a refresh action for a pointer that cannot pull.
  full,

  /// A phone over a session: the session list, so switching sessions does not
  /// mean a trip back to the phone home. The scope switch stays on that home,
  /// which is where a phone chooses what the list shows, and pull to refresh
  /// stands in for the refresh button.
  sessions,

  /// A phone over its home, which already shows the needs-you cards, the
  /// session list and the scope switch behind the drawer.
  navOnly,
}

/// Always-visible (desktop) / slide-in (mobile) sidebar: navigation, the
/// sessions that need the user, every session across the machines in scope, and
/// the machine scope switch. Width is fixed at 288px on desktop; on mobile it
/// fills the natural Scaffold drawer width.
///
/// The phone's lighter [DrawerContent]s are for touch platforms only: a narrow
/// mouse window has no pull to refresh and keeps the sidebar body's refresh and
/// empty-state recovery actions.
class ProjectsDrawer extends ConsumerWidget {
  const ProjectsDrawer({super.key, this.content = DrawerContent.full});

  final DrawerContent content;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final demo = ref.watch(demoModeProvider);
    final navOnly = content == DrawerContent.navOnly;
    final full = content == DrawerContent.full;
    return AbCarbonScope(
      child: Builder(
        builder: (context) {
          final t = CarbonTheme.of(context);
          return ClipRect(
            // Clipped because [DockedColumn] never squeezes its header: on a
            // window too short for even that, a truncated sidebar beats chrome
            // bleeding over the workspace beside it.
            child: CarbonSideNav(
              width: kDrawerPanelWidth,
              endBorder: true,
              // Every row's trailing cell centres on the rail this inset
              // defines, so status marks and row actions share one vertical
              // line.
              endInset: kDrawerRailInset,
              // Not a Column: on a first run the chrome below the list is
              // ~300px of fixed height, which a short window cannot pay for —
              // and a Flex answers that by asserting, because its non-flex
              // children are laid out unbounded. Here the list yields first and
              // the setup section scrolls inside its own slot, so no height can
              // overflow.
              child: DockedColumn(
                // Keeps a strip of the list on screen however short the window
                // gets; otherwise a tall checklist leaves the sidebar showing
                // no sessions at all. A section header (a full target) is the
                // first thing the list paints, so that is the smallest slice
                // that still shows a whole row; Carbon rows do not grow with
                // the text scale, so it needs no scaling.
                minBodyExtent: navOnly ? 0 : t.minTarget,
                header: const _TopChrome(),
                body: navOnly
                    ? const SizedBox.shrink()
                    : _Body(refreshAction: full),
                // Docked here, not on the New Session canvas: the drawer is the
                // only desktop surface mounted on both routes, and the last
                // setup steps are performed from inside a session.
                dock: const _SetupDock(),
                // All are permanent affordances, so none may be scrolled out of
                // reach — the update row in particular stays pending until the
                // app restarts (see update_row.dart). The account footer is
                // declared last so it is the last BUDGETED slot to give up a
                // pixel; only the unbudgeted header outranks it. None belongs to
                // a machine-less demo: the scope has no machines to switch, the
                // footer's account row fetches the user, the subscription and
                // the pricing catalogue, and the update row's only action
                // leaves for the store.
                pinned: demo
                    ? const []
                    : [
                        if (full)
                          MachineScopeButton(
                            // A mouse cannot pull to refresh, so the scope menu
                            // carries the refresh the touch gesture has.
                            onRefresh: () => detached(
                              'ProjectsDrawer',
                              'drawer refresh failed',
                              () => refreshDrawer(ref),
                            ),
                          ),
                        const UpdateRow(),
                        const AccountFooter(),
                      ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Fixed chrome above the list: the navigation. One slot because [DockedColumn]
/// budgets per slot and none of it may be compressed — the New Session button
/// is the drawer's primary action.
///
/// This is the header slot, which is never budgeted at all, so it outranks even
/// the pinned rows: on a panel too short for it the account footer is already
/// gone while it still paints whole, and the drawer's clip is what keeps it off
/// the workspace.
class _TopChrome extends StatelessWidget {
  const _TopChrome();

  @override
  Widget build(BuildContext context) {
    return const Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [_NavActions(), CarbonSideNavDivider()],
    );
  }
}

/// The setup checklist in its docked slot, between the session list and the
/// pinned rows below it.
///
/// Scrollable because this is the slot [DockedColumn] compresses once the
/// list is at its floor — a bare section here would only move the overflow one
/// level down. It scrolls only when it must: given room the viewport takes the
/// content's own height, so the docked layout is unchanged at every size that
/// fits.
class _SetupDock extends ConsumerWidget {
  const _SetupDock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The section self-gates to nothing on mobile and once the checklist is
    // done or dismissed, which is most of an install's life. Gating here too
    // keeps a Scrollable (and the ScrollBehavior's Scrollbar) out of every
    // sidebar that will never scroll one.
    if (!desktopSetupSectionVisible(ref)) return const SizedBox.shrink();
    return const SingleChildScrollView(
      // Explicit rather than platform-derived: docked chrome that rubber-bands
      // under a trackpad flick (macOS's default physics) reads as broken.
      physics: ClampingScrollPhysics(),
      // Never the PrimaryScrollController's: the session list beside it is the
      // drawer's scrollable of record.
      primary: false,
      child: FirstRunSetupSection(),
    );
  }
}

/// Mobile: the drawer is a slide-in overlay, so an action that navigates
/// elsewhere must dismiss it or the destination stays hidden behind it. No-op on
/// desktop, where the drawer is always-on chrome rather than a route.
void closeDrawerIfOverlay(BuildContext context) {
  final scaffold = Scaffold.maybeOf(context);
  if (scaffold?.hasDrawer == true && scaffold!.isDrawerOpen) {
    Navigator.of(context).pop();
  }
}

class _NavActions extends ConsumerWidget {
  const _NavActions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final surface = ref.watch(paneSurfaceProvider);
    void openScheduler() {
      ref
          .read(workbenchSurfaceProvider.notifier)
          .set(WorkbenchSurface.scheduler);
      ref
          .read(navControllerProvider.notifier)
          .commit(const NavLocation(surface: WorkbenchSurface.scheduler));
      closeDrawerIfOverlay(context);
    }

    void openMemory() {
      openMemoryScreen(context, null);
      closeDrawerIfOverlay(context);
    }

    final pick = ref.watch(machinePickProvider);
    // The count is the local host's and the drawer never dials, so it is
    // shown only while the selected machine is local, never over the sample's
    // canned memories, and never builds the machine inventory.
    final showsCount =
        !ref.watch(demoModeProvider) &&
        !isMobilePlatform &&
        (pick == null || pick == kLocalMachineKey);
    final memoryCount = showsCount
        ? ref.watch(
            memoryDrawerSummaryProvider.select((s) => s.value?.memories),
          )
        : null;

    // Shown once any machine in the account can run a Lead, so an install
    // whose machines never can keeps the sidebar it had.
    final showsLeads = ref.watch(
      machineLeadSupportProvider.select((m) => m.values.any((v) => v)),
    );
    final leadsNeedingYou = showsLeads
        ? ref.watch(leadsNeedingYouCountProvider)
        : 0;

    return Padding(
      padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CarbonSideNavLink(
            label: 'New session',
            icon: CarbonIcons.add,
            current: surface == WorkbenchSurface.newSession,
            onPressed: () => enterNewSession(ref.container),
          ),
          CarbonSideNavLink(
            label: 'Scheduler',
            icon: CarbonIcons.calendar,
            current: surface == WorkbenchSurface.scheduler,
            onPressed: openScheduler,
          ),
          CarbonSideNavLink(
            label: 'Memory',
            icon: CarbonIcons.idea,
            current: surface == WorkbenchSurface.memory,
            onPressed: openMemory,
            trailing: [
              if (memoryCount != null && memoryCount > 0)
                CarbonTag(
                  label: '$memoryCount',
                  size: CarbonTagSize.small,
                ),
            ],
          ),
          if (showsLeads)
            CarbonSideNavLink(
              label: kLeadsNav,
              icon: CarbonIcons.user,
              current: surface == WorkbenchSurface.leads,
              onPressed: () {
                openLeadsScreen(ref.container);
                closeDrawerIfOverlay(context);
              },
              trailing: [
                if (leadsNeedingYou > 0)
                  CarbonTag(
                    label: '$leadsNeedingYou',
                    size: CarbonTagSize.small,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({required this.refreshAction});

  final bool refreshAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = _SidebarList(
      mode: ref.watch(sidebarGroupByProvider),
      refreshAction: refreshAction,
    );
    // Demo: the gesture has nothing to pull from, and leaving it wired would
    // put a spinner on a surface that must never reach the network.
    if (ref.watch(demoModeProvider)) return list;
    // Pull-to-refresh wraps every branch (incl. the empty states) so the
    // gesture is available whether or not sessions are listed.
    return RefreshIndicator(
      // The guard belongs HERE, not around a caller's `show()`:
      // `RefreshIndicator` completes the future it hands back with
      // `completer.complete()` from a `whenComplete`, so a rejection never
      // reaches the caller — it escapes on the framework's own discarded
      // future and lands on `PlatformDispatcher.onError` as a fatal crash.
      onRefresh: () async {
        try {
          await refreshDrawer(ref);
        } catch (error, stack) {
          AbLog.error(
            'ProjectsDrawer',
            'drawer refresh failed',
            fields: {'error': '$error', 'stack': '$stack'},
          );
        }
      },
      // Material's indicator has no Carbon counterpart, so it only borrows
      // Carbon's colours.
      color: CarbonTheme.of(context).colors.interactive,
      backgroundColor: CarbonTheme.of(context).layer(1),
      child: list,
    );
  }
}

class _SidebarList extends ConsumerStatefulWidget {
  const _SidebarList({required this.mode, required this.refreshAction});

  final SidebarGroupBy mode;

  /// Whether the header may offer a refresh button when the scope menu, which
  /// otherwise carries it, hides itself.
  final bool refreshAction;

  @override
  ConsumerState<_SidebarList> createState() => _SidebarListState();
}

class _SidebarListState extends ConsumerState<_SidebarList> {
  bool _refreshing = false;

  // Guarded here rather than relying on the button's busy state alone, so a
  // second activation in the same frame cannot start another fetch.
  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await refreshDrawer(ref);
    } catch (error, stack) {
      AbLog.error(
        'ProjectsDrawer',
        'drawer refresh failed',
        fields: {'error': '$error', 'stack': '$stack'},
      );
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // The scope menu carries manual refresh but hides itself on a one-machine
    // account, which would leave a mouse user with no way to re-fetch; the
    // header then offers it instead.
    final needsRefresh =
        widget.refreshAction &&
        !ref.watch(demoModeProvider) &&
        scopeCandidates(ref.watch(machineDirectoryProvider)).length <= 1;
    // A scrollable even when short, so pull-to-refresh has something to grab.
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing02),
      children: [
        const SidebarNeedsYou(),
        const SidebarLeads(),
        SidebarSectionHeader(
          label: 'Sessions',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (needsRefresh)
                CarbonButton.iconOnly(
                  kind: CarbonButtonKind.ghost,
                  size: CarbonButtonSize.extraSmall,
                  icon: const CarbonIcon(CarbonIcons.renew),
                  semanticLabel: 'Refresh sessions',
                  busy: _refreshing,
                  onPressed: _refresh,
                ),
              const SidebarGroupByMenu(),
            ],
          ),
        ),
        SidebarSessionList(mode: widget.mode),
      ],
    );
  }
}

/// Pull-to-refresh / scope-menu handler for the sidebar. Re-fetches the
/// machine inventory (HTTPS) and re-pulls the live project advert for every
/// machine in the reaper's alive set. That is not the same as "already open":
/// the set also carries machines a directory read missed, which this app has
/// decided it wants a socket to and is dialling anyway — so the gesture can
/// push one of those dials rather than only refreshing what is up. It still
/// opens nothing for a machine the app has made no such decision about.
/// Also re-lists the focused project's sessions (data plane).
///
/// The session re-list is FIRE-AND-FORGET: its reply carries a 15s timeout
/// (`_kPendingReplyTimeout`), so gating the spinner on it would pin the
/// indicator long after the fast inventory + advert pulls returned. It swallows
/// its own errors and updates the UI via the SessionsService stream when the
/// reply lands. Shared by the pull gesture and the scope menu's "Refresh
/// sessions" so the two affordances stay in lockstep.
Future<void> refreshDrawer(WidgetRef ref) async {
  // The demo hides both affordances that call this; the guard is here so a
  // third caller cannot reintroduce the inventory fetch by accident.
  if (ref.read(demoModeProvider)) return;
  unawaited(_refreshFocusedSessions(ref));
  await refreshMachineInventoryAndControlPlanes(
    RefreshRef.of(ref),
    ref.read(controlPlaneAliveTargetsProvider),
  );
}

Future<void> _refreshFocusedSessions(WidgetRef ref) async {
  try {
    // Throws synchronously when no project is focused or the session is still
    // resolving — nothing to refresh in that case.
    await ref.read(sessionsServiceProvider).requestList();
  } catch (_) {}
}
