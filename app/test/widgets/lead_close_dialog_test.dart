import 'dart:async';

import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_messages.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/lead_sidebar.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/services/lead_service.dart';
import 'package:antgrid/widgets/lead/lead_close_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/toast_host.dart';


class _FakeLead implements LeadService {
  _FakeLead(this.kept);

  final List<LeadKeptTask> kept;
  final sent = <String>[];
  final _notices = StreamController<LeadNotice>.broadcast();

  @override
  Stream<LeadNotice> get noticeStream => _notices.stream;

  @override
  Future<LeadResultMessage> request(
    String kind, [
    Map<String, Object?> fields = const {},
  ]) async {
    sent.add(kind);
    scheduleMicrotask(() => _notices.add(LeadClosedNotice(kept: kept)));
    return const LeadResultMessage(requestId: 'r', ok: true);
  }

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

const _member = ProjectMember(
  machineId: kLocalMachineKey,
  entryId: 'p1',
  projectId: 'p1',
  name: 'antgrid',
);

final _row = LeadSidebarRow(
  entryId: 'p1',
  view: const ProjectView(
    group: ProjectGroup(key: 'name:antgrid', name: 'antgrid', members: [_member]),
    members: [_member],
    machines: [],
    hasSessionsAnywhere: false,
    sessions: [],
    liveCount: 0,
    needsYouCount: 0,
  ),
  projectName: 'antgrid',
  summary: const LeadAdvertSummary(
    open: true,
    status: LeadRunStatus.running,
    tasks: 2,
    unfinished: 1,
    needsYou: 0,
  ),
);

Future<_FakeLead> _open(WidgetTester tester, List<LeadKeptTask> kept) async {
  final lead = _FakeLead(kept);
  late BuildContext ctx;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        projectSessionProvider('p1').overrideWith(
          (ref) async => _FakeSession(lead),
        ),
      ],
      child: MaterialApp(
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
  final container = ProviderScope.containerOf(ctx);
  unawaited(showLeadCloseFlow(
    ctx,
    container,
    entryId: _row.entryId,
    projectName: _row.projectName,
  ));
  await tester.pumpAndSettle();
  return lead;
}

void main() {
  testWidgets('Close the antgrid orchestrator? confirm sends close and lists what was kept',
      (tester) async {
    final lead = await _open(tester, const [
      LeadKeptTask(taskId: 't1', title: 'Rate limit', branches: ['feat/rate']),
    ]);
    expect(find.text('Close the antgrid orchestrator?'), findsOneWidget);
    await tester.tap(find.text(kLeadCloseConfirm));
    await tester.pumpAndSettle();
    expect(lead.sent, ['close']);
    expect(
      find.text(leadKept('Rate limit', const ['feat/rate'])),
      findsOneWidget,
    );
  });

  testWidgets('Keep it sends nothing', (tester) async {
    final lead = await _open(tester, const []);
    await tester.tap(find.text(kLeadCloseKeep));
    await tester.pumpAndSettle();
    expect(lead.sent, isEmpty);
  });

  testWidgets('nothing kept says Nothing unmerged was left.', (tester) async {
    await _open(tester, const []);
    await tester.tap(find.text(kLeadCloseConfirm));
    await tester.pumpAndSettle();
    expect(find.text(kLeadKeptNothing), findsOneWidget);
  });
}
