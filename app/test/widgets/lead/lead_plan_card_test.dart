// The plan card: the button stays off until the whole plan has loaded, and the
// plan's commands and questions are read off the laid-out tree.
import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/lead/lead_plan_card.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

LeadPlanModel _plan({Map<String, Object?>? patch}) =>
    LeadPlanModel.fromJson({...leadPlanJson(), ...?patch})!;

class _Rig {
  _Rig(this.sent, this.completer, this.container);
  final List<Map<String, Object?>> sent;
  final Completer<LeadPlanModel?> completer;
  final ProviderContainer container;
}

Future<_Rig> _pump(
  WidgetTester tester, {
  Map<String, Object?>? header,
  List<Map<String, Object?>>? needsYou,
  bool phone = false,
  Completer<LeadPlanModel?>? completer,
}) async {
  tester.view.physicalSize = phone ? const Size(390, 1600) : const Size(1000, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <Map<String, Object?>>[];
  final pending = completer ?? Completer<LeadPlanModel?>();
  final headerJson = header ?? leadPlanHeaderJson('p1', sourceLabel: 'Chat');
  final state = leadStateFixture(
    todos: leadTodosJson(plans: [headerJson]),
    decisions: [
      leadDecisionJson('d1', taskId: null),
    ],
    needsYou: needsYou,
  );
  final plan = state.todos.plans.single;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...leadTestOverrides(state: state, sentLog: sent),
        leadPlanProvider.overrideWith((ref, id) => pending.future),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: SingleChildScrollView(
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: phone ? 360 : 700,
                  child: LeadPlanCard(plan: plan, state: state),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return _Rig(
    sent,
    pending,
    ProviderScope.containerOf(tester.element(find.byType(LeadPlanCard))),
  );
}

CarbonButton _ok(WidgetTester tester, String label) =>
    tester.widget<CarbonButton>(find.widgetWithText(CarbonButton, label));

Future<void> _load(WidgetTester tester, _Rig rig, [LeadPlanModel? plan]) async {
  rig.completer.complete(plan ?? _plan());
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('OK stays off until the whole plan has loaded', (tester) async {
    final rig = await _pump(tester);

    expect(find.text('To-do'), findsOneWidget);
    expect(find.text('First item'), findsOneWidget);
    expect(find.text('Second item'), findsOneWidget);
    expect(find.textContaining('Goal:'), findsNothing);
    expect(_ok(tester, 'Start task').onPressed, isNull);

    await _load(tester, rig);

    expect(find.text('Goal: “do the first thing”'), findsOneWidget);
    expect(_ok(tester, 'Start task').onPressed, isNotNull);
  });

  testWidgets('shows the intro, order notes, why and where it lands', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _load(tester, rig);

    expect(find.text('Two steps, in this order.'), findsOneWidget);
    expect(find.text('You asked for it first'), findsOneWidget);
    expect(find.textContaining('after the first'), findsOneWidget);
    expect(find.text('Goal: “then the second”'), findsOneWidget);
    expect(find.textContaining('Lands on development', findRichText: true), findsOneWidget);
    expect(
      find.textContaining(
        'Item #2 is worked on a new branch, feat/second, made from development',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Your OK covers these items'),
      findsOneWidget,
    );
    expect(find.text('To change something, reply in the chat.'), findsOneWidget);
  });

  testWidgets('left-out rows and the decisions an item carries', (tester) async {
    final rig = await _pump(tester);
    await _load(tester, rig);

    expect(find.text('Left out · 1'), findsOneWidget);
    expect(find.text('“Rewrite the docs” · not asked for'), findsOneWidget);
    expect(find.text('Decisions'), findsOneWidget);
    expect(find.text('Use the existing token set'), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsNothing);
    expect(
      find.bySemanticsLabel('Decision options'),
      findsNothing,
      reason: 'read-only',
    );
  });

  testWidgets('a question names its item, preselects the recommendation and '
      'its answer goes with the OK', (tester) async {
    final semantics = tester.ensureSemantics();
    final rig = await _pump(
      tester,
      header: leadPlanHeaderJson('p1', sourceLabel: 'Chat', questionIds: const ['ny9']),
      needsYou: [
        leadNeedsYouJson(
          id: 'ny9',
          kind: 'lead_question',
          taskId: null,
          ask: leadAskJson(itemIndex: 1),
        ),
      ],
    );
    await _load(tester, rig);

    expect(find.text('One question · Second item'), findsOneWidget);
    expect(find.text('Which branch should this land on?'), findsOneWidget);
    expect(find.textContaining('development'), findsWidgets);
    expect(_ok(tester, 'Start task').onPressed, isNotNull);

    await tester.tap(find.text('Start task'));
    await tester.pump();

    final confirm = rig.sent.last;
    expect(confirm['kind'], LeadActionKind.confirmPlan);
    expect(confirm['planId'], 'p1');
    expect(confirm['answers'], [
      {'questionId': 'q1', 'needsYouId': 'ny9', 'optionId': 'a'},
    ]);
    semantics.dispose();
  });

  testWidgets('picking another option sends that answer', (tester) async {
    final rig = await _pump(
      tester,
      header: leadPlanHeaderJson('p1', sourceLabel: 'Chat', questionIds: const ['ny9']),
      needsYou: [
        leadNeedsYouJson(
          id: 'ny9',
          kind: 'lead_question',
          taskId: null,
          ask: leadAskJson(),
        ),
      ],
    );
    await _load(tester, rig);

    await tester.tap(find.text('main'));
    await tester.pump();
    await tester.tap(find.text('Start task'));
    await tester.pump();

    expect(rig.sent.last['answers'], [
      {'questionId': 'q1', 'needsYouId': 'ny9', 'optionId': 'b'},
    ]);
  });

  testWidgets('two question rows keep their own picks and answers', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      header: leadPlanHeaderJson(
        'p1',
        sourceLabel: 'Chat',
        questionIds: const ['ny8', 'ny9'],
      ),
      needsYou: [
        leadNeedsYouJson(
          id: 'ny8',
          kind: 'lead_question',
          taskId: null,
          ask: leadAskJson(itemIndex: 0),
        ),
        leadNeedsYouJson(
          id: 'ny9',
          kind: 'lead_question',
          taskId: null,
          ask: leadAskJson(itemIndex: 1),
        ),
      ],
    );
    await _load(tester, rig);

    // Only the second row's "main" is picked.
    await tester.tap(find.text('main').last);
    await tester.pump();
    await tester.tap(find.text('Start task'));
    await tester.pump();

    expect(rig.sent.last['answers'], [
      {'questionId': 'q1', 'needsYouId': 'ny8', 'optionId': 'a'},
      {'questionId': 'q1', 'needsYouId': 'ny9', 'optionId': 'b'},
    ]);
  });

  testWidgets('confirmPlan without questions sends no answers', (tester) async {
    final rig = await _pump(tester);
    await _load(tester, rig);

    await tester.tap(find.text('Start task'));
    await tester.pump();

    expect(rig.sent.last, {
      'kind': LeadActionKind.confirmPlan,
      'planId': 'p1',
    });
  });

  testWidgets('a confirmed plan folds to its heading and opens the to-do list', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      header: {
        ...leadPlanHeaderJson(
          'p1',
          status: 'confirmed',
          sourceLabel: 'TODO.md',
          answered: 1,
        ),
        'confirmedAt': leadAt(9, 12),
        'sourceKind': 'file',
      },
    );

    expect(find.text('To-do from TODO.md · 2 items'), findsOneWidget);
    expect(
      find.text('You confirmed it at 09:12 · 1 question answered'),
      findsOneWidget,
    );
    expect(find.textContaining('Start task'), findsNothing);

    final openLink = tester.widget<CarbonLink>(
      find.byWidgetPredicate((w) => w is CarbonLink && w.label == 'Open Tasks'),
    );
    expect((openLink.icon! as CarbonIcon).icon, CarbonIcons.arrowRight);
    await tester.tap(find.text('Open Tasks'));
    await tester.pump();
    expect(
      rig.container.read(leadTasksTabProvider('s-lead')),
      const LeadTasksTabState(
        jumpTo: LeadTaskGroup.upNext,
        takeFocus: true,
      ),
    );
    expect(
      rig.container.read(pendingWorkspaceViewProvider)?.value,
      WorkspaceView.tasks,
    );
  });

  testWidgets('a replaced plan is one quiet line', (tester) async {
    await _pump(
      tester,
      header: leadPlanHeaderJson('p1', status: 'replaced', sourceLabel: 'Chat'),
    );

    expect(find.text('To-do · 2 items'), findsOneWidget);
    expect(find.text('Open Tasks'), findsNothing);
    expect(find.textContaining('Start task'), findsNothing);
  });

  testWidgets('phone: the OK is full width and at least 44pt', (tester) async {
    final rig = await _pump(tester, phone: true);
    await _load(tester, rig);

    final size = tester.getSize(
      find.widgetWithText(CarbonButton, 'Start task'),
    );
    expect(size.height, greaterThanOrEqualTo(44));
    expect(size.width, greaterThan(300));
  });

  for (final phone in [false, true]) {
    testWidgets('a stop shows between the goals of an item (phone: $phone)', (
      tester,
    ) async {
      final rig = await _pump(tester, phone: phone);
      final items = leadPlanJson()['items'] as List;
      Map<String, Object?> goal(String quote, String stop) => {
        'title': quote,
        'quote': quote,
        'proof': {'kind': 'report'},
        'stop': {'kind': stop},
      };
      await _load(
        tester,
        rig,
        _plan(
          patch: {
            'items': [
              {
                ...(items.first as Map<String, Object?>),
                'goals': [goal('find the cause', 'check'), goal('fix it', 'user')],
              },
              items.last,
            ],
          },
        ),
      );
      final line = tester.getRect(find.text('Stops here to check'));
      expect(
        line.top,
        greaterThanOrEqualTo(
          tester.getRect(find.text('Goal: “find the cause”')).bottom,
        ),
      );
      expect(
        line.bottom,
        lessThanOrEqualTo(tester.getRect(find.text('Goal: “fix it”')).top),
      );
      expect(find.text('Stops here for your OK'), findsNothing);
    });
  }
}
