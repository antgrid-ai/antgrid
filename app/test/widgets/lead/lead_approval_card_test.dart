import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/lead/lead_approval_card.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/prefs_test_mock.dart';
import '../../helpers/pump_until.dart';
import '../../lead/lead_fixtures.dart';


Future<void> _pump(
  WidgetTester tester, {
  Map<String, Object?>? approval,
  bool noBranch = false,
  List<Map<String, Object?>>? workers,
  bool phone = false,
  bool inPanel = false,
  List<Map<String, Object?>>? sent,
  Future<void>? gate,
}) async {
  useInMemoryPrefs();
  final prefs = await openAppSettingsPrefs();
  final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1000, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = noBranch
      ? leadStateFixture(
          tasks: [
            for (final t in leadStoryTasks())
              t['id'] == 't1' ? {...t, 'noBranch': true} : t,
          ],
        )
      : leadStateFixture(workers: workers);
  final a = LeadApprovalModel.fromJson(
    Map<String, dynamic>.from(approval ?? leadApprovalJson()),
  )!;
  final task = a.taskId == null
      ? null
      : state.tasks.firstWhere((t) => t.id == a.taskId);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appSettingsServiceProvider.overrideWith(() => service),
        ...leadTestOverrides(state: state, sentLog: sent, gate: gate),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Consumer(
              builder: (context, ref, _) {
                return SingleChildScrollView(
                  child: LeadApprovalCard(
                    approval: a,
                    task: task,
                    inPanel: inPanel,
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
}

void main() {
  testWidgets('Approve once spins while sending and sends once', (tester) async {
    final sent = <Map<String, Object?>>[];
    final gate = Completer<void>();
    await _pump(tester, sent: sent, gate: gate.future);
    Finder button(String label) => find.byWidgetPredicate(
      (w) => w is CarbonButton && w.label == label,
    );
    CarbonButton widget(String label) =>
        tester.widget<CarbonButton>(button(label));

    await tester.tap(button(kLeadApproveOnce));
    await tester.pump();
    expect(widget(kLeadApproveOnce).busy, isTrue);
    expect(widget(kLeadDeny).onPressed, isNull);
    await tester.tap(button(kLeadApproveOnce));
    await tester.pump();
    expect(sent, hasLength(1));

    gate.complete();
    await tester.pumpUntil(
      () => !widget(kLeadApproveOnce).busy,
      reason: 'the approval to finish',
    );
  });

  testWidgets("the orchestrator's own request names the orchestrator and the project folder", (
    tester,
  ) async {
    await _pump(
      tester,
      approval: leadApprovalJson(
        taskId: null,
        goalId: null,
        kind: 'lead_prompt',
      ),
    );
    expect(find.text(kLeadNeedsYouLead), findsOneWidget);
    expect(find.text(kLeadApprovalWhereLead), findsOneWidget);
    expect(find.textContaining('Holds up'), findsNothing);
    expect(find.text('Deny'), findsOneWidget);
    expect(find.text('Approve once'), findsOneWidget);
  });

  testWidgets('an orchestrator request gets the orchestrator question', (
    tester,
  ) async {
    final json = leadApprovalJson(
      taskId: null,
      goalId: null,
      kind: 'lead_prompt',
    );
    await _pump(tester, approval: json);
    expect(find.text(kLeadApprovalLeadQuestion), findsOneWidget);
  });

  testWidgets('a worker request with no goal is never headed Merge in the panel', (
    tester,
  ) async {
    await _pump(tester, approval: leadApprovalJson(goalId: null), inPanel: true);
    expect(find.textContaining('Merge'), findsNothing);
  });

  testWidgets('Approve is left of Deny and both share a row', (tester) async {
    await _pump(tester);
    final deny = tester.getRect(find.text('Deny'));
    final approve = tester.getRect(find.text('Approve once'));
    expect(approve.right, lessThan(deny.left));
    expect((deny.center.dy - approve.center.dy).abs(), lessThan(4));
  });

  testWidgets('Approve once sends the one-time decision', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    expect(find.text('Approve once'), findsOneWidget);
    expect(find.text('Approve for this task'), findsNothing);
    await tester.tap(find.text('Approve once'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(sent.single['decision'], 'approve_once');
  });

  testWidgets('Deny asks for an optional reason and sends it with the deny', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(find.text('Deny'));
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.text('Approve once'), findsNothing);
    await tester.enterText(find.byType(EditableText), 'open a pull request instead');
    await tester.tap(find.text('Deny'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(sent.single['decision'], 'deny');
    expect(sent.single['note'], 'open a pull request instead');
  });

  testWidgets('Deny with an empty reason sends no note, and Cancel brings the buttons back', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(find.text('Deny'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(find.text('Approve once'), findsOneWidget);
    await tester.tap(find.text('Deny'));
    await tester.pump();
    await tester.tap(find.text('Deny'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(sent.single['decision'], 'deny');
    expect(sent.single.containsKey('note'), isFalse);
  });

  testWidgets('a hard line shows a single Approve once', (tester) async {
    await _pump(
      tester,
      approval: leadApprovalJson(kind: 'hard_line', hard: true),
    );
    expect(find.text('Approve once'), findsOneWidget);
  });

  testWidgets("a task's own copy goes unnamed and the card has no lock", (
    tester,
  ) async {
    await _pump(tester);
    expect(find.text(kLeadBlocksMerge), findsOneWidget);
    expect(find.text(kLeadApprovalWhereLead), findsNothing);
    expect(find.text(kLeadNoBranchApproval), findsNothing);
    expect(find.byType(CarbonTooltip), findsNothing);
  });

  testWidgets('a no-branch task names the project folder above what it blocks', (
    tester,
  ) async {
    await _pump(tester, noBranch: true);
    expect(find.text('$kLeadNoBranchApproval\n$kLeadBlocksMerge'), findsOneWidget);
  });

  for (final (where, named) in [('project', true), ('worktree', false)]) {
    testWidgets('a handed-over session in a $where names the folder: $named', (
      tester,
    ) async {
      await _pump(
        tester,
        approval: {...leadApprovalJson(), 'workerId': 'w1'},
        workers: [
          {...leadWorkerJson(), 'handedOver': true, 'checkoutKind': where},
        ],
      );
      expect(
        find.textContaining(kLeadNoBranchApproval),
        named ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets('phone puts where and blocks on one line', (tester) async {
    await _pump(tester, phone: true, noBranch: true);
    expect(find.text('$kLeadNoBranchApproval. $kLeadBlocksMerge'), findsOneWidget);
  });

  testWidgets('phone buttons are at least 44 tall', (tester) async {
    await _pump(tester, phone: true);
    for (final label in ['Deny', 'Approve once']) {
      final box = find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (w) => w is CarbonButton || w is CarbonMenuButton,
        ),
      );
      expect(tester.getSize(box.first).height, greaterThanOrEqualTo(44));
    }
  });

  testWidgets('risk renders directly under the command', (tester) async {
    await _pump(
      tester,
      approval: leadApprovalJson(risk: 'Deletes files outside the project.'),
    );
    final cmd = tester
        .getBottomLeft(find.text('bun run --filter antgrid-relay migrate'))
        .dy;
    final risk = tester.getTopLeft(find.text('Deletes files outside the project.')).dy;
    final blocks = tester.getTopLeft(find.text(kLeadBlocksMerge)).dy;
    expect(risk, greaterThan(cmd));
    expect(risk, lessThan(blocks));
  });
}
