import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/open_lead.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/project_catalog.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/pending_lead_task.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/services/lead_service.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';
import 'lead_fixtures.dart';

class _FakeLead implements LeadService {
  _FakeLead(this.currentState);

  @override
  final LeadStateModel? currentState;

  @override
  Stream<LeadStateModel> get stateStream => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements ProjectSession {
  _FakeSession(this.leadService);

  @override
  final LeadService leadService;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

RecentSessionRow _leadRow() => const RecentSessionRow(
  session: SessionEntry(
    id: 's-lead',
    name: 'lead',
    createdAt: 0,
    lastUsedAt: 1,
    archived: false,
    running: true,
    role: 'lead',
  ),
  origin: RecentOrigin(
    isLocal: true,
    registrationId: 'p',
    projectId: 'p',
    machineUuid: null,
    projectName: 'antgrid',
    deviceName: 'here',
  ),
);

Future<({BuildContext context, ProviderContainer container})> _pump(
  WidgetTester tester,
  List<Override> overrides,
) async {
  late BuildContext ctx;
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: ThemeData.dark().copyWith(
          extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
        ),
        builder: appToastHostBuilder,
        home: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return (context: ctx, container: ProviderScope.containerOf(ctx));
}

List<Override> _overrides(LeadStateModel? state, {bool withRow = true}) => [
  projectSessionProvider('p').overrideWith(
    (ref) async => _FakeSession(_FakeLead(state)),
  ),
  recentSessionsProvider.overrideWithValue(withRow ? [_leadRow()] : const []),
];

void main() {
  testWidgets('openLeadChat opens the lead row and leaves the task pending',
      (tester) async {
    final opened = <String>[];
    final h = await _pump(tester, _overrides(leadStateFixture()));
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      taskId: 't1',
      openRow: (_, _, row) async => opened.add(row.session.id),
    );
    expect(ok, isTrue);
    expect(opened, ['s-lead']);
    expect(
      h.container.read(pendingLeadTaskProvider),
      const PendingLeadTask(entryId: 'p', sessionId: 's-lead', taskId: 't1'),
    );
  });

  testWidgets('openLeadChat returns false without a lead', (tester) async {
    final opened = <String>[];
    final h = await _pump(
      tester,
      _overrides(leadStateFixture(hasLead: false)),
    );
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      openRow: (_, _, row) async => opened.add(row.session.id),
    );
    expect(ok, isFalse);
    expect(opened, isEmpty);
    expect(h.container.read(pendingLeadTaskProvider), isNull);
  });

  testWidgets('openLeadChat opens the row of a closed lead', (tester) async {
    final opened = <String>[];
    final h = await _pump(
      tester,
      _overrides(
        leadStateFixture(
          lead: {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': 'closed',
            'concurrency': 3,
          },
        ),
      ),
    );
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      openRow: (_, _, row) async => opened.add(row.session.id),
    );
    expect(ok, isTrue);
    expect(opened, ['s-lead']);
  });

  testWidgets('a second Open lead still navigates', (tester) async {
    var opens = 0;
    final h = await _pump(tester, _overrides(leadStateFixture()));
    for (var i = 0; i < 2; i++) {
      expect(
        await openLeadChat(
          h.context,
          h.container,
          entryId: 'p',
          openRow: (_, _, _) async => opens++,
        ),
        isTrue,
      );
    }
    expect(opens, 2);
  });

  testWidgets(
    'openLeadOrFirstRun points the composer and selects the Lead tab when no lead is open',
    (tester) async {
      const member = ProjectMember(
        machineId: kLocalMachineKey,
        entryId: 'p',
        projectId: 'p',
        name: 'antgrid',
      );
      final view = ProjectView(
        group: const ProjectGroup(
          key: 'name:antgrid',
          name: 'antgrid',
          members: [member],
        ),
        members: const [member],
        machines: const [
          MachineInfo(
            id: kLocalMachineKey,
            name: 'here',
            isLocal: true,
            online: true,
          ),
        ],
        hasSessionsAnywhere: false,
        sessions: const [],
        liveCount: 0,
        needsYouCount: 0,
      );
      useInMemoryPrefs();
      final stores = (await tester.runAsync(buildTestStoreOverrides))!;
      addTearDown(() => tester.runAsync(stores.close));
      final h = await _pump(tester, [
        ..._overrides(null),
        ...stores.overrides,
        pickerSourcesProvider.overrideWithValue(const [
          PickerSource(
            id: 'local',
            label: 'This device',
            isLocal: true,
            projects: [],
          ),
        ]),
      ]);
      await openLeadOrFirstRun(h.context, h.container, view, entryId: 'p');
      expect(h.container.read(selectedTargetProjectProvider)?.id, 'p');
      expect(h.container.read(newSessionLeadTabProvider), isTrue);
      expect(
        h.container.read(workbenchSurfaceProvider),
        WorkbenchSurface.newSession,
      );
    },
  );
}
