import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/design/widgets/ab_agent_mark.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/agent_work_status.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/agent_catalog.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/session_delete_pending.dart';
import 'package:antgrid/widgets/carbon_status_dot.dart';
import 'package:antgrid/widgets/recent_sessions/carbon_recent_session_row.dart';
import 'package:antgrid/widgets/recent_sessions/recent_session_row_actions.dart'
    show recentOriginText;
import 'package:antgrid/widgets/recent_sessions/recent_sessions_summary.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

SessionEntry _session({
  bool deleting = false,
  String? tool = 'claude-code',
  String? command,
  String approvalPolicy = 'default',
  String checkoutKind = 'main',
}) => SessionEntry(
  id: 's1',
  name: 'Fix auth bug',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
  tool: tool,
  command: command,
  deleting: deleting,
  approvalPolicy: approvalPolicy,
  checkoutKind: checkoutKind,
);

RecentSessionRow _row(SessionEntry session) => RecentSessionRow(
  session: session,
  origin: const RecentOrigin(
    isLocal: false,
    registrationId: 'uuidA.projRemote',
    projectId: 'projRemote',
    machineUuid: 'uuidA',
    projectName: 'antgrid',
    deviceName: 'BuildBox',
  ),
);

/// A catalog notifier seeded with a fixed map, bypassing the disk hydration.
class _SeededCatalog extends AgentCatalogNotifier {
  _SeededCatalog(this.seed);

  final Map<String, AgentDescriptor> seed;

  @override
  Map<String, AgentDescriptor> build() => seed;
}

Future<ProviderContainer> _pump(
  WidgetTester tester,
  RecentSessionRow row, {
  required double width,
  RecentGroupBy? groupedBy,
  VoidCallback? onOpened,
  List<Override> overrides = const [],
}) async {
  late ProviderContainer container;
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildAbTheme(),
        home: AbCarbonScope(
          child: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: width,
                    child: CarbonRecentSessionRow(
                      row: row,
                      groupedBy: groupedBy,
                      onOpened: onOpened,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

/// [testWidgets] that clears the platform override inside the body: the
/// binding checks foundation debug variables before any tearDown runs.
void _testRow(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

/// Hover is only tracked on a pointer platform.
void _asMouseDesktop() {
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
}

Future<void> _hover(WidgetTester tester) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: Offset.zero);
  addTearDown(gesture.removePointer);
  await gesture.moveTo(tester.getCenter(find.byType(CarbonRecentSessionRow)));
  await tester.pump();
  await tester.pump();
}

/// Whether the contained row is currently revealing its actions cell. The
/// nearest Visibility is the row's own delete guard; the next one out is the
/// cell's hover reveal.
bool _actionsRevealed(WidgetTester tester) => tester
    .widget<Visibility>(
      find
          .ancestor(
            of: find.byType(CarbonButton),
            matching: find.byType(Visibility),
          )
          .at(1),
    )
    .visible;

void main() {
  _testRow('desktop row has no Ab widget and no separate status glyph', (
    tester,
  ) async {
    _asMouseDesktop();
    await _pump(tester, _row(_session()), width: 900);
    expect(find.text('Fix auth bug'), findsOneWidget);
    expect(find.text('BuildBox · antgrid'), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
    expect(find.byType(CarbonIconIndicator), findsNothing);
  });

  _testRow('the row is two lines at every width: time beside the name, '
      'origin below it', (tester) async {
    _asMouseDesktop();
    for (final width in [900.0, 380.0]) {
      await _pump(tester, _row(_session()), width: width);
      final name = find.text('Fix auth bug');
      final time = find.textContaining(' years ago');
      final origin = find.text('BuildBox · antgrid');
      // Centres, not tops: the name and the time are set in different type.
      expect(
        tester.getCenter(time).dy,
        moreOrLessEquals(tester.getCenter(name).dy, epsilon: 2),
        reason: 'time shares the name line at $width',
      );
      expect(
        tester.getTopLeft(origin).dy,
        greaterThan(tester.getBottomLeft(name).dy - 1),
        reason: 'origin sits below the name at $width',
      );
      expect(
        tester.getTopLeft(origin).dx,
        moreOrLessEquals(tester.getTopLeft(name).dx, epsilon: 1),
        reason: 'origin aligns under the name at $width',
      );
    }
  });

  _testRow('a custom launch command follows the origin on the second line', (
    tester,
  ) async {
    _asMouseDesktop();
    await _pump(
      tester,
      _row(_session(tool: null, command: 'npm run dev')),
      width: 900,
    );
    expect(find.text('npm run dev'), findsOneWidget);
    expect(
      tester.getCenter(find.text('npm run dev')).dy,
      moreOrLessEquals(
        tester.getCenter(find.text('BuildBox · antgrid')).dy,
        epsilon: 2,
      ),
    );
    expect(
      tester.getTopLeft(find.text('npm run dev')).dy,
      greaterThan(tester.getBottomLeft(find.text('Fix auth bug')).dy - 1),
    );
  });

  _testRow('group header drops what it already names', (tester) async {
    await _pump(
      tester,
      _row(_session()),
      width: 900,
      groupedBy: RecentGroupBy.machine,
    );
    expect(find.text('antgrid'), findsOneWidget);
    expect(find.text('BuildBox · antgrid'), findsNothing);
  });

  _testRow('accessible name carries the status word and the badges', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final container = await _pump(
      tester,
      _row(
        _session(approvalPolicy: 'bypass', checkoutKind: 'managed-worktree'),
      ),
      width: 900,
    );
    container
        .read(remoteSessionStatusProvider.notifier)
        .setLocalSessionStatuses({
          'uuidA.projRemote': {'s1': AgentWorkStatus.attention},
        });
    await tester.pump();
    expect(
      find.bySemanticsLabel(
        RegExp(
          r'^Fix auth bug, Needs you, [^,]+, BuildBox · antgrid, .*, bypasses approvals, own worktree$',
        ),
      ),
      findsOneWidget,
    );
    handle.dispose();
  });

  _testRow('delete keeps its width, is revealed on hover, then confirms', (
    tester,
  ) async {
    _asMouseDesktop();
    await _pump(tester, _row(_session()), width: 900);
    final before = tester.getTopLeft(find.byType(CarbonButton));
    expect(_actionsRevealed(tester), isFalse);

    await _hover(tester);
    expect(_actionsRevealed(tester), isTrue);
    expect(tester.getTopLeft(find.byType(CarbonButton)), before);

    await tester.tap(find.byType(CarbonButton));
    await tester.pumpAndSettle();
    expect(find.text('Delete session?'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
  });

  _testRow('a deleting row shows the spinner and offers no delete', (
    tester,
  ) async {
    _asMouseDesktop();
    await _pump(tester, _row(_session(deleting: true)), width: 900);
    expect(find.text('Deleting'), findsOneWidget);
    expect(find.byType(CarbonSpinner), findsOneWidget);
    await _hover(tester);
    final guard = tester.widget<Visibility>(
      find
          .ancestor(
            of: find.byType(CarbonButton),
            matching: find.byType(Visibility),
          )
          .first,
    );
    expect(guard.visible, isFalse);
  });

  _testRow('an armed local mark renders the same as the wire flag', (
    tester,
  ) async {
    final container = await _pump(tester, _row(_session()), width: 380);
    expect(find.text('Deleting'), findsNothing);
    container
        .read(sessionDeleteRequestsProvider.notifier)
        .arm(sessionDeleteKey('uuidA.projRemote', 's1'));
    await tester.pump();
    expect(find.text('Deleting'), findsOneWidget);
    expect(find.byType(CarbonSpinner), findsOneWidget);
  });

  _testRow('a custom command keeps its text and has no agent mark', (
    tester,
  ) async {
    await _pump(
      tester,
      _row(_session(tool: null, command: 'npm run dev')),
      width: 900,
    );
    expect(find.text('npm run dev'), findsOneWidget);
    expect(find.byType(AbAgentMark), findsNothing);
  });

  _testRow('touch always shows a 44pt delete target', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await _pump(tester, _row(_session()), width: 380);
    expect(_actionsRevealed(tester), isTrue);
    final size = tester.getSize(find.byType(CarbonButton));
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
  });

  group('recentOriginText drops what the group header names', () {
    const remote = RecentOrigin(
      isLocal: false,
      registrationId: 'm.p',
      projectId: 'p',
      machineUuid: 'm',
      projectName: 'api',
      deviceName: 'buildbox',
    );
    const local = RecentOrigin(
      isLocal: true,
      registrationId: 'p',
      projectId: 'p',
      machineUuid: null,
      projectName: 'api',
      deviceName: 'This device',
    );

    test('ungrouped and by status show both for a remote row', () {
      expect(recentOriginText(remote, null), 'buildbox · api');
      expect(recentOriginText(remote, RecentGroupBy.status), 'buildbox · api');
      expect(recentOriginText(local, RecentGroupBy.status), 'api');
    });

    test('by machine shows the project alone', () {
      expect(recentOriginText(remote, RecentGroupBy.machine), 'api');
      expect(recentOriginText(local, RecentGroupBy.machine), 'api');
    });

    test('by project shows the machine alone, nothing for local', () {
      expect(recentOriginText(remote, RecentGroupBy.project), 'buildbox');
      expect(recentOriginText(local, RecentGroupBy.project), isEmpty);
    });
  });

  // The seam the Recent list exists to carry: a status published on the live
  // map has to reach the dot on the row. The session is stopped on purpose —
  // the cache loads every session stopped, so a status that only survived
  // while running would pass and still be dead after a restart.
  _testRow('the status dot follows the live per-session status', (
    tester,
  ) async {
    final container = await _pump(tester, _row(_session()), width: 900);
    CarbonWorkStatusDot dot() =>
        tester.widget<CarbonWorkStatusDot>(find.byType(CarbonWorkStatusDot));
    expect(dot().status, AgentWorkStatus.done);

    for (final status in [
      AgentWorkStatus.working,
      AgentWorkStatus.attention,
      AgentWorkStatus.error,
      AgentWorkStatus.unread,
      AgentWorkStatus.done,
    ]) {
      container
          .read(remoteSessionStatusProvider.notifier)
          .setLocalSessionStatuses({
            'uuidA.projRemote': {'s1': status},
          });
      await tester.pump();
      expect(dot().status, status, reason: status.name);
    }
  });

  _testRow('the status dot hangs off the mark rather than sitting apart', (
    tester,
  ) async {
    await _pump(tester, _row(_session()), width: 900);
    final mark = tester.getRect(find.byType(AbAgentMark));
    final dot = tester.getRect(find.byType(CarbonWorkStatusDot));
    expect(dot.overlaps(mark), isTrue);
    expect(dot.center.dx, greaterThan(mark.center.dx));
    expect(dot.center.dy, greaterThan(mark.center.dy));
  });

  // With neither a tool nor a command there is nothing honest to name, and the
  // default agent's name would dress a guess as data.
  _testRow('an unidentified session names no agent at all', (tester) async {
    await _pump(tester, _row(_session(tool: null)), width: 900);
    expect(find.text('Fix auth bug'), findsOneWidget);
    expect(find.text('Claude Code'), findsNothing);
    expect(find.byType(AbAgentMark), findsNothing);
    expect(find.byType(CarbonWorkStatusDot), findsOneWidget);
  });

  // The row may belong to another machine that is offline: the catalog is all
  // there is to name its agent, and a key it does not carry must read honestly.
  _testRow('an agent no bridge has described wears its raw key', (
    tester,
  ) async {
    await _pump(
      tester,
      _row(_session(tool: 'kilo')),
      width: 900,
      overrides: [
        agentCatalogProvider.overrideWith(() => _SeededCatalog(const {})),
      ],
    );
    expect(
      tester
          .widgetList<CarbonTooltip>(find.byType(CarbonTooltip))
          .map((w) => w.message),
      contains('kilo'),
    );
    expect(find.text(AbAgentMark.monogram('kilo')), findsOneWidget);
  });

  _testRow('taking a row reports it through onOpened', (tester) async {
    var opened = 0;
    await _pump(
      tester,
      _row(_session()),
      width: 900,
      onOpened: () => opened++,
    );
    await tester.tap(find.text('Fix auth bug'));
    await tester.pump();
    expect(opened, 1);
  });

  // Opening a row would attach the workspace to a checkout that is going away.
  _testRow('a deleting row cannot be taken', (tester) async {
    _asMouseDesktop();
    var opened = 0;
    await _pump(
      tester,
      _row(_session(deleting: true)),
      width: 900,
      onOpened: () => opened++,
    );
    await tester.tap(find.text('Fix auth bug'), warnIfMissed: false);
    await tester.pump();
    expect(opened, 0);
  });
}
