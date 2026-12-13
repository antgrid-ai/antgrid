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
    final y = (Finder f) => tester.getTopLeft(f).dy;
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
}
