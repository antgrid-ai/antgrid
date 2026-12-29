import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/widgets/lead/lead_decision_list.dart';
import 'package:antgrid/widgets/lead/lead_stop_line.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';
import '../../helpers/carbon_fonts.dart';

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
  List<Map<String, Object?>>? approvals,
  List<Map<String, Object?>>? tasks,
  Map<String, Object?>? detailPatch,
  List<Map<String, Object?>>? decisions,
  List<Override> extraOverrides = const [],
  VoidCallback? onBack,
}) async {
  tester.view.physicalSize = phone
      ? const Size(390, 900)
      : const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = leadStateFixture(
    tasks: tasks,
    needsYou: needsYou,
    approvals: approvals,
    decisions: decisions,
    workers: workers ??
        [
          leadWorkerJson(),
        ],
  );
  final overrides = <Override>[
    ...leadTestOverrides(
      state: state,
      details: {'t1': detailLoaded ? _detail(patch: detailPatch) : null},
      sentLog: sent,
      reply: reply,
    ),
    ...extraOverrides,
    if (detailError)
      focusedLeadTaskDetailProvider.overrideWith(
        (ref, id) => AsyncError<LeadTaskDetailModel?>(
          'x',
          StackTrace.empty,
        ),
      ),
  ];
  if (detailError) {
    // The error override replaces the helper's detail override (its third).
    overrides.removeAt(2);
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
                  sessionId: 's-lead',
                  taskId: 't1',
                  onBack: onBack ?? () {},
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
  setUpAll(loadCarbonFonts);

  testWidgets('panel sections run top to bottom', (tester) async {
    await _pump(tester);
    double y(Finder f) => tester.getTopLeft(f.first).dy;
    final order = [
      y(find.text('Rate limit on relay hello')),
      y(find.text('Toggle in app settings')),
      y(find.text('Add to this task')),
    ];
    final sorted = [...order]..sort();
    expect(order, sorted);
    // The goals already carry the user's words and the progress; the ledger
    // lives under Show how it's done.
    expect(find.textContaining('“add per-IP'), findsNothing);
    expect(find.textContaining('Working · '), findsNothing);
    expect(find.text('More · Proof · Safeguards'), findsNothing);
  });

  testWidgets('goal rows show proof, working, waits on and added after start',
      (tester) async {
    await _pump(tester);
    expect(find.text('bun test passed at a41d7e0'), findsOneWidget);
    expect(find.text('Working'), findsNothing);
    expect(find.text('Waits on the toggle'), findsWidgets);
    expect(find.textContaining('from your words'), findsNothing);
  });

  testWidgets('a proven goal is read out as done, not as ready for review', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);
    expect(find.bySemanticsLabel(RegExp('Ready for review')), findsNothing);
    expect(find.bySemanticsLabel(RegExp(r'\bDone\b')), findsWidgets);
    expect(find.bySemanticsLabel(RegExp('Not done')), findsWidgets);
    handle.dispose();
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
              'branches': 'orchestrator/x',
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
        "It has 3 commits that aren't on release. They stay on branch orchestrator/x.",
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

  testWidgets('an agent the user holds offers Return to orchestrator', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      stepIn: false,
      sent: sent,
      workers: [leadWorkerJson(inControl: true)],
    );
    expect(find.text('You\'re in control'), findsOneWidget);
    final link = find.widgetWithText(CarbonLink, 'Return to orchestrator');
    expect(link, findsOneWidget);
    await tester.tap(link);
    await tester.pump();
    await tester.pump();
    expect(sent, [
      {'kind': 'return_to_lead', 'sessionId': 'w1'},
    ]);
  });

  testWidgets('phone: Return to orchestrator is at least 44 tall', (tester) async {
    await _pump(
      tester,
      phone: true,
      workers: [leadWorkerJson(inControl: true)],
    );
    final link = find.widgetWithText(CarbonLink, 'Return to orchestrator');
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
        expect(find.text('Step in'), phone ? findsNothing : findsOneWidget);
        await _pump(
          tester,
          phone: phone,
          needsYou: [question(resolvedAt: leadAt(11, 31))],
        );
        expect(find.text('Working'), findsNothing);
        expect(find.text('Waiting for your answer'), findsNothing);
        if (phone) {
          expect(find.text('Step in on your computer.'), findsOneWidget);
        }
      },
    );
  }

  testWidgets('a finished task names its branch and links its pull request', (
    tester,
  ) async {
    await _pump(
      tester,
      tasks: [
        for (final t in leadStoryTasks())
          t['id'] == 't1'
              ? {
                  ...t,
                  'state': 'done',
                  'newBranch': 'feat/rate',
                  'pr': {'url': 'https://github.com/o/r/pull/7', 'at': 1},
                }
              : t,
      ],
      detailPatch: {'state': 'done'},
    );
    // The dot stands between the line and the link.
    expect(find.text('on feat/rate ·'), findsOneWidget);
    expect(find.text('PR #7'), findsOneWidget);
  });

  testWidgets('no Step in without a handler', (tester) async {
    await _pump(tester, stepIn: false);
    expect(find.text('Step in'), findsNothing);
  });

  testWidgets('Step in shows with a handler on desktop', (tester) async {
    String? got;
    await _pump(tester, onStepIn: (s) => got = s);
    final stepIn = tester.widget<CarbonLink>(find.widgetWithText(CarbonLink, 'Step in'));
    expect((stepIn.icon! as CarbonIcon).icon, CarbonIcons.arrowRight);
    await tester.tap(find.text('Step in'));
    expect(got, 'w1');
  });

  testWidgets('phone page controls are at least 44 tall', (tester) async {
    await _pump(tester, phone: true);
    final pause = tester.getRect(
      find.ancestor(of: find.text('Pause'), matching: find.byType(CarbonButton)),
    );
    expect(pause.height, greaterThanOrEqualTo(44));
    final back = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is CarbonButton && w.semanticLabel == 'Back to tasks',
      ),
    );
    expect(back.height, greaterThanOrEqualTo(44));
    expect(back.width, greaterThanOrEqualTo(44));
  });

  for (final phone in [false, true]) {
    testWidgets('${phone ? 'phone' : 'desktop'}: Back leads the header and '
        'there is no close button', (tester) async {
      var backs = 0;
      await _pump(tester, phone: phone, onBack: () => backs++);
      final back = find.byWidgetPredicate(
        (w) => w is CarbonButton && w.semanticLabel == 'Back to tasks',
      );
      expect(
        tester.getRect(back).right,
        lessThan(tester.getRect(find.text('Rate limit on relay hello')).left),
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is CarbonIcon && w.icon == CarbonIcons.close,
        ),
        findsNothing,
      );
      await tester.tap(back);
      expect(backs, 1);
    });
  }

  List<Map<String, Object?>> t1With(Map<String, Object?> patch) {
    final all = leadStoryTasks();
    return [
      {...all.first, ...patch},
      ...all.skip(1),
    ];
  }

  Finder decisionsSection() => find.byWidgetPredicate(
    (w) =>
        w is Semantics &&
        w.properties.label == 'Decisions for this task' &&
        w.container,
  );

  Finder button(String label) =>
      find.byWidgetPredicate((w) => w is CarbonButton && w.label == label);

  Finder link(String label) =>
      find.byWidgetPredicate((w) => w is CarbonLink && w.label == label);

  const heldLine = 'The agent asked a question \u00b7 the orchestrator is reading it';

  for (final phone in [false, true]) {
    final where = phone ? 'phone' : 'desktop';

    testWidgets('$where: a held question shows the line and Answer it yourself', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await _pump(
        tester,
        phone: phone,
        sent: sent,
        tasks: t1With({
          'state': 'working',
          'questionWithLead': {
            'id': 'q1',
            'since': leadAt(11, 0),
            'workerId': 'w1',
            'goalId': 't1-g2',
          },
        }),
      );
      expect(find.text(heldLine), findsOneWidget);
      expect(find.text('Step in on your computer.'), findsNothing);
      final take = link('Answer it yourself');
      expect(take, findsOneWidget);
      if (phone) {
        expect(tester.getSize(take).height, greaterThanOrEqualTo(44));
      }
      await tester.ensureVisible(take);
      await tester.tap(take);
      await tester.pump();
      expect(sent.single, {
        'kind': 'answer_needs_you',
        'needsYouId': 'q1',
        'choice': 'take',
      });
    });
  }

  testWidgets('only the goal whose agent asked says the orchestrator is reading', (
    tester,
  ) async {
    final all = leadStoryTasks();
    List<Map<String, Object?>> activeFourth(Object? goals) => [
      for (final g in (goals! as List).cast<Map<String, Object?>>())
        if (g['id'] == 't1-g4') {...g, 'state': 'active'} else g,
    ];
    final goals = activeFourth(all.first['goals']);
    await _pump(
      tester,
      detailPatch: {'goals': activeFourth(leadDetailJson()['goals'])},
      tasks: t1With({
        'state': 'working',
        'goals': goals,
        'questionWithLead': {
          'id': 'q1',
          'since': leadAt(11, 0),
          'workerId': 'w2',
          'goalId': 't1-g4',
        },
      }),
      workers: [
        leadWorkerJson(),
        leadWorkerJson(sessionId: 'w2'),
      ],
    );
    expect(find.text(heldLine), findsOneWidget);
    expect(link('Answer it yourself'), findsOneWidget);
  });

  testWidgets('without a held question the goal says Working', (tester) async {
    await _pump(tester);
    expect(find.text(heldLine), findsNothing);
    expect(link('Answer it yourself'), findsNothing);
  });

  testWidgets('a held question is not offered while the owner holds the agent', (
    tester,
  ) async {
    await _pump(
      tester,
      tasks: t1With({
        'questionWithLead': {
            'id': 'q1',
            'since': leadAt(11, 0),
            'workerId': 'w1',
            'goalId': 't1-g2',
          },
      }),
      workers: [
        leadWorkerJson(inControl: true),
      ],
    );
    expect(find.text(heldLine), findsNothing);
    expect(link('Answer it yourself'), findsNothing);
  });

  testWidgets('decisions sit between the goals and the add input', (
    tester,
  ) async {
    await _pump(
      tester,
      decisions: [
        leadDecisionJson('d1', taskId: 't1'),
        leadDecisionJson('d2', taskId: 't1', text: 'No new packages'),
      ],
    );
    const closed = 'Decisions \u00b7 2 here';
    expect(button(closed), findsOneWidget);
    expect(
      (tester.widget<CarbonButton>(button(closed)).icon as CarbonIcon?)?.icon,
      CarbonIcons.chevronDown,
    );
    expect(decisionsSection(), findsOneWidget);
    double y(Finder f) => tester.getTopLeft(f.first).dy;
    expect(
      y(find.text('Update the relay README')),
      lessThan(y(button(closed))),
    );
    expect(y(button(closed)), lessThan(y(find.text('Add to this task'))));
    expect(find.text('Use the existing token set'), findsNothing);
    await tester.tap(button(closed));
    await tester.pump();
    expect(
      (tester.widget<CarbonButton>(button(closed)).icon as CarbonIcon?)?.icon,
      CarbonIcons.chevronUp,
    );
    expect(find.text('Use the existing token set'), findsOneWidget);
    expect(find.text('No new packages'), findsOneWidget);
  });

  testWidgets('no decisions leaves no Decisions section', (tester) async {
    await _pump(tester);
    expect(find.textContaining('Decisions'), findsNothing);
    expect(decisionsSection(), findsNothing);
  });

  testWidgets('another task decision does not show here', (tester) async {
    await _pump(
      tester,
      decisions: [leadDecisionJson('d1', taskId: 't2')],
    );
    expect(find.textContaining('Decisions'), findsNothing);
  });

  testWidgets('ended decisions fold under Earlier', (tester) async {
    await _pump(
      tester,
      decisions: [
        leadDecisionJson('d1', taskId: 't1'),
        leadDecisionJson('d2', taskId: 't1', text: 'Use tabs', state: 'undone'),
      ],
    );
    await tester.tap(button('Decisions \u00b7 1 here'));
    await tester.pump();
    expect(find.text('Use tabs'), findsNothing);
    expect(button('Earlier \u00b7 1'), findsOneWidget);
  });

  testWidgets('project decisions add a link that opens Decisions', (
    tester,
  ) async {
    await _pump(
      tester,
      decisions: [
        leadDecisionJson('d1', taskId: 't1'),
        leadDecisionJson('p1', scope: 'project', taskId: null),
        leadDecisionJson('p2', scope: 'project', taskId: null, text: 'Two'),
      ],
      extraOverrides: [
        activeSessionIdProvider.overrideWith(
          () => ValueController<String?>('s-lead'),
        ),
      ],
    );
    await tester.tap(
      button('Decisions \u00b7 1 here, 2 from the project'),
    );
    await tester.pump();
    expect(link('From the project \u00b7 2'), findsOneWidget);
    await tester.tap(link('From the project \u00b7 2'));
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LeadTaskPanel)),
    );
    expect(
      container.read(leadTasksTabProvider('s-lead')).side,
      LeadTasksSide.decisions,
    );
  });

  testWidgets('only project decisions show just the link', (tester) async {
    await _pump(
      tester,
      decisions: [leadDecisionJson('p1', scope: 'project', taskId: null)],
    );
    expect(find.byType(LeadDecisionList), findsNothing);
    await tester.tap(button('Decisions \u00b7 1 from the project'));
    await tester.pump();
    expect(find.byType(LeadDecisionList), findsNothing);
    expect(link('From the project \u00b7 1'), findsOneWidget);
  });

  testWidgets('a replaced goal is struck through and links to its successor', (
    tester,
  ) async {
    await _pump(
      tester,
      detailLoaded: false,
      tasks: t1With({
        'goals': [
          {
            ...leadGoalJson('t1-g1', title: 'Old wording', state: 'dropped'),
            'replacedBy': 't1-g2',
          },
          leadGoalJson('t1-g2', title: 'New wording', state: 'active'),
          leadGoalJson('t1-g3', title: 'Gone for good', state: 'dropped'),
        ],
      }),
    );
    final old = tester.widget<Text>(find.text('Old wording'));
    expect(old.style?.decoration, TextDecoration.lineThrough);
    expect(find.text('Gone for good'), findsNothing);
    expect(link('Replaced by New wording'), findsOneWidget);
  });

  testWidgets('an assumed goal shows how it was read', (tester) async {
    await _pump(
      tester,
      detailLoaded: false,
      tasks: t1With({
        'goals': [
          {
            ...leadGoalJson('t1-g1', title: 'Make it faster', state: 'active'),
            'assumed': 'startup time',
          },
        ],
      }),
    );
    expect(find.text('Assumed: startup time'), findsOneWidget);
  });

  for (final phone in [false, true]) {
    final where = phone ? 'phone' : 'desktop';

    testWidgets('$where: a goal the lead changed says why', (tester) async {
      await _pump(
        tester,
        phone: phone,
        detailLoaded: false,
        tasks: t1With({
          'goals': [
            {
              ...leadGoalJson('g1', title: 'New one', state: 'active'),
              'changedBecause': 'a second cause',
            },
            {
              ...leadGoalJson('g2', title: 'Old wording', state: 'dropped'),
              'replacedBy': 'g3',
              'changedBecause': 'an earlier reason',
            },
            {
              ...leadGoalJson('g3', title: 'New wording'),
              'replaces': 'g2',
              'changedBecause': 'the API moved',
            },
            {
              ...leadGoalJson('g4', title: 'Not needed', state: 'dropped'),
              'changedBecause': 'already fixed',
            },
            leadGoalJson('g5', title: 'Gone for good', state: 'dropped'),
          ],
        }),
      );
      void under(String line, String title) {
        expect(
          tester.getTopLeft(find.text(line)).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(find.text(title)).dy),
        );
      }

      under('Added: a second cause', 'New one');
      under('Changed: the API moved', 'New wording');
      under('Dropped: already fixed', 'Not needed');
      expect(find.textContaining('an earlier reason'), findsNothing);
      expect(
        tester.widget<Text>(find.text('Not needed')).style?.decoration,
        TextDecoration.lineThrough,
      );
      expect(find.text('Gone for good'), findsNothing);
    });

    testWidgets('$where: a dropped goal that says why is not counted', (
      tester,
    ) async {
      final goals = [
        leadGoalJson('g1', title: 'First', state: 'done'),
        leadGoalJson('g2', title: 'Second', state: 'active'),
      ];
      List<String> texts() => [
        for (final w in tester.widgetList<Text>(find.byType(Text)))
          w.data ?? w.textSpan?.toPlainText() ?? '',
      ];
      Future<List<String>> pumped(List<Map<String, Object?>> goals) async {
        await _pump(
          tester,
          phone: phone,
          detailLoaded: false,
          tasks: t1With({'n': 1, 'm': 2, 'goals': goals}),
        );
        return texts();
      }

      final before = await pumped(goals);
      await tester.pumpWidget(const SizedBox.shrink());
      final after = await pumped([
        ...goals,
        {
          ...leadGoalJson('g3', title: 'Third', state: 'dropped'),
          'changedBecause': 'already fixed',
        },
      ]);
      expect(after.where((s) => !before.contains(s)), [
        'Third',
        'Dropped: already fixed',
      ]);
      expect(
        after.where((s) => s != 'Third' && s != 'Dropped: already fixed'),
        before,
      );
    });
  }

  for (final phone in [false, true]) {
    testWidgets('${phone ? 'phone' : 'desktop'}: a wake shows its line and note '
        'under Now', (tester) async {
      await _pump(
        tester,
        phone: phone,
        tasks: t1With({
          'state': 'working',
          'now': {'text': 'waiting on CI', 'at': leadAt(11, 1), 'by': 'worker'},
          'wake': leadWakeJson(dueAt: leadAt(14, 0), note: 'check the deploy'),
        }),
      );
      final wake = find.textContaining('Orchestrator checks back at ');
      expect(wake, findsOneWidget);
      final note = find.text('check the deploy');
      expect(note, findsOneWidget);
      final now = find.textContaining('Now: waiting on CI');
      expect(
        tester.getTopLeft(wake).dy,
        greaterThan(tester.getTopLeft(now).dy),
      );
      expect(
        tester.getTopLeft(note).dy,
        greaterThan(tester.getTopLeft(wake).dy),
      );
    });
  }

  testWidgets('a paused task keeps its wake', (tester) async {
    await _pump(
      tester,
      tasks: t1With({'state': 'paused', 'wake': leadWakeJson()}),
    );
    expect(find.textContaining('Orchestrator checks back'), findsOneWidget);
  });

  testWidgets('Open session shows only when the task has a worker', (
    tester,
  ) async {
    Finder open() => find.byWidgetPredicate(
      (w) => w is CarbonLink && w.label == 'Open session',
    );
    await _pump(tester);
    expect(open(), findsOneWidget);
    await _pump(tester, workers: const []);
    expect(open(), findsNothing);
  });

  testWidgets('Open session goes to the agent and leaves the page', (
    tester,
  ) async {
    var backs = 0;
    await _pump(tester, phone: true, onBack: () => backs++);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LeadTaskPanel)),
    );
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CarbonLink && w.label == 'Open session',
      ),
    );
    await tester.pump();
    expect(container.read(activeSessionIdProvider), 'w1');
    expect(container.read(pendingAgentPageProvider)?.value, isTrue);
    expect(backs, 0);
    expect(find.byType(LeadTaskPanel), findsOneWidget);
  });

  testWidgets('a paused task names the task it waits on', (tester) async {
    await _pump(
      tester,
      tasks: [
        {
          ...leadStoryTasks().first,
          'state': 'paused',
          'waitingOn': 'the API',
          'waitingOnTaskId': 't2',
        },
        ...leadStoryTasks().skip(1),
      ],
    );
    expect(find.text('Waits on ${leadStoryTasks()[1]['title']}'), findsOneWidget);
    expect(find.text('Waiting on: the API'), findsNothing);
  });

  group('finished task cleanup', () {
    final clock = nowMinuteProvider.overrideWith(
      (ref) => Stream.value(DateTime(2026, 12, 12, 11)),
    );

    Future<void> openFollowUp(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.tap(button('Follow up'));
      await tester.pumpAndSettle();
    }

    Future<void> pumpFinished(
      WidgetTester tester,
      String state, {
      Map<String, Object?> patch = const {},
      List<Map<String, Object?>>? sent,
      LeadOutcome Function(Map<String, Object?>)? reply,
      bool phone = false,
    }) => _pump(
      tester,
      phone: phone,
      sent: sent,
      reply: reply,
      extraOverrides: [clock],
      tasks: t1With({'state': state, ...patch}),
      detailPatch: {'state': state},
    );

    LeadOutcome previewReply(Map<String, Object?> a) =>
        a['kind'] == 'close_preview'
        ? const LeadOk({
            'removable': 2,
            'branchesKept': ['a', 'b'],
            'kept': [
              {'branch': 'c', 'reason': 'uncommitted'},
            ],
          })
        : const LeadOk({});

    LeadOutcome closing(
      Map<String, Object?> a, {
      int removable = 1,
      List<String> branchesKept = const ['fix/a'],
      List<Map<String, Object?>>? asks = const [],
    }) => a['kind'] == 'close_preview'
        ? LeadOk({
            'removable': removable,
            'branchesKept': branchesKept,
            'kept': const [],
            'asks': ?asks,
          })
        : const LeadOk({});

    testWidgets('a cancelled task with a copy offers Remove copy, not a message', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await pumpFinished(tester, 'cancelled', sent: sent, reply: closing);
      await tester.pump();
      expect(find.byType(CarbonTextInput), findsNothing);
      expect(button('Reopen a goal'), findsNothing);
      expect(button('Mark done'), findsNothing);
      expect(find.text('Open the diff'), findsNothing);
      await tester.tap(button('Remove copy'));
      await tester.pumpAndSettle();
      expect(sent, anyElement(equals({'kind': 'close_task', 'taskId': 't1'})));
    });

    testWidgets('a cancelled task with no copy left offers Remove from list', (
      tester,
    ) async {
      await pumpFinished(
        tester,
        'cancelled',
        reply: (a) => closing(a, removable: 0, branchesKept: const []),
      );
      await tester.pump();
      expect(button('Remove from list'), findsOneWidget);
      expect(find.textContaining('deletes'), findsNothing);
    });

    for (final phone in [false, true]) {
      testWidgets(
        '${phone ? 'phone' : 'desktop'}: a ready task runs from its state to '
        'its buttons, in order',
        (tester) async {
          await pumpFinished(
            tester,
            'done',
            phone: phone,
            patch: {
              'finishedAt': leadAt(9, 12),
              'newBranch': 'fix/login-timeout',
              'areas': const <String>[],
              'closesAt': DateTime(2026, 12, 29, 10).millisecondsSinceEpoch,
            },
            reply: closing,
          );
          await tester.pump();
          final order = [
            find.text('Ready for review'),
            find.text(
              phone
                  ? 'Finished today at 09:12'
                  : 'Finished today at 09:12 · on fix/login-timeout',
            ),
            find.text('Goals'),
            // A done goal, on the phone too.
            find.text('Rate-limit relay hello per IP'),
            find.text('Open the diff'),
            button('Mark done'),
            find.text(
              "Mark done deletes this task's copy, including files git "
              'ignores, such as .env. The branch is kept. '
              'Marked done automatically after Dec 29.',
            ),
          ];
          final ys = [for (final f in order) tester.getTopLeft(f).dy];
          expect([...ys]..sort(), ys);
          expect(ys.toSet(), hasLength(ys.length));

          final mark = tester.getRect(button('Mark done'));
          final follow = tester.getRect(button('Follow up'));
          expect(follow.top, mark.top);
          expect(follow.left, greaterThan(mark.left));
          expect(button('Reopen a goal'), findsNothing);
          expect(find.byType(CarbonTextInput), findsNothing);
          expect(
            tester.widget<CarbonButton>(button('Mark done')).kind,
            CarbonButtonKind.primary,
          );
          if (phone) {
            expect(mark.height, 48);
            expect((mark.left, follow.right), (16, 390 - 16));
          } else {
            expect(follow.right, lessThan(400 - 16));
          }
        },
      );
    }

    testWidgets('phone: buttons that do not fit stack, Mark done on top', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpFinished(tester, 'done', phone: true, reply: closing);
      await tester.pump();
      final mark = tester.getRect(button('Mark done'));
      final follow = tester.getRect(button('Follow up'));
      expect(follow.top, greaterThanOrEqualTo(mark.bottom));
      expect((mark.width, follow.width), (390 - 32, 390 - 32));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the message box on a ready task says it to that task', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await pumpFinished(tester, 'done', sent: sent, reply: closing);
      await openFollowUp(tester);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
        isTrue,
      );
      expect(
        find.text('Ask for a change, a merge or a pull request'),
        findsOneWidget,
      );
      expect(button('Mark done'), findsNothing);
      await tester.enterText(find.byType(EditableText), 'merge it');
      await tester.pump();
      await tester.tap(button('Send'));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonTextInput), findsNothing);
      expect(button('Mark done'), findsOneWidget);
      expect(
        sent,
        anyElement(
          equals({'kind': 'say', 'text': 'merge it', 'targetTaskId': 't1'}),
        ),
      );
      expect(sent.where((a) => a['kind'] == 'add_to_task'), isEmpty);
    });

    testWidgets('a follow-up that fails keeps the text and the field', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await pumpFinished(
        tester,
        'done',
        sent: sent,
        reply: (a) =>
            a['kind'] == 'say' ? const LeadUnreachable() : closing(a),
      );
      await openFollowUp(tester);
      await tester.enterText(find.byType(EditableText), 'merge it');
      await tester.pump();
      await tester.tap(button('Send'));
      await tester.pumpAndSettle();
      expect(sent.where((a) => a['kind'] == 'say'), hasLength(1));
      expect(find.text('merge it'), findsOneWidget);
    });

    for (final escape in [false, true]) {
      testWidgets(
        '${escape ? 'Escape' : 'Cancel'} closes the follow-up, keeps what was '
        'typed and stays on the page',
        (tester) async {
          var backs = 0;
          await _pump(
            tester,
            onBack: () => backs++,
            extraOverrides: [clock],
            reply: closing,
            tasks: t1With({'state': 'done'}),
            detailPatch: {'state': 'done'},
          );
          await openFollowUp(tester);
          await tester.enterText(find.byType(EditableText), 'merge it');
          if (escape) {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          } else {
            await tester.tap(button('Cancel'));
          }
          await tester.pumpAndSettle();
          expect(backs, 0);
          expect(find.byType(CarbonTextInput), findsNothing);
          await openFollowUp(tester);
          expect(find.text('merge it'), findsOneWidget);
        },
      );
    }

    for (final several in [false, true]) {
      testWidgets(
        'Reopen a goal is in the menu, ${several ? 'asking which' : 'at once'}',
        (tester) async {
          final sent = <Map<String, Object?>>[];
          final goal =
              (leadDetailJson()['goals']! as List).first
                  as Map<String, Object?>;
          await _pump(
            tester,
            sent: sent,
            extraOverrides: [clock],
            reply: closing,
            tasks: t1With({'state': 'done'}),
            detailPatch: {
              'state': 'done',
              'goals': [
                goal,
                if (several) {...goal, 'id': 't1-g2', 'title': 'And signup?'},
              ],
            },
          );
          await tester.pump();
          await tester.tap(
            find.byWidgetPredicate((w) => w is CarbonOverflowMenu),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Reopen a goal'));
          await tester.pumpAndSettle();
          if (several) {
            expect(sent.where((a) => a['kind'] == 'reopen_goal'), isEmpty);
            await tester.tap(find.text('And signup?').last);
            await tester.pumpAndSettle();
          }
          expect(
            sent,
            anyElement(containsPair('goalId', several ? 't1-g2' : 't1-g1')),
          );
        },
      );
    }

    testWidgets('a short window scrolls the footer with the page', (
      tester,
    ) async {
      await pumpFinished(tester, 'done', phone: true, reply: closing);
      await tester.pumpAndSettle();
      final scroll = find.byType(SingleChildScrollView);
      expect(
        find.ancestor(of: button('Mark done'), matching: scroll),
        findsOneWidget,
      );
      // Pinned: the scroll holding the footer is not the page's.
      expect(
        find.descendant(of: scroll.first, matching: button('Mark done')),
        findsNothing,
      );
      tester.platformDispatcher.textScaleFactorTestValue = 4;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: scroll.first, matching: button('Mark done')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Mark done with nothing open closes at once', (tester) async {
      final sent = <Map<String, Object?>>[];
      await pumpFinished(tester, 'done', sent: sent, reply: closing);
      await tester.tap(button('Mark done'));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonModal), findsNothing);
      expect(sent.last, {'kind': 'close_task', 'taskId': 't1'});
    });

    LeadOutcome asking(Map<String, Object?> a) => closing(
      a,
      asks: const [
        {'kind': 'question', 'text': 'Merge into development?'},
        {'kind': 'message', 'text': 'also bump the version'},
      ],
    );

    for (final confirm in [false, true]) {
      testWidgets(
        'an open question is quoted first; ${confirm ? 'Mark done' : 'Cancel'} '
        '${confirm ? 'closes' : 'keeps'} the task',
        (tester) async {
          final sent = <Map<String, Object?>>[];
          await pumpFinished(tester, 'done', sent: sent, reply: asking);
          await tester.tap(button('Mark done'));
          await tester.pumpAndSettle();
          expect(find.text('Mark done without answering?'), findsOneWidget);
          expect(
            find.text('Rate limit on relay hello still has an open question:'),
            findsOneWidget,
          );
          expect(find.text('“Merge into development?”'), findsOneWidget);
          expect(find.text('“also bump the version”'), findsOneWidget);
          expect(
            find.text('The branch fix/a stays as it is.'),
            findsOneWidget,
          );
          expect(sent.where((a) => a['kind'] == 'close_task'), isEmpty);
          await tester.tap(
            find.descendant(
              of: find.byType(CarbonModal),
              matching: button(confirm ? 'Mark done' : 'Cancel'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            sent.where((a) => a['kind'] == 'close_task'),
            hasLength(confirm ? 1 : 0),
          );
          expect(
            tester.widget<CarbonButton>(button('Mark done')).onPressed,
            isNotNull,
          );
        },
      );
    }

    testWidgets('with an older bridge the open approval still asks first', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await _pump(
        tester,
        sent: sent,
        extraOverrides: [clock],
        tasks: t1With({'state': 'done'}),
        approvals: [leadApprovalJson(command: 'bun run migrate')],
        reply: (a) => closing(a, asks: null),
      );
      await tester.tap(button('Mark done'));
      await tester.pumpAndSettle();
      expect(
        find.text('Rate limit on relay hello is waiting for your approval:'),
        findsOneWidget,
      );
      expect(find.text('“bun run migrate”'), findsOneWidget);
      expect(sent.where((a) => a['kind'] == 'close_task'), isEmpty);
    });

    testWidgets('a cancelled task asks for the close preview', (tester) async {
      final sent = <Map<String, Object?>>[];
      await pumpFinished(tester, 'cancelled', sent: sent);
      expect(sent, anyElement(equals({'kind': 'close_preview', 'taskId': 't1'})));
    });

    testWidgets('the preview line says what goes and what stays', (
      tester,
    ) async {
      await pumpFinished(tester, 'done', reply: previewReply);
      await tester.pump();
      expect(
        find.text(
          "Mark done deletes this task's 2 copies, including files git "
          'ignores, such as .env. Their branches are kept. '
          '1 copy has uncommitted changes and is kept.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a preview that touches no copy shows no line', (tester) async {
      await pumpFinished(
        tester,
        'done',
        reply: (a) => a['kind'] == 'close_preview'
            ? const LeadOk({
                'removable': 0,
                'branchesKept': [],
                'kept': [
                  {'branch': 'x', 'reason': 'unowned'},
                ],
              })
            : const LeadOk({}),
      );
      await tester.pump();
      expect(find.textContaining('kept'), findsNothing);
      expect(find.textContaining('deletes'), findsNothing);
    });

    testWidgets('an overdue close reads as today', (tester) async {
      await pumpFinished(
        tester,
        'cancelled',
        patch: {'closesAt': DateTime(2026, 12, 11, 10).millisecondsSinceEpoch},
        reply: closing,
      );
      await tester.pump();
      expect(
        find.textContaining('Its copy is removed automatically after today.'),
        findsOneWidget,
      );
    });

    testWidgets('without closesAt nothing says it closes by itself', (
      tester,
    ) async {
      await pumpFinished(tester, 'done', reply: closing);
      await tester.pump();
      expect(find.textContaining('automatically'), findsNothing);
    });
  });

  group('stop line', () {
    const check = 'Stops here to check';
    const ok = 'Stops here for your OK';
    Map<String, Object?> goal(
      String id, {
      String state = 'open',
      Object? stop,
    }) => {...leadGoalJson(id, state: state), 'stop': ?stop};

    for (final phone in [false, true]) {
      final where = phone ? 'phone' : 'desktop';
      Future<void> pumpGoals(
        WidgetTester tester,
        List<Map<String, Object?>> goals,
      ) => _pump(
        tester,
        phone: phone,
        detailLoaded: false,
        tasks: t1With({'goals': goals}),
      );
      void between(WidgetTester tester, String line, String a, String b) {
        final box = tester.getRect(find.text(line));
        expect(
          box.top,
          greaterThanOrEqualTo(tester.getRect(find.text(a)).bottom),
        );
        expect(box.bottom, lessThanOrEqualTo(tester.getRect(find.text(b)).top));
      }

      testWidgets('$where: sits right after the goal that carries it', (
        tester,
      ) async {
        await pumpGoals(tester, [
          goal('g1', state: 'active', stop: {'kind': 'check'}),
          goal('g2', stop: {'kind': 'user'}),
          goal('g3'),
        ]);
        between(tester, check, 'Goal g1', 'Goal g2');
        between(tester, ok, 'Goal g2', 'Goal g3');
      });

      testWidgets('$where: is read out between the two goals', (tester) async {
        final handle = tester.ensureSemantics();
        await pumpGoals(tester, [
          goal('g1', state: 'active', stop: {'kind': 'user'}),
          goal('g2'),
        ]);
        final read = tester.semantics
            .simulatedAccessibilityTraversal()
            .map((n) => n.label)
            .join('\n');
        final at = [
          for (final s in ['Goal g1', ok, 'Goal g2']) read.indexOf(s),
        ];
        expect(at, isNot(contains(-1)));
        expect(at, [...at]..sort());
        handle.dispose();
      });

      testWidgets('$where: is absent on a cancelled task', (tester) async {
        await _pump(
          tester,
          phone: phone,
          detailLoaded: false,
          tasks: t1With({
            'state': 'cancelled',
            'goals': [
              goal('g1', state: 'done', stop: {'kind': 'user'}),
              goal('g2'),
            ],
          }),
        );
        expect(find.text('Goal g2'), findsOneWidget);
        expect(find.textContaining('Stops here'), findsNothing);
      });

      testWidgets('$where: is absent once it holds nothing back', (
        tester,
      ) async {
        for (final goals in [
          [
            goal('g1', state: 'done', stop: {'kind': 'user', 'passed': true}),
            goal('g2'),
          ],
          [
            goal('g1', stop: {'kind': 'check'}),
          ],
          [
            goal('g1', state: 'active', stop: {'kind': 'check'}),
            goal('g2', state: 'done'),
          ],
          [
            goal('g1', state: 'active', stop: {'kind': 'check'}),
            goal('g2', state: 'dropped'),
          ],
          [
            {
              ...goal('g1', state: 'dropped', stop: {'kind': 'check'}),
              'replacedBy': 'g2',
            },
            goal('g2'),
          ],
        ]) {
          await pumpGoals(tester, goals);
          expect(find.textContaining('Stops here'), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        }
      });
    }

    testWidgets('phone: stays when its done goal is folded away', (
      tester,
    ) async {
      await _pump(
        tester,
        phone: true,
        detailLoaded: false,
        tasks: t1With({
          'goals': [
            goal('g1', state: 'done', stop: {'kind': 'user'}),
            goal('g2'),
          ],
        }),
      );
      expect(find.text('Goal g1'), findsNothing);
      expect(
        tester.getRect(find.text(ok)).bottom,
        lessThanOrEqualTo(tester.getRect(find.text('Goal g2')).top),
      );
    });

    testWidgets('phone: wraps instead of overflowing at large text', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        const MaterialApp(
          home: AbCarbonScope(
            density: CarbonDensity.touch,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 280,
                child: LeadStopLine(stop: LeadStopKind.user),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.text(ok)).width, lessThan(280));
    });
  });
}
