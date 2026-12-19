import 'dart:convert';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_open_cards.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/lead/lead_confirm_card.dart';
import 'package:antgrid/widgets/lead/lead_issue_link.dart';
import 'package:antgrid/widgets/lead/lead_task_card_row.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:antgrid/widgets/file_download.dart';
import 'package:antgrid/widgets/file_viewer_router.dart';
import 'package:antgrid/widgets/lead/lead_waiting_on_you.dart';
import 'package:antgrid/widgets/viewer_header.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Finder _link(String label) =>
    find.byWidgetPredicate((w) => w is CarbonLink && w.label == label);

Future<void> _pumpWidget(
  WidgetTester tester,
  Widget child, {
  required List<Override> overrides,
  bool phone = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone ? const Size(390, 900) : const Size(1000, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: phone ? 390 : 600,
                height: 880,
                child: SingleChildScrollView(child: child),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pumpPanel(
  WidgetTester tester, {
  required Map<String, Object?> task,
  Map<String, Object?>? detailPatch,
  List<Map<String, Object?>>? sent,
  LeadOutcome Function(Map<String, Object?>)? reply,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1000, 900);
  addTearDown(tester.view.reset);
  final state = leadStateFixture(
    tasks: [task],
    approvals: const [],
    needsYou: const [],
    workers: [leadWorkerJson()],
  );
  final detail = LeadTaskDetailModel.fromJson(
    Map<String, dynamic>.from({...leadDetailJson(), ...?detailPatch}),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(
        state: state,
        details: {'t1': detail},
        sentLog: sent,
        reply: reply,
      ),
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 500,
                height: 880,
                child: LeadTaskPanel(
                  taskId: 't1',
                  sheet: false,
                  onClose: () {},
                  onAnswer: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('waiting on you', () {
    testWidgets('draws nothing while no card is open', (tester) async {
      final state = leadStateFixture(
        tasks: [leadTaskJson('t1')],
        approvals: const [],
        needsYou: const [],
      );
      await _pumpWidget(
        tester,
        LeadWaitingOnYou(state: state),
        overrides: leadTestOverrides(state: state),
      );
      expect(find.textContaining('Waiting on you'), findsNothing);
    });

    testWidgets('lists open cards under their task and names one on tap', (
      tester,
    ) async {
      final state = leadStateFixture(
        tasks: [leadTaskJson('t1', title: 'Rate limit')],
        approvals: [leadApprovalJson(goalId: null)],
        needsYou: [leadNeedsYouJson(approvalId: 'a1')],
      );
      late ProviderContainer container;
      await _pumpWidget(
        tester,
        Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return LeadWaitingOnYou(state: state);
          },
        ),
        overrides: leadTestOverrides(state: state),
      );
      expect(find.text(leadWaitingOnYouTitle(1)), findsOneWidget);
      expect(find.text('Rate limit'), findsOneWidget);
      final card = leadOpenCards(state).single.cards.single;
      await tester.tap(find.byType(CarbonInteraction).first);
      await tester.pump();
      expect(container.read(leadRevealCardProvider), card.key);
    });
  });

  group('project folder tasks', () {
    testWidgets('the draft says where it works and offers no base picker', (
      tester,
    ) async {
      final json = {...leadDraftJson(withBase: false), 'noBranch': true};
      final state = leadStateFixture(tasks: [json]);
      final sent = <Map<String, Object?>>[];
      await _pumpWidget(
        tester,
        LeadConfirmCard(task: state.tasks.single, full: true),
        overrides: leadTestOverrides(state: state, sentLog: sent),
      );
      expect(find.text(kLeadNoBranchDraft), findsOneWidget);
      expect(_link(kLeadChangeBase), findsNothing);
      final start = find.byWidgetPredicate(
        (w) => w is CarbonButton && w.label == kLeadStart,
      );
      expect(tester.widget<CarbonButton>(start).onPressed, isNotNull);
    });

    testWidgets('a project task has no diff to open when done', (tester) async {
      await _pumpPanel(
        tester,
        task: {
          ...leadTaskJson('t1', state: 'done', finishedAt: leadAt(12, 0)),
          'noBranch': true,
        },
      );
      expect(find.text(kLeadNoBranchTag), findsOneWidget);
      expect(_link(kLeadOpenTheDiff), findsNothing);
    });
  });

  group('evidence', () {
    final goals = [
      {
        ...leadGoalJson('t1-g1', state: 'done'),
        'evidence': [
          {
            'id': 'e1',
            'name': 'run.log',
            'cited': 'out/run.log',
            'bytes': 2048,
            'mediaType': 'text/plain',
            'at': 1,
          },
        ],
        'evidenceCount': 1,
        'proof': {'kind': 'report'},
        'addedAt': leadAt(10, 2),
        'quote': 'q',
        'sourceMessageId': 'm-t1',
        'addedAfterStart': false,
        'dependsOn': const <String>[],
      },
      {
        ...leadGoalJson('t1-g2', state: 'active'),
        'needsEvidence': true,
        'proof': {'kind': 'report'},
        'addedAt': leadAt(10, 2),
        'quote': 'q',
        'sourceMessageId': 'm-t1',
        'addedAfterStart': false,
        'dependsOn': const <String>[],
      },
    ];

    testWidgets('a done goal lists its files and an open one asks for a file', (
      tester,
    ) async {
      await _pumpPanel(
        tester,
        task: leadTaskJson('t1', m: 2),
        detailPatch: {'goals': goals},
      );
      expect(find.text('run.log · 2.0 KB'), findsOneWidget);
      expect(find.text(kLeadNeedsFile), findsOneWidget);
    });

    testWidgets('opening a file that is gone says why in the dialog', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await _pumpPanel(
        tester,
        task: leadTaskJson('t1', m: 2),
        detailPatch: {'goals': goals},
        sent: sent,
        reply: (a) => a['kind'] == LeadActionKind.getEvidence
            ? const LeadRefused('EVIDENCE_NOT_FOUND')
            : const LeadOk({}),
      );
      await tester.tap(find.text('run.log · 2.0 KB'));
      await tester.pumpAndSettle();
      expect(find.text(kLeadEvidenceNotFound), findsOneWidget);
      expect(
        sent.where((a) => a['kind'] == LeadActionKind.getEvidence),
        isNotEmpty,
      );
    });

    testWidgets('an opened file shows no project path to copy', (tester) async {
      await _pumpPanel(
        tester,
        task: leadTaskJson('t1', m: 2),
        detailPatch: {'goals': goals},
        reply: (a) => a['kind'] == LeadActionKind.getEvidence
            ? LeadOk({
                'name': 'run.log',
                'mediaType': 'text/plain',
                'size': 5,
                'offset': 0,
                'data': base64Encode(utf8.encode('hello')),
                'eof': true,
              })
            : const LeadOk({}),
      );
      await tester.tap(find.text('run.log · 2.0 KB'));
      await tester.pumpAndSettle();
      expect(find.byType(FileViewerRouter), findsOneWidget);
      expect(find.byType(ViewerPathBreadcrumb), findsNothing);
      expect(find.byType(FileDownloadButton), findsOneWidget);
    });
  });

  group('tracker links', () {
    testWidgets('the link opens its exact address and shows it first', (
      tester,
    ) async {
      final opened = <String>[];
      await _pumpWidget(
        tester,
        LeadIssueLink(
          link: const LeadTodoLink(
            url: 'https://linear.app/acme/issue/ENG-12',
            label: 'ENG-12',
          ),
          open: (_, url) async => opened.add(url),
        ),
        overrides: const [],
      );
      expect(find.text('https://linear.app/acme/issue/ENG-12'), findsOneWidget);
      expect(find.text(kLeadFromTracker), findsOneWidget);
      await tester.tap(_link(kLeadOpenIssue));
      await tester.pump();
      expect(opened, ['https://linear.app/acme/issue/ENG-12']);
    });

    testWidgets('a long address is painted whole, never cut', (tester) async {
      const url =
          'https://linear.app.issues.acme-tracker-mirror.example.net/acme/issue/ENG-12';
      await _pumpWidget(
        tester,
        LeadIssueLink(
          link: const LeadTodoLink(url: url, label: 'ENG-12'),
          open: (_, _) async {},
        ),
        overrides: const [],
      );
      final text = tester.widget<Text>(find.text(url));
      expect(text.maxLines, isNull);
      expect(text.overflow, isNull);
    });

    testWidgets('a non-web address is refused, not opened', (tester) async {
      final opened = <String>[];
      await _pumpWidget(
        tester,
        LeadIssueLink(
          link: const LeadTodoLink(url: 'file:///etc/passwd'),
          open: (_, url) async => opened.add(url),
        ),
        overrides: const [],
      );
      await tester.tap(_link(kLeadOpenIssue));
      await tester.pump();
      expect(opened, isEmpty);
    });
  });

  group('held tasks and wakes', () {
    testWidgets('pausing offers a reason and sends it', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _pumpPanel(
        tester,
        task: leadTaskJson('t1'),
        sent: sent,
      );
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is CarbonButton && w.label == kLeadPause,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(kLeadPauseTaskHelp), findsOneWidget);
      await tester.enterText(find.byType(EditableText).last, '  the   design  ');
      await tester.tap(find.text(kLeadPause).last);
      await tester.pumpAndSettle();
      expect(sent, [
        {
          'kind': LeadActionKind.pauseTask,
          'taskId': 't1',
          'waitingOn': 'the design',
        },
      ]);
    });

    testWidgets('pausing with no reason sends none', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _pumpPanel(tester, task: leadTaskJson('t1'), sent: sent);
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is CarbonButton && w.label == kLeadPause,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(kLeadPause).last);
      await tester.pumpAndSettle();
      expect(sent, [
        {'kind': LeadActionKind.pauseTask, 'taskId': 't1'},
      ]);
    });

    testWidgets('a paused task shows what it waits on', (tester) async {
      await _pumpPanel(
        tester,
        task: {
          ...leadTaskJson('t1', state: 'paused'),
          'waitingOn': 'the design',
        },
      );
      expect(find.text(leadWaitingOnLine('the design')), findsOneWidget);
    });

    testWidgets('the wake line can be cancelled', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _pumpPanel(
        tester,
        task: leadTaskJson('t1', wake: leadWakeJson()),
        sent: sent,
      );
      await tester.tap(_link(kLeadCancelWake));
      await tester.pump();
      expect(sent, [
        {'kind': LeadActionKind.cancelWake, 'taskId': 't1'},
      ]);
    });

    testWidgets('the task card row cancels the wake too', (tester) async {
      final sent = <Map<String, Object?>>[];
      final state = leadStateFixture(
        tasks: [leadTaskJson('t1', wake: leadWakeJson())],
        approvals: const [],
        needsYou: const [],
      );
      await _pumpWidget(
        tester,
        LeadTaskCardRow(
          task: state.tasks.single,
          kind: LeadTaskRowKind.card,
          state: state,
          onOpenTask: (_) {},
          onReply: (_) {},
        ),
        overrides: leadTestOverrides(state: state, sentLog: sent),
      );
      await tester.tap(_link(kLeadCancelWake));
      await tester.pump();
      expect(sent, [
        {'kind': LeadActionKind.cancelWake, 'taskId': 't1'},
      ]);
    });
  });
}
