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
import '../../lead/lead_fixtures.dart';

late ProviderContainer _container;

Future<void> _pump(
  WidgetTester tester, {
  Map<String, Object?>? approval,
  bool first = false,
  bool phone = false,
  bool inPanel = false,
  List<Map<String, Object?>>? sent,
}) async {
  useInMemoryPrefs();
  final prefs = await openAppSettingsPrefs();
  final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1000, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = leadStateFixture();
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
        ...leadTestOverrides(state: state, sentLog: sent),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Consumer(
              builder: (context, ref, _) {
                _container = ProviderScope.containerOf(context);
                return SingleChildScrollView(
                  child: LeadApprovalCard(
                    approval: a,
                    task: task,
                    showFirstApprovalLine: first,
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
  testWidgets("the lead's own request names the lead and the project folder", (
    tester,
  ) async {
    await _pump(
      tester,
      approval: leadApprovalJson(
        taskId: null,
        goalId: null,
        kind: 'lead_prompt',
        touches: null,
      ),
    );
    expect(find.text(kLeadNeedsYouLead), findsOneWidget);
    expect(find.text(kLeadApprovalWhereLead), findsOneWidget);
    expect(find.textContaining('Holds up'), findsNothing);
    expect(find.text('Deny'), findsOneWidget);
    expect(find.text('Approve once'), findsOneWidget);
  });

  testWidgets('a lead request without a question gets the lead default', (
    tester,
  ) async {
    final json = leadApprovalJson(
      taskId: null,
      goalId: null,
      kind: 'lead_prompt',
    )..remove('question');
    await _pump(tester, approval: json);
    expect(find.text(kLeadApprovalLeadQuestion), findsOneWidget);
  });

  test('lead_prompt parses with a null or missing task', () {
    final a = LeadApprovalModel.fromJson(
      Map<String, dynamic>.from(
        leadApprovalJson(taskId: null, goalId: null, kind: 'lead_prompt'),
      ),
    )!;
    expect(a.kind, LeadApprovalKind.leadPrompt);
    expect(a.taskId, isNull);
  });

  testWidgets('a worker request with no goal is never headed Merge in the panel', (
    tester,
  ) async {
    await _pump(tester, approval: leadApprovalJson(goalId: null), inPanel: true);
    expect(find.textContaining('Merge'), findsNothing);
  });

  testWidgets('Deny is left of Approve and both share a row', (tester) async {
    await _pump(tester);
    final deny = tester.getRect(find.text('Deny'));
    final approve = tester.getRect(find.text('Approve once'));
    expect(deny.right, lessThan(approve.left));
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

  testWidgets('a hard line shows a single Approve once', (tester) async {
    await _pump(
      tester,
      approval: leadApprovalJson(kind: 'hard_line', hard: true),
    );
    expect(find.text('Approve once'), findsOneWidget);
  });

  testWidgets('first-approval line sits between question and command',
      (tester) async {
    await _pump(tester, first: true);
    final q = tester.getTopLeft(find.text('Run a database migration?')).dy;
    final l = tester
        .getTopLeft(find.text(kLeadFirstApprovalLine))
        .dy;
    final c = tester
        .getTopLeft(find.text('bun run --filter antgrid-relay migrate'))
        .dy;
    expect(q, lessThan(l));
    expect(l, lessThan(c));
  });

  testWidgets('answering the first approval sets leadFirstApprovalSeen',
      (tester) async {
    await _pump(tester, first: true);
    expect(_container.read(appSettingsServiceProvider).leadFirstApprovalSeen,
        isFalse);
    await tester.tap(find.text('Deny'));
    await tester.pump();
    await tester.pump();
    expect(_container.read(appSettingsServiceProvider).leadFirstApprovalSeen,
        isTrue);
  });

  testWidgets('lock tooltip carries the verbatim sentence', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);
    expect(
      find.bySemanticsLabel("Only these buttons approve it. A chat message can't."),
      findsWidgets,
    );
    final tip = tester.widget<CarbonTooltip>(find.byType(CarbonTooltip).first);
    expect(tip.message, "Only these buttons approve it. A chat message can't.");
    semantics.dispose();
  });

  testWidgets('phone puts where and blocks on one line', (tester) async {
    await _pump(tester, phone: true);
    expect(
      find.text(
        "Runs in this task's own copy · touches your local dev database. Blocks the merge.",
      ),
      findsOneWidget,
    );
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
    final where = tester.getTopLeft(find.textContaining('Runs in this task')).dy;
    expect(risk, greaterThan(cmd));
    expect(risk, lessThan(where));
  });
}
