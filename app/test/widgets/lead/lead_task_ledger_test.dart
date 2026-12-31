import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_task_ledger.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/icon_beside.dart';
import '../../lead/lead_fixtures.dart';

Future<void> _pump(
  WidgetTester tester, {
  List<Map<String, Object?>>? sent,
  String? base = 'development',
}) async {
  tester.view.physicalSize = const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = leadStateFixture();
  final detail = LeadTaskDetailModel.fromJson(
    {
      ...Map<String, dynamic>.from(leadDetailJson()),
      if (base != null)
        'base': {'branch': base, 'by': 'user', 'at': leadAt(10, 3)},
    },
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(
        state: state,
        details: {'t1': detail},
        sentLog: sent,
      ),
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: CarbonDensity.compact,
            child: SingleChildScrollView(
              child: LeadTaskLedger(task: state.taskById('t1')!),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.text('More · Proof · Safeguards'));
  await tester.pump();
}

void main() {
  testWidgets('only Proof and Safeguards are offered', (tester) async {
    await _pump(tester);
    final tabs = tester.widget<CarbonTabs<LeadLedgerSection>>(
      find.byType(CarbonTabs<LeadLedgerSection>),
    );
    expect([for (final o in tabs.tabs) o.label], ['Proof', 'Safeguards']);
  });

  testWidgets('More is a ghost button with a chevron for its state', (
    tester,
  ) async {
    await _pump(tester);
    CarbonButton button(String label) => tester.widget<CarbonButton>(
      find.byWidgetPredicate((w) => w is CarbonButton && w.label == label),
    );
    final open = button('More');
    expect(open.kind, CarbonButtonKind.ghost);
    expect(open.neutral, isTrue);
    expect(open.expanded, isTrue);
    expect((open.icon! as CarbonIcon).icon, CarbonIcons.chevronUp);
    await tester.tap(find.text('More'));
    await tester.pump();
    final closed = button('More · Proof · Safeguards');
    expect(closed.expanded, isFalse);
    expect((closed.icon! as CarbonIcon).icon, CarbonIcons.chevronDown);
  });

  testWidgets('proof shows the needs line per kind', (tester) async {
    await _pump(tester);
    expect(
      find.text("Toggle in app settings · needs the agent's report to say the tests pass"),
      findsOneWidget,
    );
    expect(
      find.text(
        "Merge into development · needs the agent's report to confirm the merge into development",
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        "Update the relay README · needs the agent's findings, quoted from its output",
      ),
      findsOneWidget,
    );
  });

  testWidgets('routine safeguards fold', (tester) async {
    await _pump(tester);
    await tester.tap(find.text('Safeguards'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('routine'), findsOneWidget);
    expect(find.textContaining('git status'), findsNothing);
    expect(
      iconBeside(tester, find.text('1 routine')),
      CarbonIcons.chevronDown,
    );
    await tester.tap(find.text('1 routine'));
    await tester.pump();
    expect(find.textContaining('routine'), findsNWidgets(2));
    expect(
      iconBeside(tester, find.text('1 routine')),
      CarbonIcons.chevronUp,
    );
  });

  testWidgets('safeguard Undo sends undo_safeguard', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(find.text('Safeguards'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('A copy was saved first.'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(sent.single['kind'], 'undo_safeguard');
    expect(sent.single['safeguardId'], 'sg1');
  });

  testWidgets('a merge need with no base asks for one', (tester) async {
    await _pump(tester, base: null);
    expect(find.text('Merge into development · $kLeadBaseRequired'), findsOneWidget);
  });

  testWidgets('a merge need names the picked base', (tester) async {
    await _pump(tester, base: 'main');
    expect(
      find.text('Merge into development · ${leadNeedsMerge('main')}'),
      findsOneWidget,
    );
  });

  testWidgets('a merge goal that names its branch wins over the base', (
    tester,
  ) async {
    final state = leadStateFixture();
    final detail = LeadTaskDetailModel.fromJson({
      ...Map<String, dynamic>.from(leadDetailJson()),
      'goals': [
        {
          ...Map<String, dynamic>.from(
            (leadDetailJson()['goals']! as List)[2] as Map,
          ),
          'proof': {'kind': 'merge', 'into': 'release'},
        },
      ],
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: leadTestOverrides(state: state, details: {'t1': detail}),
        child: MaterialApp(
          theme: buildAbTheme(),
          home: Scaffold(
            body: AbCarbonScope(
              density: CarbonDensity.compact,
              child: SingleChildScrollView(
                child: LeadTaskLedger(task: state.taskById('t1')!),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('More · Proof · Safeguards'));
    await tester.pump();
    expect(
      find.text('Merge into development · ${leadNeedsMerge('release')}'),
      findsOneWidget,
    );
  });

  for (final (name, workers, intro) in [
    ('only sessions the user handed over', [true], findsNothing),
    ('an agent of its own too', [true, false], findsOneWidget),
  ]) {
    testWidgets('how it is done with $name', (tester) async {
      final state = leadStateFixture(
        workers: [
          for (final (i, handedOver) in workers.indexed)
            {
              ...leadWorkerJson(sessionId: 'w$i'),
              if (handedOver) 'handedOver': true,
            },
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: leadTestOverrides(state: state),
          child: MaterialApp(
            theme: buildAbTheme(),
            home: AbCarbonScope(
              child: Builder(
                builder: (context) => CarbonButton(
                  label: 'open',
                  onPressed: () =>
                      showLeadHowItsDone(context, taskIds: const []),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text(kLeadOpenItsTerminal), findsNWidgets(workers.length));
      expect(find.text(kLeadHowItsDoneIntro), intro);
      expect(find.text(kLeadHowItsDoneHidden), intro);
    });
  }
}
