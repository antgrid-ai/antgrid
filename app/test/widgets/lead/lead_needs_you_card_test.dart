import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/lead/lead_needs_you_card.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/prefs_test_mock.dart';
import '../../lead/lead_fixtures.dart';

Future<void> _mount(
  WidgetTester tester,
  LeadStateModel state,
  Widget Function(LeadStateModel s) build, {
  List<Map<String, Object?>>? sent,
  Size size = const Size(1000, 800),
}) async {
  useInMemoryPrefs();
  final prefs = await openAppSettingsPrefs();
  final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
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
            density: size.width < 600
                ? CarbonDensity.touch
                : CarbonDensity.compact,
            child: build(state),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _card(
  WidgetTester tester,
  Map<String, Object?> item, {
  List<Map<String, Object?>>? sent,
  VoidCallback? onCloseLead,
  Size size = const Size(1000, 800),
}) async {
  final state = leadStateFixture(needsYou: [item]);
  await _mount(
    tester,
    state,
    (s) => SingleChildScrollView(
      child: LeadNeedsYouCard(
        item: s.needsYou.single,
        state: s,
        onOpenTask: (_) {},
        onCloseLead: onCloseLead,
      ),
    ),
    sent: sent,
    size: size,
  );
}

/// Labels of the card's buttons, left to right.
List<CarbonButtonKind> _kinds(WidgetTester tester) {
  final found = <MapEntry<double, CarbonButtonKind>>[];
  for (final e in tester.widgetList<CarbonButton>(find.byType(CarbonButton))) {
    if (e.label == null) continue;
    found.add(MapEntry(tester.getTopLeft(find.byWidget(e)).dx, e.kind));
  }
  found.sort((a, b) => a.key.compareTo(b.key));
  return [for (final f in found) f.value];
}

List<String> _buttons(WidgetTester tester) {
  final found = <MapEntry<double, String>>[];
  for (final e in tester.widgetList<CarbonButton>(find.byType(CarbonButton))) {
    final label = e.label;
    if (label == null) continue;
    found.add(MapEntry(tester.getTopLeft(find.byWidget(e)).dx, label));
  }
  found.sort((a, b) => a.key.compareTo(b.key));
  return [for (final f in found) f.value];
}

Map<String, Object?> _ny(String kind, {Map<String, Object?> detail = const {}, String? goalId = 't1-g2', String? taskId = 't1', String id = 'ny1'}) =>
    leadNeedsYouJson(id: id, kind: kind, taskId: taskId, goalId: goalId, detail: detail)
      ..['workerId'] = 'w1';

void main() {
  testWidgets('worker_exited card', (tester) async {
    await _card(tester, _ny('worker_exited', detail: {'exitCode': 1, 'during': 'bun test'}));
    expect(find.text('Toggle in app settings stopped unexpectedly'), findsOneWidget);
    expect(find.textContaining('It stopped with exit 1 during', findRichText: true), findsOneWidget);
    expect(_buttons(tester), ['Restart', 'Hand to a fresh agent', 'Open its terminal']);
  });

  testWidgets('worker exited with null code uses the plain sentence', (tester) async {
    await _card(tester, _ny('worker_exited'));
    expect(find.textContaining('It stopped unexpectedly. Its work is kept.', findRichText: true), findsOneWidget);
  });

  testWidgets('no_proof card', (tester) async {
    await _card(tester, _ny('no_proof'));
    expect(find.text('Marked done without proof'), findsOneWidget);
    expect(
      find.text("The orchestrator says the toggle is done, but the agent's report doesn't back it up."),
      findsOneWidget,
    );
    expect(find.text('The toggle stays open.'), findsOneWidget);
    expect(_buttons(tester), ['Ask for proof', 'Mark done anyway', 'Open its terminal']);
  });

  testWidgets('lead_stopped card', (tester) async {
    await _card(
      tester,
      _ny('lead_stopped', taskId: null, goalId: null),
      onCloseLead: () {},
    );
    expect(find.text('Needs you · the orchestrator'), findsOneWidget);
    expect(find.text('The orchestrator stopped'), findsOneWidget);
    expect(
      find.text("Your tasks finish their current step, then wait until it's back."),
      findsOneWidget,
    );
    expect(_buttons(tester), ['Restart orchestrator', 'Close orchestrator']);
  });

  testWidgets('orchestrator stopped Restart orchestrator answers restart_lead', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, _ny('lead_stopped', taskId: null, goalId: null), sent: sent);
    await tester.tap(find.text('Restart orchestrator'));
    await tester.pump();
    expect(sent.single['choice'], 'restart_lead');
  });

  testWidgets('orchestrator stopped for an unknown vendor offers Close orchestrator, not Restart orchestrator', (tester) async {
    final item = _ny('lead_stopped', taskId: null, goalId: null, detail: {'reason': 'LEAD_VENDOR_UNKNOWN', 'tool': 'foo'});
    await _card(tester, item, onCloseLead: () {});
    expect(find.text('Close orchestrator'), findsOneWidget);
    expect(find.text('Restart orchestrator'), findsNothing);
    expect(find.text("This computer doesn't have the orchestrator's agent (foo) anymore. Your tasks are kept."), findsOneWidget);
    await _card(tester, item);
    expect(find.text('Close orchestrator'), findsNothing);
    expect(find.text('Restart orchestrator'), findsNothing);
  });

  testWidgets('cleanup held Retry answers retry', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, _ny('cleanup_held', detail: {'reason': 'busy'}), sent: sent);
    expect(find.text("Couldn't clean up Rate limit on relay hello"), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(sent.single['choice'], 'retry');
  });

  testWidgets('pinned stack orders by time and excludes mirror, cancel_confirm and unknown', (tester) async {
    final state = leadStateFixture(
      approvals: [leadApprovalJson(id: 'a1', createdAt: leadAt(11, 20))],
      needsYou: [
        leadNeedsYouJson(id: 'm', kind: 'approval', approvalId: 'a1'),
        leadNeedsYouJson(id: 'c', kind: 'cancel_confirm'),
        leadNeedsYouJson(id: 'u', kind: 'unknown'),
        leadNeedsYouJson(id: 'r', kind: 'worker_exited', since: leadAt(11, 10), detail: {'exitCode': 1}),
        leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
      ],
    );
    await _mount(
      tester,
      state,
      (s) => LeadPinnedStack(
        state: s,
        onOpenTask: (_) {},
        approvalKeys: {},
      ),
    );
    expect(find.byType(LeadNeedsYouCard), findsNWidgets(2));
    double y(Finder f) => tester.getTopLeft(f).dy;
    final exited = y(find.text('Rate limit on relay hello stopped unexpectedly'));
    final approval = y(find.text(kLeadApprovalDefaultQuestion));
    final cleanup = y(find.text("Couldn't clean up Rate limit on relay hello"));
    expect(exited, lessThan(approval));
    expect(approval, lessThan(cleanup));
  });

  testWidgets('pinned stack shows an orchestrator prompt that has no task', (tester) async {
    final state = leadStateFixture(
      approvals: [
        leadApprovalJson(
          id: 'lp',
          taskId: null,
          goalId: null,
          kind: 'lead_prompt',
        ),
      ],
    );
    await _mount(
      tester,
      state,
      (s) => LeadPinnedStack(
        state: s,
        onOpenTask: (_) {},
        approvalKeys: {},
      ),
    );
    expect(find.text(kLeadApprovalLeadQuestion), findsOneWidget);
    expect(find.text(kLeadNeedsYouLead), findsOneWidget);
  });

  testWidgets('pinned stack caps at half the screen and scrolls', (tester) async {
    final state = leadStateFixture(
      needsYou: [
        for (var i = 0; i < 6; i++)
          leadNeedsYouJson(id: 'n$i', kind: 'cleanup_held', since: leadAt(11, i), detail: {'reason': 'busy'}),
      ],
      approvals: const [],
    );
    await _mount(
      tester,
      state,
      (s) => Column(
        children: [
          const Spacer(),
          LeadPinnedStack(state: s, onOpenTask: (_) {}, approvalKeys: {}),
        ],
      ),
    );
    final stack = tester.getSize(find.byType(LeadPinnedStack));
    expect(stack.height, lessThanOrEqualTo(400));
    expect(find.descendant(of: find.byType(LeadPinnedStack), matching: find.byType(SingleChildScrollView)), findsOneWidget);
  });

  testWidgets('store write failing shows the warning on top', (tester) async {
    final state = leadStateFixture(
      storeWriteFailing: true,
      approvals: const [],
      needsYou: [leadNeedsYouJson(id: 'b', kind: 'cleanup_held', detail: {'reason': 'busy'})],
    );
    await _mount(
      tester,
      state,
      (s) => LeadPinnedStack(state: s, onOpenTask: (_) {}, approvalKeys: {}),
    );
    final warn = tester.getTopLeft(find.text("Couldn't save the orchestrator's tasks. Retrying.")).dy;
    final card = tester.getTopLeft(find.text("Couldn't clean up Rate limit on relay hello")).dy;
    expect(warn, lessThan(card));
  });

  Map<String, Object?> question(
    String kind, {
    List<Map<String, Object?>> options = const [],
    bool secret = false,
    int more = 0,
    String? workerId = 'w1',
  }) =>
      leadNeedsYouJson(id: 'q1', kind: 'worker_question', goalId: 't1-g2')
        ..['workerId'] = workerId
        ..['question'] = {
          'questionId': 'qq1',
          'kind': kind,
          'prompt': 'Which database?',
          'isSecret': secret,
          'options': options,
          'more': more,
        };

  const pgOptions = [
    {'id': 'a', 'label': 'Postgres', 'description': 'Hosted'},
    {'id': 'b', 'label': 'SQLite'},
  ];

  Finder sendBtn() => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.label == 'Send',
  );

  for (final phone in [false, true]) {
    final size = phone ? const Size(390, 844) : const Size(1000, 800);
    final at = phone ? 'phone' : 'desktop';

    testWidgets('single select answers at once ($at)', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, question('single_select', options: pgOptions), sent: sent, size: size);
      expect(find.text('The agent asks'), findsOneWidget);
      expect(find.text('Which database?'), findsOneWidget);
      expect(find.text('Hosted'), findsOneWidget);
      await tester.tap(find.text('Postgres'));
      await tester.pump();
      expect(sent.single['choice'], 'answer');
      expect(sent.single['optionIds'], ['a']);
      expect(find.text('Step in on your computer.'), findsNothing);
      expect(find.text('Open its terminal'), findsOneWidget);
      final lone = tester.widget<CarbonButton>(
        find.widgetWithText(CarbonButton, 'Open its terminal'),
      );
      expect(lone.kind, CarbonButtonKind.ghost);
      expect(lone.flushStart, isTrue);
      expect(
        tester.getTopLeft(find.text('Open its terminal')).dx,
        closeTo(tester.getTopLeft(find.text('Which database?')).dx, 0.5),
        reason: 'the label lines up with the text above it',
      );
    });
  }

  testWidgets('multi select Send waits for a checked box', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, question('multi_select', options: pgOptions), sent: sent);
    CarbonButton send() => tester.widgetList<CarbonButton>(sendBtn()).first;
    expect(send().onPressed, isNull);
    await tester.tap(find.text('Postgres'));
    await tester.pump();
    await tester.tap(find.text('SQLite'));
    await tester.pump();
    expect(send().onPressed, isNotNull);
    await tester.tap(sendBtn().first);
    await tester.pump();
    expect(sent.single['optionIds'], ['a', 'b']);
  });

  testWidgets('text question sends the typed answer', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, question('text'), sent: sent);
    await tester.enterText(find.byType(EditableText), 'my answer');
    await tester.pump();
    await tester.tap(sendBtn());
    await tester.pump();
    expect(sent.single['choice'], 'answer');
    expect(sent.single['text'], 'my answer');
  });

  testWidgets('a secret question obscures its field', (tester) async {
    await _card(tester, question('text', secret: true));
    expect(tester.widget<EditableText>(find.byType(EditableText)).obscureText, isTrue);
  });

  testWidgets('select kinds send free text and block a bare option number', (tester) async {
    final sent = <Map<String, Object?>>[];
    const numbered = [
      {'id': '0', 'label': 'Yes'},
      {'id': '1', 'label': 'No'},
    ];
    await _card(tester, question('single_select', options: numbered), sent: sent);
    await tester.enterText(find.byType(EditableText), 'maybe');
    await tester.pump();
    await tester.tap(sendBtn());
    await tester.pump();
    expect(sent.single['text'], 'maybe');
    sent.clear();
    for (final typed in ['1', ' 1', '1.0', '0x1']) {
      await tester.enterText(find.byType(EditableText), typed);
      await tester.pump();
      expect(find.text('Pick that option instead of typing its number.'), findsOneWidget, reason: typed);
      expect(tester.widget<CarbonButton>(sendBtn()).onPressed, isNull, reason: typed);
    }
    await tester.enterText(find.byType(EditableText), '2');
    await tester.pump();
    expect(find.text('Pick that option instead of typing its number.'), findsNothing);
    expect(sent, isEmpty);
  });

  testWidgets('the number of an option cut from the card is blocked too', (tester) async {
    final sent = <Map<String, Object?>>[];
    const numbered = [
      {'id': '0', 'label': 'Yes'},
      {'id': '1', 'label': 'No'},
    ];
    await _card(tester, question('multi_select', options: numbered, more: 1), sent: sent);
    for (final typed in ['2', '+0x1']) {
      await tester.enterText(find.byType(EditableText), typed);
      await tester.pump();
      final blocked = typed == '2';
      expect(
        find.text('Pick that option instead of typing its number.'),
        blocked ? findsOneWidget : findsNothing,
        reason: typed,
      );
    }
    await tester.enterText(find.byType(EditableText), '3');
    await tester.pump();
    await tester.tap(sendBtn().last);
    await tester.pump();
    expect(sent.single['text'], '3');
  });

  testWidgets('a question card uses no Material widgets', (tester) async {
    await _card(tester, question('multi_select', options: pgOptions, secret: true));
    expect(find.byType(InkWell), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byType(ElevatedButton), findsNothing);
  });

  testWidgets('more options show the more line', (tester) async {
    await _card(tester, question('single_select', options: pgOptions, more: 3));
    expect(find.text('And 3 more options in its terminal.'), findsOneWidget);
  });

  testWidgets('a question without a worker has no terminal button', (tester) async {
    await _card(tester, question('text', workerId: null));
    expect(find.text('Open its terminal'), findsNothing);
  });

  group('worker_failed', () {
    Map<String, Object?> failed({Map<String, Object?> detail = const {}}) =>
        _ny('worker_failed', detail: detail);

    for (final phone in [false, true]) {
      testWidgets('sign_in card (${phone ? 'phone' : 'desktop'})', (tester) async {
        final sent = <Map<String, Object?>>[];
        await _card(
          tester,
          failed(detail: {'agent': 'Claude Code', 'reason': 'sign_in', 'message': 'm' * 300}),
          sent: sent,
          size: phone ? const Size(390, 844) : const Size(1000, 800),
        );
        expect(find.text("Claude Code can't sign in"), findsOneWidget);
        expect(
          find.textContaining('Sign in to Claude Code on your computer, then press Retry.'),
          findsOneWidget,
        );
        final mono = tester.widget<Text>(find.text('${'m' * 200}\u2026'));
        final ty = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography;
        expect(mono.style?.fontFamily, ty.code.fontFamily);
        expect(find.text('The orchestrator sends it nothing until you press Retry.'), findsOneWidget);
        expect(find.textContaining('Your other tasks keep working.'), findsNothing);
        expect(_buttons(tester), ['Retry', 'Open its terminal', 'Stop task']);
        expect(_kinds(tester), [
          CarbonButtonKind.primary,
          CarbonButtonKind.tertiary,
          CarbonButtonKind.dangerTertiary,
        ]);
        expect(find.byType(CarbonOverflowMenu), findsNothing);
        expect(
          tester.getTopLeft(find.byType(CarbonButton).first).dx,
          tester.getTopLeft(find.text("Claude Code can't sign in")).dx,
          reason: 'the group is left-aligned under the text',
        );
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(sent.single['choice'], 'retry');
      });
    }

    testWidgets('an error card says the orchestrator may act, not that it is held', (tester) async {
      await _card(tester, failed(detail: {'agent': 'Codex', 'reason': 'unknown'}));
      expect(find.text('Codex keeps failing'), findsOneWidget);
      expect(find.text('The orchestrator may try again or hand the task to a fresh agent.'), findsOneWidget);
      expect(find.text('The orchestrator sends it nothing until you press Retry.'), findsNothing);
    });

    testWidgets('without detail the title is generic and no mono line shows', (tester) async {
      await _card(tester, failed());
      expect(find.text('The agent keeps failing'), findsOneWidget);
      final code = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography.code;
      expect(
        find.byWidgetPredicate((w) => w is Text && w.style?.fontFamily == code.fontFamily),
        findsNothing,
      );
    });

    testWidgets('uses no Material widgets', (tester) async {
      await _card(tester, failed());
      expect(find.byType(ElevatedButton), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(Icon), findsNothing);
    });
  });

  group('plain worker question', () {
    Map<String, Object?> plainQuestion({String? handed}) =>
        leadNeedsYouJson(
            id: 'q1',
            kind: 'worker_question',
            goalId: 't1-g2',
            handedReason: handed,
            plain: {
              'prompt': 'Keep the old data?',
              'recommended': 1,
              'options': [
                {
                  'label': 'Throw it away',
                  'answer': {'optionIds': ['a']},
                },
                {
                  'label': 'Keep it',
                  'detail': 'Safer',
                  'answer': {'optionIds': ['b']},
                },
              ],
            },
          )
          ..['workerId'] = 'w1'
          ..['question'] = {
            'questionId': 'qq1',
            'kind': 'single_select',
            'prompt': 'Run migration 0042 destructively?',
            'options': [
              {'id': 'a', 'label': 'Drop'},
              {'id': 'b', 'label': 'Preserve'},
            ],
          };

    for (final phone in [false, true]) {
      final size = phone ? const Size(390, 844) : const Size(1000, 800);
      final at = phone ? 'phone' : 'desktop';

      testWidgets('shows the prompt, one recommended option, sends the index ($at)', (tester) async {
        final sent = <Map<String, Object?>>[];
        await _card(tester, plainQuestion(), sent: sent, size: size);
        expect(find.text('The agent needs your choice'), findsOneWidget);
        expect(find.text('Keep the old data?'), findsOneWidget);
        expect(find.text('Throw it away'), findsOneWidget);
        expect(find.text('Keep it (recommended)'), findsOneWidget);
        expect(find.textContaining('(recommended)'), findsOneWidget);
        expect(find.text('Safer'), findsOneWidget);
        expect(find.text('Run migration 0042 destructively?'), findsNothing);
        await tester.tap(find.text('Throw it away'));
        await tester.pump();
        await tester.tap(find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Send'));
        await tester.pump();
        expect(sent.single['choice'], 'answer');
        expect(sent.single['plainOptionIndex'], 0);
        expect(sent.single.containsKey('optionIds'), isFalse);
        if (phone) {
          for (final t in tester.widgetList<CarbonClickableTile>(find.byType(CarbonClickableTile))) {
            expect(tester.getSize(find.byWidget(t)).height, greaterThanOrEqualTo(44));
          }
          final send = find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Send');
          expect(tester.getSize(send).height, greaterThanOrEqualTo(44));
        }
      });
    }

    testWidgets('typed words are sent as text', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, plainQuestion(), sent: sent);
      await tester.enterText(find.byType(EditableText), 'Archive it first');
      await tester.pump();
      await tester.tap(find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Send'));
      await tester.pump();
      expect(sent.single['text'], 'Archive it first');
      expect(sent.single.containsKey('plainOptionIndex'), isFalse);
    });

    testWidgets("See the agent's question reveals the original and picking sends optionIds", (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, plainQuestion(), sent: sent);
      await tester.tap(find.text("See the agent's question"));
      await tester.pump();
      expect(find.text("Hide the agent's question"), findsOneWidget);
      final prompt = tester.widget<Text>(find.text('Run migration 0042 destructively?'));
      final ty = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography;
      expect(prompt.style?.fontFamily, ty.code.fontFamily);
      await tester.tap(find.text('Preserve'));
      await tester.pump();
      expect(sent.single['optionIds'], ['b']);
      expect(sent.single.containsKey('plainOptionIndex'), isFalse);
    });

    testWidgets('an orchestrator that passed shows the went-to-you line', (tester) async {
      await _card(tester, plainQuestion(handed: 'lead_passed'));
      expect(
        find.text("The orchestrator did not answer, so this is the agent's question as asked."),
        findsOneWidget,
      );
    });

    testWidgets('no line when the owner opened it', (tester) async {
      await _card(tester, plainQuestion(handed: 'user_opened'));
      expect(find.textContaining('The orchestrator did not answer'), findsNothing);
    });

    testWidgets('a row without plain renders the agent question', (tester) async {
      final item = plainQuestion()..remove('plain');
      await _card(tester, item);
      expect(find.text('The agent asks'), findsOneWidget);
      expect(find.text('Run migration 0042 destructively?'), findsOneWidget);
      expect(find.text("See the agent's question"), findsNothing);
    });
  });

  group('orchestrator question', () {
    Map<String, Object?> ask(int n, {String? taskId = 't1'}) => leadNeedsYouJson(
      id: 'lq1',
      kind: 'lead_question',
      taskId: taskId,
      ask: {
        'questions': [
          for (var i = 1; i <= n; i++)
            {
              'id': 'q$i',
              'text': 'Question text $i',
              'options': [
                {'id': 'a', 'label': 'Yes $i', 'recommended': i == 1},
                {'id': 'b', 'label': 'No $i'},
              ],
            },
        ],
      },
    );

    Finder btn(String l) => find.byWidgetPredicate((w) => w is CarbonButton && w.label == l);

    testWidgets('one question is preselected and sends the option', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, ask(1), sent: sent);
      expect(find.text('The orchestrator asks'), findsOneWidget);
      expect(find.text('Yes 1 (recommended)'), findsOneWidget);
      expect(find.textContaining('Your answer counts as your own words.'), findsOneWidget);
      expect(tester.widget<CarbonButton>(btn('Send')).onPressed, isNotNull);
      await tester.tap(btn('Send'));
      await tester.pump();
      expect(sent.single['choice'], 'answer');
      expect(sent.single['answers'], [
        {'questionId': 'q1', 'optionId': 'a'},
      ]);
    });

    testWidgets('typing sends the words', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, ask(1), sent: sent);
      await tester.enterText(find.byType(EditableText), 'Something else');
      await tester.pump();
      await tester.tap(btn('Send'));
      await tester.pump();
      expect(sent.single['answers'], [
        {'questionId': 'q1', 'text': 'Something else'},
      ]);
    });

    testWidgets('three questions stay disabled until complete', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, ask(3), sent: sent);
      expect(find.text('Question 2 of 3'), findsOneWidget);
      expect(tester.widget<CarbonButton>(btn('Send answers')).onPressed, isNull);
      await tester.tap(find.text('No 2'));
      await tester.pump();
      await tester.tap(find.text('Yes 3'));
      await tester.pump();
      expect(tester.widget<CarbonButton>(btn('Send answers')).onPressed, isNotNull);
      await tester.tap(btn('Send answers'));
      await tester.pump();
      expect((sent.single['answers'] as List).length, 3);
    });

    testWidgets('the header names the orchestrator without a task', (tester) async {
      await _card(tester, ask(1, taskId: null));
      expect(find.text('Needs you · the orchestrator'), findsOneWidget);
    });

    testWidgets('the header names the task when there is one', (tester) async {
      await _card(tester, ask(1));
      final title = tester
          .widget<LeadNeedsYouCard>(find.byType(LeadNeedsYouCard))
          .state
          .tasks
          .firstWhere((t) => t.id == 't1')
          .title;
      expect(find.text('Needs you · $title'), findsOneWidget);
      expect(find.text('Needs you · the orchestrator'), findsNothing);
    });
  });

  group('orchestrator unavailable', () {
    Map<String, Object?> unavailable(Map<String, Object?> detail) =>
        leadNeedsYouJson(id: 'lu1', kind: 'lead_unavailable', taskId: null, detail: detail);

    testWidgets('usage limit with a reset time', (tester) async {
      final at = DateTime(2026, 12, 12, 14, 5).millisecondsSinceEpoch;
      await _card(tester, unavailable({'reason': 'usage_limit', 'resetsAt': at}));
      expect(find.text('Orchestrator unavailable'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r"^Back on its own at .*14:05, or wake it now\. Agents' reports wait for it\.$")),
        findsOneWidget,
      );
      expect(_buttons(tester), ['Wake the orchestrator']);
    });

    testWidgets('usage limit without a reset time', (tester) async {
      await _card(tester, unavailable({'reason': 'usage_limit'}));
      expect(find.text('Orchestrator unavailable'), findsOneWidget);
    });

    testWidgets('sign in names the tool', (tester) async {
      await _card(tester, unavailable({'reason': 'sign_in', 'tool': 'claude'}));
      expect(find.text("The orchestrator can't sign in"), findsOneWidget);
      expect(find.text('Sign in to claude on this computer, then wake the orchestrator.'), findsOneWidget);
    });

    testWidgets('an error shows its excerpt in the code style', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, unavailable({'reason': 'error', 'message': 'spawn failed'}), sent: sent);
      expect(find.text('The orchestrator keeps failing'), findsOneWidget);
      final text = tester.widget<Text>(find.text('spawn failed'));
      final ty = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography;
      expect(text.style?.fontFamily, ty.code.fontFamily);
      await tester.tap(find.text('Wake the orchestrator'));
      await tester.pump();
      expect(sent.single['choice'], 'wake_lead');
    });

    testWidgets('while waking the primary is disabled', (tester) async {
      await _card(tester, unavailable({'reason': 'error', 'wokenAt': 5000}));
      expect(find.text('Wake the orchestrator'), findsNothing);
      final wake = tester.widget<CarbonButton>(
        find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Waking the orchestrator…'),
      );
      expect(wake.onPressed, isNull);
    });

    testWidgets('phone buttons are at least 44pt and full width', (tester) async {
      await _card(tester, unavailable({'reason': 'usage_limit'}), size: const Size(390, 844));
      for (final b in tester.widgetList<CarbonButton>(find.byType(CarbonButton))) {
        final size = tester.getSize(find.byWidget(b));
        expect(size.height, greaterThanOrEqualTo(44));
        expect(size.width, greaterThan(300));
      }
    });
  });
}
