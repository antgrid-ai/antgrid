import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/app_toast.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_state.dart' show LeadRunStatus;
import 'package:antgrid/providers/lead.dart' show machineAgentDescriptorsProvider;
import 'package:antgrid/providers/lead_hand_over.dart';
import 'package:antgrid/providers/lead_summary.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/screens/leads_screen.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';

// A remote machine, so the rows read no local project store for folders.
const _machine = 'm2';

ProjectMember _member(String id) =>
    ProjectMember(machineId: _machine, entryId: id, projectId: id, name: id);

LeadAdvertSummary _summary({
  bool open = true,
  LeadRunStatus status = LeadRunStatus.running,
  String? tool = 'claude',
  int tasks = 2,
  int needsYou = 0,
}) => LeadAdvertSummary(
  open: open,
  status: status,
  tool: tool,
  tasks: tasks,
  unfinished: tasks,
  needsYou: needsYou,
);

const _claude = AgentDescriptor(
  tool: 'claude',
  label: 'Claude',
  chatCapable: true,
  leadCapable: true,
);
const _codex = AgentDescriptor(
  tool: 'codex',
  label: 'Codex',
  chatCapable: true,
  leadCapable: true,
);
const _gemini = AgentDescriptor(
  tool: 'gemini',
  label: 'Gemini',
  chatCapable: true,
  leadCapable: false,
  leadUnavailable: 'not_yet',
);

Future<ProviderContainer> _container({
  List<String> projects = const ['alpha', 'beta', 'gamma'],
  Map<String, LeadAdvertSummary> summaries = const {},
  List<AgentDescriptor> agents = const [_claude, _codex, _gemini],
}) async {
  final prefs = await openAppSettingsPrefs();
  final container = ProviderContainer(
    overrides: [
      appSettingsServiceProvider.overrideWith(
        () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
      ),
      projectGroupsProvider.overrideWithValue([
        for (final p in projects)
          ProjectGroup(key: 'name:$p', name: p, members: [_member(p)]),
      ]),
    ],
  );
  addTearDown(container.dispose);
  container.read(leadSummaryProvider.notifier).setMachine(_machine, summaries);
  container
      .read(machineAgentDescriptorsProvider.notifier)
      .setMachine(_machine, agents);
  return container;
}

Future<void> _pumpRow(
  WidgetTester tester,
  ProviderContainer container,
  String entryId,
) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final row = container
      .read(leadsScreenRowsProvider(_machine))
      .firstWhere((r) => r.entryId == entryId);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: AbCarbonScope(
          child: AppToastHost(
            child: Scaffold(
              body: LeadsProjectRow(row: row, machineKey: _machine, wide: true),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  setUp(useInMemoryPrefs);

  group('rows', () {
    test('an orchestrator that needs you comes first, then open orchestrators, then by name', () async {
      final container = await _container(
        projects: const ['delta', 'alpha', 'gamma', 'beta'],
        summaries: {
          'gamma': _summary(),
          'delta': _summary(needsYou: 1),
          'beta': _summary(open: false),
        },
      );
      expect(
        container.read(leadsScreenRowsProvider(_machine)).map((r) => r.entryId),
        ['delta', 'gamma', 'alpha', 'beta'],
      );
    });

    test("another machine's projects are not listed", () async {
      final container = await _container(projects: const ['alpha']);
      expect(container.read(leadsScreenRowsProvider('other')), isEmpty);
    });
  });

  test('the state word', () {
    expect(leadsStateWord(_summary(open: false)), kLeadsNoLead);
    expect(leadsStateWord(_summary(needsYou: 2)), kLeadStateNeedsYou);
    expect(
      leadsStateWord(_summary(status: LeadRunStatus.paused)),
      kLeadStatePaused,
    );
    expect(leadsStateWord(_summary()), kLeadStateWorking);
    expect(leadsStateWord(_summary(tasks: 0)), kLeadRowNoOpenTasks);
  });

  testWidgets('an open orchestrator links from the name and names its tool', (
    tester,
  ) async {
    final container = await _container(
      summaries: {'alpha': _summary(tool: 'codex')},
    );
    await _pumpRow(tester, container, 'alpha');
    expect(find.text('Open'), findsNothing);
    expect(find.byType(CarbonLink), findsOneWidget);
    expect(
      find.descendant(of: find.byType(CarbonLink), matching: find.text('alpha')),
      findsOneWidget,
    );
    expect(find.byType(CarbonButton), findsNothing);
    expect(find.text(leadsLeadCell(kLeadStateWorking, 'Codex')), findsOneWidget);
    expect(find.textContaining('Start with'), findsNothing);
  });

  testWidgets('no orchestrator offers Start with the first capable tool', (
    tester,
  ) async {
    final container = await _container();
    await _pumpRow(tester, container, 'alpha');
    expect(find.text(leadsStartWith('Claude')), findsOneWidget);
    expect(find.text('Open'), findsNothing);
  });

  testWidgets('Start remembers the tool last picked', (tester) async {
    final container = await _container();
    await container
        .read(appSettingsServiceProvider.notifier)
        .setLastLeadTool('codex');
    await _pumpRow(tester, container, 'alpha');
    expect(find.text(leadsStartWith('Codex')), findsOneWidget);
  });

  testWidgets('other tools sit in a vertical-dots menu that starts them', (
    tester,
  ) async {
    final container = await _container();
    await _pumpRow(tester, container, 'alpha');
    expect(find.bySemanticsLabel(kLeadsMoreStartOptions), findsOneWidget);
    expect(find.byType(CarbonOverflowMenu), findsOneWidget);
    await tester.tap(find.bySemanticsLabel(kLeadsMoreStartOptions).first);
    await tester.pumpAndSettle();
    expect(find.text(leadsStartWith('Codex')), findsOneWidget);
    // Claude is the button's own tool and Gemini cannot be a Lead.
    expect(find.text(leadsStartWith('Gemini')), findsNothing);
    // One match is the button's own; a Claude menu entry would make two.
    expect(find.text(leadsStartWith('Claude')), findsOneWidget);

    await tester.tap(find.text(leadsStartWith('Codex')));
    await tester.pump(const Duration(seconds: 11));
    await tester.pump();
    // No lead service is wired in this rig, so a started request surfaces as
    // the unreachable toast, which only _start(tool) produces.
    expect(find.text(kLeadCouldNotReach), findsOneWidget);
  });

  testWidgets('no menu when there is no other tool', (tester) async {
    final container = await _container(agents: const [_claude, _gemini]);
    await _pumpRow(tester, container, 'alpha');
    expect(find.text(leadsStartWith('Claude')), findsOneWidget);
    expect(find.byType(CarbonOverflowMenu), findsNothing);
    expect(find.bySemanticsLabel(kLeadsMoreStartOptions), findsNothing);
  });

  testWidgets('a project a session waits for comes first and can let it go', (
    tester,
  ) async {
    final container = await _container(
      summaries: {'alpha': _summary(needsYou: 1)},
    );
    final attached = leadAttachedSessionProvider('gamma');
    container.read(attached.notifier).attach('s1', 'Login fix');
    Iterable<String> order() => container
        .read(leadsScreenRowsProvider(_machine))
        .map((r) => r.entryId);
    expect(order(), ['gamma', 'alpha', 'beta']);

    await _pumpRow(tester, container, 'gamma');
    expect(find.text(leadHandOverStartFirst('Login fix')), findsOneWidget);
    expect(find.text(leadsStartWith('Claude')), findsOneWidget);
    await tester.tap(find.bySemanticsLabel(kLeadHandOverRemoveAria));
    await tester.pump();
    expect(find.text(leadHandOverStartFirst('Login fix')), findsNothing);
    expect(container.read(attached), isNull);
    expect(order(), ['alpha', 'beta', 'gamma']);
  });
}
