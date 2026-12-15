import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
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
    Map<String, dynamic>.from(approval ?? leadApprovalJson(kind: 'lead_request')),
  )!;
  final task = state.tasks.firstWhere((t) => t.id == a.taskId);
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
  testWidgets('Deny is left of Approve and both share a row', (tester) async {
    await _pump(tester);
    final deny = tester.getRect(find.text('Deny'));
    final approve = tester.getRect(find.text('Approve'));
    expect(deny.right, lessThan(approve.left));
    expect((deny.center.dy - approve.center.dy).abs(), lessThan(4));
  });

  testWidgets('Approve menu offers once and for this task on an exact Lead request',
      (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      sent: sent,
      approval: leadApprovalJson(kind: 'lead_request'),
    );
    await tester.tap(find.text('Approve'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Approve once'), findsOneWidget);
    expect(find.text('Approve for this task'), findsOneWidget);
    await tester.tap(find.text('Approve for this task'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(sent.single['decision'], 'approve_task');
  });

  testWidgets('a worker prompt shows a single Approve once', (tester) async {
    await _pump(tester, approval: leadApprovalJson(kind: 'worker_prompt'));
    expect(find.text('Approve once'), findsOneWidget);
    expect(find.text('Approve for this task'), findsNothing);
    expect(find.text('Approve'), findsNothing);
  });

  testWidgets('hard command shows a single Approve once', (tester) async {
    await _pump(
      tester,
      approval: leadApprovalJson(kind: 'lead_request', hard: true),
    );
    expect(find.text('Approve once'), findsOneWidget);
    expect(find.text('Approve'), findsNothing);
  });

  testWidgets('inexact command shows a single Approve once', (tester) async {
    await _pump(
      tester,
      approval: leadApprovalJson(kind: 'lead_request', commandExact: false),
    );
    expect(find.text('Approve once'), findsOneWidget);
    expect(find.text('Approve'), findsNothing);
  });

  testWidgets('first-approval line sits between question and command',
      (tester) async {
    await _pump(tester, first: true);
    final q = tester.getTopLeft(find.text('Run a database migration?')).dy;
    final l = tester
        .getTopLeft(find.text("It wants to run a command you haven't allowed."))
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
    for (final label in ['Deny', 'Approve']) {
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
