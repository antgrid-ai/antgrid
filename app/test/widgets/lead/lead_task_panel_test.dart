import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

LeadTaskDetailModel _detail({Map<String, Object?>? patch}) {
  final json = {...leadDetailJson(), ...?patch};
  return LeadTaskDetailModel.fromJson(Map<String, dynamic>.from(json))!;
}

Future<void> _pump(
  WidgetTester tester, {
  bool phone = false,
  bool detailLoaded = true,
  bool detailError = false,
  void Function(String)? onStepIn,
  bool stepIn = true,
  List<Map<String, Object?>>? sent,
  LeadOutcome Function(Map<String, Object?>)? reply,
  List<Map<String, Object?>>? workers,
  List<Map<String, Object?>>? needsYou,
  List<Map<String, Object?>>? tasks,
  Map<String, Object?>? detailPatch,
}) async {
  tester.view.physicalSize = phone
      ? const Size(390, 900)
      : const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = leadStateFixture(
    tasks: tasks,
    needsYou: needsYou,
    workers: workers ??
        [
          leadWorkerJson(goalIds: const ['t1-g2']),
        ],
  );
  final overrides = <Override>[
    ...leadTestOverrides(
      state: state,
      details: {'t1': detailLoaded ? _detail(patch: detailPatch) : null},
      sentLog: sent,
      reply: reply,
    ),
    if (detailError)
      focusedLeadTaskDetailProvider.overrideWith(
        (ref, id) => AsyncError<LeadTaskDetailModel?>(
          'x',
          StackTrace.empty,
        ),
      ),
  ];
  if (detailError) {
    // The error override replaces the helper's detail override (its fifth).
    overrides.removeAt(4);
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: phone ? 390 : 400,
                height: 880,
                child: LeadTaskPanel(
                  taskId: 't1',
                  sheet: phone,
                  onClose: () {},
                  onAnswer: (_) {},
                  onStepIn: stepIn ? (onStepIn ?? (_) {}) : null,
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
  testWidgets('panel sections run top to bottom', (tester) async {
    await _pump(tester);
    double y(Finder f) => tester.getTopLeft(f.first).dy;
    final order = [
      y(find.text('Rate limit on relay hello')),
      y(find.textContaining('“add per-IP')),
      y(find.textContaining('of 4')),
      y(find.text('Toggle in app settings')),
      y(find.text('Add to this task…')),
      y(find.text('More ▸ Proof · Safeguards')),
    ];
    final sorted = [...order]..sort();
    expect(order, sorted);
  });

  testWidgets('goal rows show proof, working, waits on and added after start',
      (tester) async {
    await _pump(tester);
    expect(find.text('bun test passed at a41d7e0'), findsOneWidget);
    expect(find.text('Working'), findsOneWidget);
    expect(find.text('Waits on the toggle'), findsWidgets);
    expect(
      find.text('Added 10:34 from your words · after the merge'),
      findsWidgets,
    );
  });

  testWidgets('goal rows show summary titles while the detail loads',
      (tester) async {
    await _pump(tester, detailLoaded: false);
    expect(find.text('Toggle in app settings'), findsOneWidget);
    expect(find.text('bun test passed at a41d7e0'), findsNothing);
  });

  testWidgets("a failed detail read shows Couldn't reach your computer.",
      (tester) async {
    await _pump(tester, detailError: true);
    expect(find.text("Couldn't reach your computer."), findsOneWidget);
  });

  testWidgets('menu order is Rename, Move up, Show how it\'s done, Cancel task',
      (tester) async {
    await _pump(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('^Task menu')));
    await tester.pump(const Duration(milliseconds: 400));
    double y(String s) => tester.getTopLeft(find.text(s)).dy;
    final ys = [
      y('Rename'),
      y('Move up'),
      y("Show how it's done"),
      y('Cancel task'),
    ];
    final sorted = [...ys]..sort();
    expect(ys, sorted);
  });

  testWidgets('Cancel task with unmerged work asks first', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      sent: sent,
      reply: (a) => a['confirmed'] == false
          ? const LeadOk({
              'needsConfirm': true,
              'commits': 3,
              'branches': 'lead/x',
              'base': 'release',
            })
          : const LeadOk({}),
    );
    await tester.tap(find.bySemanticsLabel(RegExp('^Task menu')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Cancel task'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Cancel Rate limit on relay hello?'), findsOneWidget);
    expect(
      find.text(
        "It has 3 commits that aren't on release. They stay on branch lead/x.",
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel task').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(sent.where((a) => a['kind'] == 'cancel_task').length, 2);
    expect(sent.last['confirmed'], true);
  });

  testWidgets('Add to this task sends add_to_task and clears', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.enterText(find.byType(EditableText).last, 'also x');
    await tester.tap(find.bySemanticsLabel('Add to this task').last);
    await tester.pump();
    await tester.pump();
    final a = sent.singleWhere((a) => a['kind'] == 'add_to_task');
    expect(a['text'], 'also x');
    expect(a['taskId'], 't1');
    expect(
      tester.widget<EditableText>(find.byType(EditableText).last).controller.text,
      '',
    );
  });

  testWidgets('an agent the user holds offers Return to lead', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      stepIn: false,
      sent: sent,
      workers: [leadWorkerJson(goalIds: const ['t1-g2'], inControl: true)],
    );
    expect(find.text('You\'re in control'), findsOneWidget);
    final link = find.widgetWithText(CarbonLink, 'Return to lead');
    expect(link, findsOneWidget);
    await tester.tap(link);
    await tester.pump();
    await tester.pump();
    expect(sent, [
      {'kind': 'return_to_lead', 'sessionId': 'w1'},
    ]);
  });

  testWidgets('phone: Return to lead is at least 44 tall', (tester) async {
    await _pump(
      tester,
      phone: true,
      workers: [leadWorkerJson(goalIds: const ['t1-g2'], inControl: true)],
    );
    final link = find.widgetWithText(CarbonLink, 'Return to lead');
    expect(link, findsOneWidget);
    expect(tester.getRect(link).height, greaterThanOrEqualTo(44));
  });

  for (final phone in [false, true]) {
    testWidgets(
      'the active goal waits for the answer while its worker asks'
      '${phone ? ' (phone)' : ''}',
      (tester) async {
        Map<String, Object?> question({int? resolvedAt}) => {
          ...leadNeedsYouJson(
            id: 'q1',
            kind: 'worker_question',
            goalId: 't1-g2',
          ),
          'workerId': 'w1',
          'resolvedAt': ?resolvedAt,
        };
        await _pump(tester, phone: phone, needsYou: [question()]);
        expect(find.text('Waiting for your answer'), findsOneWidget);
        expect(find.text('Working'), findsNothing);
        expect(find.text('Step in on your computer.'), findsNothing);
        expect(find.text('Step in ▸'), phone ? findsNothing : findsOneWidget);
        await _pump(
          tester,
          phone: phone,
          needsYou: [question(resolvedAt: leadAt(11, 31))],
        );
        expect(find.text('Working'), findsOneWidget);
        expect(find.text('Waiting for your answer'), findsNothing);
        if (phone) {
          expect(find.text('Step in on your computer.'), findsOneWidget);
        }
      },
    );
  }

  testWidgets('the final check names the base the task merged into', (
    tester,
  ) async {
    await _pump(
      tester,
      tasks: [
        for (final t in leadStoryTasks())
          t['id'] == 't1' ? {...t, 'state': 'done'} : t,
      ],
      detailPatch: {
        'state': 'done',
        'integration': {'state': 'merged', 'base': 'release'},
      },
    );
    expect(
      find.textContaining('Tests pass on release after the merge'),
      findsOneWidget,
    );
  });

  testWidgets('no Step in without a handler', (tester) async {
    await _pump(tester, stepIn: false);
    expect(find.text('Step in ▸'), findsNothing);
  });

  testWidgets('Step in shows with a handler on desktop', (tester) async {
    String? got;
    await _pump(tester, onStepIn: (s) => got = s);
    await tester.tap(find.text('Step in ▸'));
    expect(got, 'w1');
  });

  testWidgets('phone sheet controls are at least 44 tall', (tester) async {
    await _pump(tester, phone: true);
    for (final label in ['Pause', 'Close, back to the lead\'s chat']) {
      final f = label == 'Pause'
          ? find.text('Pause')
          : find.bySemanticsLabel(label);
      expect(f, findsWidgets);
    }
    final pause = tester.getRect(
      find.ancestor(of: find.text('Pause'), matching: find.byType(CarbonButton)),
    );
    expect(pause.height, greaterThanOrEqualTo(44));
    final close = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is CarbonButton && w.semanticLabel != null &&
            w.semanticLabel!.startsWith('Close'),
      ),
    );
    expect(close.height, greaterThanOrEqualTo(44));
  });
}
