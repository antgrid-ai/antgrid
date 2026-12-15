import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/widgets/lead/lead_hand_off_card.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Future<void> _pump(
  WidgetTester tester,
  Map<String, Object?> landing, {
  List<Map<String, Object?>>? sent,
  LeadOutcome Function(Map<String, Object?>)? reply,
  List<String>? opened,
  bool phone = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1280, 800);
  addTearDown(tester.view.reset);
  final state = leadStateFixture(landings: [landing]);
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(state: state, sentLog: sent, reply: reply),
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: phone ? 360 : 600,
                child: LeadHandOffCard(
                  landing: state.landings.single,
                  state: state,
                  openUrl: (_, url) async => opened?.add(url),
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

Map<String, Object?> _ready({
  String? remote = 'origin',
  Map<String, Object?>? publish,
  String state = 'ready',
}) => leadLandingJson(
  'l1',
  state: state,
  remote: remote,
  taskIds: const ['t2', 't3'],
  landedCount: 2,
  readyAt: leadAt(12, 5),
  publish: publish,
);

Finder _create() => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.label == 'Create PR',
);

void main() {
  testWidgets('ready: summary, source, helper and a primary Create PR', (
    tester,
  ) async {
    await _pump(tester, _ready());
    expect(find.text('Ready to hand off'), findsOneWidget);
    expect(find.text('2 tasks landed on feat/settings'), findsOneWidget);
    expect(find.text('From development · not pushed'), findsOneWidget);
    expect(
      find.text(
        'An agent sends feat/settings to origin and opens one pull request '
        'into development. Nothing else is pushed.',
      ),
      findsOneWidget,
    );
    expect(tester.widget<CarbonButton>(_create()).onPressed, isNotNull);
    expect(find.text('Lead · 12:05'), findsOneWidget);
  });

  testWidgets('one landed task reads in the singular', (tester) async {
    await _pump(
      tester,
      leadLandingJson('l1', state: 'ready', landedCount: 1),
    );
    expect(find.text('1 task landed on feat/settings'), findsOneWidget);
  });

  testWidgets('no remote disables Create PR and says why', (tester) async {
    await _pump(tester, _ready(remote: null));
    expect(tester.widget<CarbonButton>(_create()).onPressed, isNull);
    expect(
      find.text('This project has no remote to send feat/settings to.'),
      findsOneWidget,
    );
  });

  testWidgets('a failed earlier try adds the retry line next to Create PR', (
    tester,
  ) async {
    await _pump(
      tester,
      _ready(
        publish: {
          'taskId': 't2',
          'requestedAt': leadAt(12, 6),
          'failedAt': leadAt(12, 9),
        },
      ),
    );
    expect(
      find.text("The last try didn't finish. Press Create PR to try again."),
      findsOneWidget,
    );
    expect(tester.widget<CarbonButton>(_create()).onPressed, isNotNull);
  });

  testWidgets('no retry line before any try', (tester) async {
    await _pump(tester, _ready());
    expect(find.textContaining("didn't finish"), findsNothing);
  });

  testWidgets('tapping Create PR sends create_pr with the landing id', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, _ready(), sent: sent);
    await tester.tap(_create());
    await tester.pump();
    expect(sent.single, {'kind': 'create_pr', 'landingId': 'l1'});
  });

  testWidgets('a refusal toasts its copy and the button comes back', (
    tester,
  ) async {
    await _pump(
      tester,
      _ready(),
      reply: (_) => const LeadRefused('LANDING_MOVED'),
    );
    await tester.tap(_create());
    await tester.pump();
    await tester.pump();
    expect(
      find.text(
        'That branch was changed outside Antgrid. Check it before opening a pull request.',
      ),
      findsOneWidget,
    );
    expect(tester.widget<CarbonButton>(_create()).onPressed, isNotNull);
  });

  testWidgets('publishing shows the opening line and no button', (
    tester,
  ) async {
    await _pump(tester, _ready(state: 'publishing'));
    expect(find.text('Opening pull request…'), findsOneWidget);
    expect(_create(), findsNothing);
  });

  testWidgets('published shows the host in mono and opens only https', (
    tester,
  ) async {
    final opened = <String>[];
    await _pump(
      tester,
      _ready(
        state: 'published',
        publish: {
          'taskId': 't2',
          'requestedAt': leadAt(12, 6),
          'prUrl': 'https://github.com/antgrid-ai/antgrid/pull/9',
        },
      ),
      opened: opened,
    );
    expect(find.text('Pull request opened'), findsOneWidget);
    final host = find.text('github.com');
    expect(host, findsOneWidget);
    final code = CarbonTheme.of(tester.element(host)).typography.code;
    expect(tester.widget<Text>(host).style?.fontFamily, code.fontFamily);
    await tester.tap(find.text('Open pull request'));
    await tester.pump();
    expect(opened, ['https://github.com/antgrid-ai/antgrid/pull/9']);
  });

  for (final url in ['http://github.com/x/pull/9', 'javascript:alert(1)']) {
    testWidgets('published with $url offers no link', (tester) async {
      await _pump(
        tester,
        _ready(
          state: 'published',
          publish: {'taskId': 't2', 'requestedAt': leadAt(12, 6), 'prUrl': url},
        ),
      );
      expect(find.text('Pull request opened'), findsOneWidget);
      expect(find.text('Open pull request'), findsNothing);
    });
  }

  testWidgets('phone: Create PR spans the card and is at least 44 tall', (
    tester,
  ) async {
    await _pump(tester, _ready(), phone: true);
    final size = tester.getSize(_create());
    expect(size.height, greaterThanOrEqualTo(44));
    final card = tester.getSize(
      find.ancestor(
        of: find.text('Ready to hand off'),
        matching: find.byType(DecoratedBox),
      ).first,
    );
    expect(size.width, closeTo(card.width - 2 * CarbonSpacing.spacing04, 1));
  });

  testWidgets('phone: the Open pull request link is at least 44 tall', (
    tester,
  ) async {
    await _pump(
      tester,
      _ready(
        state: 'published',
        publish: {
          'taskId': 't2',
          'requestedAt': leadAt(12, 6),
          'prUrl': 'https://github.com/a/b/pull/1',
        },
      ),
      phone: true,
    );
    final link = find.byWidgetPredicate(
      (w) => w is CarbonLink && w.label == 'Open pull request',
    );
    expect(tester.getSize(link).height, greaterThanOrEqualTo(44));
  });
}
