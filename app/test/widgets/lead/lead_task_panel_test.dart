import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/widgets/lead/lead_decision_list.dart';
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
  List<Map<String, Object?>>? decisions,
  List<Override> extraOverrides = const [],
  bool pushed = false,
}) async {
  tester.view.physicalSize = phone
      ? const Size(390, 900)
      : const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = leadStateFixture(
    tasks: tasks,
    needsYou: needsYou,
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
  Widget content() => Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: phone ? 390 : 400,
                height: 880,
                child: Builder(
                  builder: (context) => LeadTaskPanel(
                    taskId: 't1',
                    sheet: phone,
                    onClose: () {
                      if (pushed) Navigator.of(context).pop();
                    },
                    onAnswer: (_) {},
                    onStepIn: stepIn ? (onStepIn ?? (_) {}) : null,
                  ),
                ),
              ),
            ),
          ),
        );
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildAbTheme(),
        home: pushed ? const SizedBox() : content(),
      ),
    ),
  );
  if (pushed) {
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute<void>(builder: (_) => content())),
    );
    await tester.pumpAndSettle();
  }
  await tester.pump();
}

void main() {
  testWidgets('panel sections run top to bottom', (tester) async {
    await _pump(tester);
    double y(Finder f) => tester.getTopLeft(f.first).dy;
    final order = [
      y(find.text('Rate limit on relay hello')),
      y(find.text('Toggle in app settings')),
      y(find.text('Add to this task…')),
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
    expect(find.textContaining('The work is on feat/rate'), findsOneWidget);
    expect(find.text('Open pull request'), findsOneWidget);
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

  testWidgets('phone sheet controls are at least 44 tall', (tester) async {
    await _pump(tester, phone: true);
    for (final label in ['Pause', 'Close, back to the orchestrator\'s chat']) {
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
    expect(y(button(closed)), lessThan(y(find.text('Add to this task\u2026'))));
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

  testWidgets('project decisions add a link that opens the to-do list', (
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
        activeSessionProvider.overrideWithValue(
          const SessionEntry(
            id: 's-lead',
            name: 's-lead',
            createdAt: 0,
            lastUsedAt: 0,
            archived: false,
            running: false,
            role: 'lead',
          ),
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
    expect(container.read(leadTodosPanelProvider), 's-lead');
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

  testWidgets('Open session closes the phone sheet first', (tester) async {
    await _pump(tester, phone: true, pushed: true);
    final nav = find.byType(Navigator);
    expect(tester.state<NavigatorState>(nav).canPop(), isTrue);
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CarbonLink && w.label == 'Open session',
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.state<NavigatorState>(nav).canPop(), isFalse);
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
      (ref) => Stream.value(DateTime(2026, 12, 21, 11)),
    );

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

    testWidgets('a cancelled task offers Close task and no Reopen a goal', (
      tester,
    ) async {
      await pumpFinished(tester, 'cancelled');
      expect(button('Close task'), findsOneWidget);
      expect(button('Reopen a goal'), findsNothing);
      expect(find.text('Open the diff'), findsNothing);
    });

    testWidgets('a done task offers Close task and Reopen a goal', (
      tester,
    ) async {
      await pumpFinished(tester, 'done');
      expect(button('Close task'), findsOneWidget);
      expect(button('Reopen a goal'), findsOneWidget);
    });

    testWidgets('Close task on a cancelled task sends close_task', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await pumpFinished(tester, 'cancelled', sent: sent);
      await tester.tap(button('Close task'));
      await tester.pump();
      expect(sent, anyElement(equals({'kind': 'close_task', 'taskId': 't1'})));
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
          'Removes 2 copies. Their branches are kept. '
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
      expect(find.textContaining('Removes'), findsNothing);
    });

    testWidgets(
      'a finished task with closesAt says the day it closes by itself',
      (tester) async {
        await pumpFinished(
          tester,
          'done',
          patch: {'closesAt': DateTime(2026, 12, 28, 10).millisecondsSinceEpoch},
          reply: previewReply,
        );
        await tester.pump();
        final day = find.text('Closes by itself on Dec 28');
        expect(day, findsOneWidget);
        final preview = find.textContaining('Removes 2 copies');
        expect(preview, findsOneWidget);
        expect(
          tester.getTopLeft(day).dy,
          greaterThan(tester.getBottomLeft(button('Close task')).dy - 1),
        );
        expect(
          tester.getTopLeft(preview).dy,
          greaterThan(tester.getTopLeft(day).dy),
        );
      },
    );

    testWidgets('an overdue close reads as today', (tester) async {
      await pumpFinished(
        tester,
        'cancelled',
        patch: {'closesAt': DateTime(2026, 12, 20, 10).millisecondsSinceEpoch},
      );
      expect(find.text('Closes by itself on Dec 21'), findsOneWidget);
    });

    testWidgets('without closesAt there is no close-by line', (tester) async {
      await pumpFinished(tester, 'done');
      expect(find.textContaining('Closes by itself'), findsNothing);
      await pumpFinished(tester, 'cancelled');
      expect(find.textContaining('Closes by itself'), findsNothing);
    });

    testWidgets('phone: Close task on a cancelled task is at least 44 tall', (
      tester,
    ) async {
      await pumpFinished(tester, 'cancelled', phone: true);
      expect(
        tester.getRect(button('Close task')).height,
        greaterThanOrEqualTo(44),
      );
    });
  });
}
