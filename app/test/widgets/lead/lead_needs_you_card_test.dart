import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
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
  void Function(String)? onStepIn,
  VoidCallback? onCloseLead,
  VoidCallback? onSee,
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
        onSeeWhatsRunning: onSee ?? () {},
        onStepIn: onStepIn,
        onCloseLead: onCloseLead,
      ),
    ),
    sent: sent,
    size: size,
  );
}

/// Labels of the card's buttons, left to right.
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
  testWidgets('stuck card', (tester) async {
    await _card(tester, _ny('stuck', detail: {'hint': 'try X'}), onStepIn: (_) {});
    expect(find.text('Stuck a second time'), findsOneWidget);
    expect(find.textContaining('Blocks the toggle'), findsOneWidget);
    expect(_buttons(tester), ['Step in', 'Stop task', 'Send hint']);
    expect(find.text("The lead's suggested hint (edit before sending)"), findsOneWidget);
  });

  testWidgets('stuck shows no Step in without a handler', (tester) async {
    await _card(tester, _ny('stuck', detail: {'hint': 'h'}));
    expect(find.text('Step in'), findsNothing);
    expect(find.text('Step in on your computer.'), findsNothing);
  });

  testWidgets('stuck Send hint sends the edited text', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, _ny('stuck', detail: {'hint': 'old'}), sent: sent);
    await tester.enterText(find.byType(EditableText), 'new hint');
    await tester.pump();
    await tester.tap(find.text('Send hint'));
    await tester.pump();
    expect(sent.single['choice'], 'send_hint');
    expect(sent.single['text'], 'new hint');
  });

  testWidgets('runaway card', (tester) async {
    await _card(tester, _ny('runaway', detail: {'count': 40}));
    expect(find.text('The lead was paused'), findsOneWidget);
    expect(
      find.text('I paused the lead: 40 messages in 2 minutes on Rate limit on relay hello. That looks like a loop.'),
      findsOneWidget,
    );
    expect(_buttons(tester), ['See messages', 'Stop task', 'Let it continue']);
  });

  testWidgets('worker_exited card', (tester) async {
    await _card(tester, _ny('worker_exited', detail: {'exitCode': 1, 'during': 'bun test'}));
    expect(find.text('Toggle in app settings stopped unexpectedly'), findsOneWidget);
    expect(find.textContaining('It stopped with exit 1 during', findRichText: true), findsOneWidget);
    expect(_buttons(tester), ['Open its terminal', 'Hand to a fresh agent', 'Restart']);
  });

  testWidgets('worker exited with null code uses the plain sentence', (tester) async {
    await _card(tester, _ny('worker_exited'));
    expect(find.textContaining('It stopped unexpectedly. Its work is kept.', findRichText: true), findsOneWidget);
  });

  testWidgets('no_proof card', (tester) async {
    await _card(tester, _ny('no_proof', detail: {'sha': 'a41d7e0c9b'}));
    expect(find.text('Marked done without proof'), findsOneWidget);
    expect(
      find.text("The lead says the toggle is done, but there's no test result since its last commit (a41d7e0)."),
      findsOneWidget,
    );
    expect(find.text('The toggle stays open, and the merge waits for it.'), findsOneWidget);
    expect(_buttons(tester), ['Open its terminal', 'Mark done anyway', 'Ask for proof']);
  });

  testWidgets('lead_stopped card', (tester) async {
    await _card(tester, _ny('lead_stopped', taskId: null, goalId: null));
    expect(find.text('Needs you · the lead'), findsOneWidget);
    expect(find.text('The lead stopped'), findsOneWidget);
    expect(_buttons(tester), ["See what's running", 'Restart lead']);
  });

  testWidgets('lead stopped Restart lead answers restart_lead', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, _ny('lead_stopped', taskId: null, goalId: null), sent: sent);
    await tester.tap(find.text('Restart lead'));
    await tester.pump();
    expect(sent.single['choice'], 'restart_lead');
  });

  testWidgets('lead stopped for an unknown vendor offers Close lead, not Restart lead', (tester) async {
    final item = _ny('lead_stopped', taskId: null, goalId: null, detail: {'reason': 'LEAD_VENDOR_UNKNOWN', 'tool': 'foo'});
    await _card(tester, item, onCloseLead: () {});
    expect(find.text('Close lead'), findsOneWidget);
    expect(find.text('Restart lead'), findsNothing);
    expect(find.text("This computer doesn't have the lead's agent (foo) anymore. Your tasks are kept."), findsOneWidget);
    await _card(tester, item);
    expect(find.text('Close lead'), findsNothing);
    expect(find.text('Restart lead'), findsNothing);
  });

  testWidgets('base_blocked card', (tester) async {
    await _card(tester, _ny('base_blocked', detail: {'reason': 'BASE_DIRTY'}));
    expect(find.text("Can't merge Rate limit on relay hello yet"), findsOneWidget);
    expect(find.text('Your project folder has uncommitted changes. Commit or stash them, then retry.'), findsOneWidget);
    expect(_buttons(tester), ['Retry']);
  });

  testWidgets('base_blocked final_check_failed has no Retry', (tester) async {
    await _card(tester, _ny('base_blocked', detail: {'reason': 'final_check_failed', 'base': 'development'}));
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Tests failed on development after the merge. The lead will fix it forward.'), findsOneWidget);
  });

  testWidgets('base_blocked partial adds the half-updated line', (tester) async {
    await _card(tester, _ny('base_blocked', detail: {'reason': 'INTERRUPTED', 'partial': true}));
    expect(find.text('Your project folder may be half-updated. Check it before you retry.'), findsOneWidget);
  });

  testWidgets('final_check_blocked card cuts the reason at 200', (tester) async {
    await _card(tester, _ny('final_check_blocked', detail: {'reason': 'x' * 300}));
    expect(find.text("Couldn't run the final check for Rate limit on relay hello"), findsOneWidget);
    expect(find.text('${'x' * 200}…'), findsOneWidget);
    expect(_buttons(tester), ['Retry']);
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
        leadNeedsYouJson(id: 'r', kind: 'runaway', since: leadAt(11, 10), detail: {'count': 9}),
        leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
      ],
    );
    await _mount(
      tester,
      state,
      (s) => LeadPinnedStack(
        state: s,
        onOpenTask: (_) {},
        onSeeWhatsRunning: () {},
        approvalKeys: {},
      ),
    );
    expect(find.byType(LeadNeedsYouCard), findsNWidgets(2));
    double y(Finder f) => tester.getTopLeft(f).dy;
    final runaway = y(find.text('The lead was paused'));
    final approval = y(find.text('Run a database migration?'));
    final cleanup = y(find.text("Couldn't clean up Rate limit on relay hello"));
    expect(runaway, lessThan(approval));
    expect(approval, lessThan(cleanup));
    expect(find.text("It wants to run a command you haven't allowed."), findsOneWidget);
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
          LeadPinnedStack(state: s, onOpenTask: (_) {}, onSeeWhatsRunning: () {}, approvalKeys: {}),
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
      (s) => LeadPinnedStack(state: s, onOpenTask: (_) {}, onSeeWhatsRunning: () {}, approvalKeys: {}),
    );
    final warn = tester.getTopLeft(find.text("Couldn't save the lead's tasks. Retrying.")).dy;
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
        expect(find.text('The lead sends it nothing until you press Retry.'), findsOneWidget);
        expect(find.textContaining('Your other tasks keep working.'), findsOneWidget);
        expect(_buttons(tester), ['Open its terminal', 'Stop task', 'Retry']);
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(sent.single['choice'], 'retry');
      });
    }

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

    testWidgets('a lead that passed shows the went-to-you line', (tester) async {
      await _card(tester, plainQuestion(handed: 'lead_passed'));
      expect(
        find.text("The lead did not answer, so this is the agent's question as asked."),
        findsOneWidget,
      );
    });

    testWidgets('no line when the owner opened it', (tester) async {
      await _card(tester, plainQuestion(handed: 'user_opened'));
      expect(find.textContaining('The lead did not answer'), findsNothing);
    });

    testWidgets('a row without plain renders the agent question', (tester) async {
      final item = plainQuestion()..remove('plain');
      await _card(tester, item);
      expect(find.text('The agent asks'), findsOneWidget);
      expect(find.text('Run migration 0042 destructively?'), findsOneWidget);
      expect(find.text("See the agent's question"), findsNothing);
    });
  });

  group('lead question', () {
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
      expect(find.text('The lead asks'), findsOneWidget);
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

    testWidgets('the header names the lead without a task', (tester) async {
      await _card(tester, ask(1, taskId: null));
      expect(find.text('Needs you · the lead'), findsOneWidget);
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
      expect(find.text('Needs you · the lead'), findsNothing);
    });
  });

  group('lead unavailable', () {
    Map<String, Object?> unavailable(Map<String, Object?> detail) =>
        leadNeedsYouJson(id: 'lu1', kind: 'lead_unavailable', taskId: null, detail: detail);

    testWidgets('usage limit with a reset time', (tester) async {
      final at = DateTime(2026, 12, 12, 14, 5).millisecondsSinceEpoch;
      await _card(tester, unavailable({'reason': 'usage_limit', 'resetsAt': at}));
      expect(find.textContaining('Lead unavailable · resets '), findsOneWidget);
      expect(find.textContaining('14:05'), findsWidgets);
      expect(
        find.text("Your tasks keep their place. Antgrid holds the lead's messages until you wake it."),
        findsOneWidget,
      );
      expect(_buttons(tester), ["See what's running", 'Wake the lead']);
    });

    testWidgets('usage limit without a reset time', (tester) async {
      await _card(tester, unavailable({'reason': 'usage_limit'}));
      expect(find.text('Lead unavailable'), findsOneWidget);
    });

    testWidgets('sign in names the tool', (tester) async {
      await _card(tester, unavailable({'reason': 'sign_in', 'tool': 'claude'}));
      expect(find.text("The lead can't sign in"), findsOneWidget);
      expect(find.text('Sign in to claude on this computer, then wake the lead.'), findsOneWidget);
    });

    testWidgets('an error shows its excerpt in the code style', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, unavailable({'reason': 'error', 'message': 'spawn failed'}), sent: sent);
      expect(find.text('The lead keeps failing'), findsOneWidget);
      final text = tester.widget<Text>(find.text('spawn failed'));
      final ty = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography;
      expect(text.style?.fontFamily, ty.code.fontFamily);
      await tester.tap(find.text('Wake the lead'));
      await tester.pump();
      expect(sent.single['choice'], 'wake_lead');
    });

    testWidgets('while waking the primary is disabled', (tester) async {
      await _card(tester, unavailable({'reason': 'error', 'wokenAt': 5000}));
      expect(find.text('Wake the lead'), findsNothing);
      final wake = tester.widget<CarbonButton>(
        find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Waking the lead…'),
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

  testWidgets('the stuck card carries the new body copy', (tester) async {
    await _card(tester, _ny('stuck', detail: {'hint': 'h'}));
    expect(
      find.text('The lead changed course and the task still made no progress, so it stopped and is asking you.'),
      findsOneWidget,
    );
  });
}
