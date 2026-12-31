import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/project_catalog.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:antgrid/providers/lead_sidebar.dart';
import 'package:antgrid/providers/lead_summary.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/session_search.dart';
import 'package:antgrid/services/app_settings_service.dart'
    show showLeadSessionsProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart';

const _mac = 'mac';

ProjectMember _member(String machineId, String projectId, String name) =>
    ProjectMember(
      machineId: machineId,
      entryId: machineId == kLocalMachineKey ? projectId : '$machineId.$projectId',
      projectId: projectId,
      name: name,
    );

RecentSessionRow _row(
  ProjectMember m,
  String id, {
  String? role,
  String? leadTaskId,
  bool handedOver = false,
}) => RecentSessionRow(
  session: SessionEntry(
    id: id,
    name: 'session $id',
    createdAt: 0,
    lastUsedAt: 1,
    archived: false,
    running: true,
    role: role,
    leadTaskId: leadTaskId,
    leadHandedOver: handedOver,
  ),
  origin: RecentOrigin(
    isLocal: m.machineId == kLocalMachineKey,
    registrationId: m.entryId,
    projectId: m.projectId,
    machineUuid: m.machineId == kLocalMachineKey ? null : m.machineId,
    projectName: m.name,
    deviceName: m.machineId,
  ),
);

ProjectView _view(List<ProjectMember> members, {String name = 'antgrid'}) =>
    ProjectView(
      group: ProjectGroup(key: 'name:$name', name: name, members: members),
      members: members,
      machines: const [],
      hasSessionsAnywhere: false,
      sessions: const [],
      liveCount: 0,
      needsYouCount: 0,
    );

LeadAdvertSummary _summary({
  bool open = true,
  String? sessionId = 'lead-row',
  int tasks = 2,
  int unfinished = 1,
  int drafts = 0,
  int answered = 0,
  int needsYou = 0,
  List<LeadAdvertNeedsYouItem> items = const [],
}) => LeadAdvertSummary(
  open: open,
  status: LeadRunStatus.running,
  sessionId: sessionId,
  tasks: tasks,
  unfinished: unfinished,
  drafts: drafts,
  answered: answered,
  needsYou: needsYou,
  needsYouItems: items,
);

void main() {
  final local = _member(kLocalMachineKey, 'p1', 'antgrid');
  final remote = _member(_mac, 'p1', 'antgrid');
  final leadRow = _row(local, 'lead-row', role: 'lead');
  final oldLeadRow = _row(local, 'old-lead', role: 'lead');
  final worker = _row(local, 'worker', leadTaskId: 't1');
  final plain = _row(local, 'plain');

  ProviderContainer make({
    required List<RecentSessionRow> rows,
    Map<String, bool> support = const {kLocalMachineKey: true},
    bool show = false,
    List<ProjectView> views = const [],
    Map<String, LeadStateModel?> states = const {},
    bool tagSupported = true,
  }) {
    final c = ProviderContainer(
      overrides: [
        recentSessionsProvider.overrideWithValue(rows),
        machineLeadSupportProvider.overrideWithValue(support),
        showLeadSessionsProvider.overrideWithValue(show),
        inScopeProjectViewsProvider.overrideWithValue(views),
        leadSupportedForEntryProvider.overrideWith((ref, id) => tagSupported),
        machineDirectoryProvider.overrideWithValue([
          const MachineInfo(
            id: kLocalMachineKey,
            name: 'This PC',
            isLocal: true,
            online: true,
          ),
          const MachineInfo(id: _mac, name: 'Mac', isLocal: false, online: true),
        ]),
        for (final e in {
          for (final r in rows) r.origin.registrationId: null,
          ...states,
        }.entries)
          leadStateProvider(e.key).overrideWith((ref) => Stream.value(e.value)),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  List<String> listed(ProviderContainer c) => [
    for (final r in c.read(listedRecentSessionsProvider)) r.session.id,
  ];

  test('orchestrator-made sessions and orchestrator rows are hidden on an orchestrator-capable machine',
      () {
    final c = make(rows: [leadRow, worker, plain]);
    c.read(leadSummaryProvider.notifier).setLocal({'p1': _summary()});
    expect(listed(c), ['plain']);
  });

  test('the same rows are listed from a machine without orchestrator support', () {
    final c = make(
      rows: [leadRow, worker, plain],
      support: const {kLocalMachineKey: false},
    );
    expect(listed(c), ['lead-row', 'worker', 'plain']);
    expect(c.read(listedRecentSessionsProvider), same(c.read(recentSessionsProvider)));
  });

  test('orchestrator-made rows stay hidden while the machine support is unknown', () {
    final c = make(rows: [leadRow, worker, plain], support: const {});
    expect(listed(c), ['plain']);
  });

  test("show orchestrator's sessions lists workers but never the current orchestrator row",
      () {
    final c = make(rows: [leadRow, oldLeadRow, worker, plain], show: true);
    c.read(leadSummaryProvider.notifier).setLocal({'p1': _summary()});
    expect(listed(c), ['old-lead', 'worker', 'plain']);
  });

  test('a cold project hides every orchestrator row even with the setting on', () {
    final c = make(
      rows: [leadRow, oldLeadRow, worker, plain],
      show: true,
      states: {'p1': null},
    );
    expect(listed(c), ['worker', 'plain']);
  });

  test('a handed-over session stays listed and keeps its task tag', () async {
    final held = _row(local, 'held', leadTaskId: 't1', handedOver: true);
    final c = make(
      rows: [held, worker, plain],
      states: {'p1': leadStateFixture()},
    );
    expect(listed(c), ['held', 'plain']);
    final tag = sessionLeadTagProvider((entryId: 'p1', session: held.session));
    final sub = c.listen(tag, (_, _) {});
    addTearDown(sub.close);
    await c.read(leadStateProvider('p1').future);
    expect(sub.read(), leadForTask('Rate limit on relay hello'));
  });

  test('search still finds a hidden worker', () {
    final c = make(rows: [worker, plain]);
    c.read(sessionSearchQueryProvider.notifier).set('worker');
    expect(listed(c), ['plain']);
    expect(
      c.read(sessionSearchResultsProvider).map((r) => r.session.id),
      ['worker'],
    );
  });

  test('two machines give two ORCHESTRATORS rows with machine labels', () {
    final view = _view([local, remote]);
    final c = make(
      rows: const [],
      support: const {kLocalMachineKey: true, _mac: true},
      views: [view],
    );
    c.read(leadSummaryProvider.notifier)
      ..setLocal({'p1': _summary()})
      ..setMachine('$_mac.', {'$_mac.p1': _summary(tasks: 5)});
    final rows = c.read(leadRowsProvider);
    expect(rows.map((r) => r.entryId), unorderedEquals(['p1', '$_mac.p1']));
    expect(rows.map((r) => r.machineLabel).toSet(), {'This PC', 'Mac'});
  });

  test('an orchestrator in one copy of a merged project is named after its own folder', () {
    final copy = _member(kLocalMachineKey, 'p2', 'antgrid-copy');
    final c = make(rows: const [], views: [_view([local, copy])]);
    c.read(leadSummaryProvider.notifier).setLocal({
      'p2': _summary(
        needsYou: 1,
        items: const [
          LeadAdvertNeedsYouItem(taskId: null, title: '', question: 'Q?', since: 1),
        ],
      ),
    });
    expect(c.read(leadRowsProvider).single.projectName, 'antgrid-copy');
    expect(c.read(leadNeedsYouProvider).single.projectName, 'antgrid-copy');
  });

  test('a finished orchestrator stays listed and sorts after unfinished ones', () {
    final other = _member(kLocalMachineKey, 'p2', 'zeta');
    final c = make(
      rows: const [],
      views: [
        _view([local]),
        _view([other], name: 'zeta'),
      ],
    );
    c.read(leadSummaryProvider.notifier).setLocal({
      'p1': _summary(unfinished: 0, tasks: 2),
      'p2': _summary(),
    });
    final rows = c.read(leadRowsProvider);
    expect(rows.map((r) => r.entryId), ['p2', 'p1']);
    expect(rows.last.summary.finished, isTrue);
    expect(rows.last.machineLabel, isNull);
  });

  test('a closed orchestrator that still holds a draft keeps its row', () {
    final c = make(rows: const [], views: [_view([local])]);
    c.read(leadSummaryProvider.notifier).setLocal({
      'p1': _summary(open: false, tasks: 0, unfinished: 0, drafts: 1),
    });
    expect(c.read(leadRowsProvider).map((r) => r.entryId), ['p1']);
    c.read(leadSummaryProvider.notifier).setLocal({
      'p1': _summary(open: false, tasks: 0, unfinished: 0),
    });
    expect(c.read(leadRowsProvider), isEmpty);
  });

  test('a closed orchestrator with an answer to read keeps its row', () {
    final c = make(rows: const [], views: [_view([local])]);
    c.read(leadSummaryProvider.notifier).setLocal({
      'p1': _summary(open: false, tasks: 0, unfinished: 0, answered: 1),
    });
    expect(c.read(leadRowsProvider).map((r) => r.entryId), ['p1']);
  });

  test('leadNeedsYouProvider names the task and the orchestrator-level item', () {
    final c = make(rows: const [], views: [_view([local])]);
    c.read(leadSummaryProvider.notifier).setLocal({
      'p1': _summary(
        needsYou: 2,
        items: const [
          LeadAdvertNeedsYouItem(
            taskId: 't1',
            title: 'Rate limit',
            question: 'Migrate?',
            since: 5,
          ),
          LeadAdvertNeedsYouItem(
            taskId: null,
            title: '',
            question: 'Restart?',
            since: 9,
          ),
        ],
      ),
    });
    final items = c.read(leadNeedsYouProvider);
    expect(items.map((i) => i.since), [9, 5]);
    expect(items.first.taskId, isNull);
    expect(items.last.title, 'Rate limit');
    expect(items.last.projectName, 'antgrid');
  });

  test('sessionLeadTagProvider falls back while the task is unknown', () async {
    final c = make(rows: const [], states: {'p1': leadStateFixture()});
    final key = (entryId: 'p1', session: worker.session);
    final sub = c.listen(sessionLeadTagProvider(key), (_, _) {});
    addTearDown(sub.close);
    expect(sub.read(), kLeadForTaskUnknown);
    await c.read(leadStateProvider('p1').future);
    expect(sub.read(), leadForTask('Rate limit on relay hello'));
    expect(
      c.read(sessionLeadTagProvider((entryId: 'p1', session: plain.session))),
      isNull,
    );
  });

  test('sessionLeadTagProvider says nothing on an unsupported machine', () {
    final c = make(
      rows: const [],
      states: {'p1': leadStateFixture()},
      tagSupported: false,
    );
    expect(
      c.read(sessionLeadTagProvider((entryId: 'p1', session: worker.session))),
      isNull,
    );
  });

  test('sessionLeadTagProvider is released once nothing listens', () async {
    final c = make(rows: const [], states: {'p1': leadStateFixture()});
    final key = (entryId: 'p1', session: worker.session);
    c.listen(sessionLeadTagProvider(key), (_, _) {}).close();
    await Future<void>.delayed(Duration.zero);
    expect(c.exists(sessionLeadTagProvider(key)), isFalse);
  });
}
