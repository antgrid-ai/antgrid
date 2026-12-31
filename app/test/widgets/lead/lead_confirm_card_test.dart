import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_confirm_card.dart';
import 'package:antgrid/widgets/lead/lead_decision_list.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Future<LeadTaskModel> _pump(
  WidgetTester tester, {
  bool full = true,
  bool withBase = true,
  bool reportOnly = false,
  Object? firstStop,
  List<Map<String, Object?>>? sent,
  LeadOutcome Function(Map<String, Object?>)? reply,
  bool phone = false,
  List<Map<String, Object?>>? decisions,
  String? newBranch,
  Map<String, Object?>? base,
  String? digest,
  Map<String, Object?>? lead,
  Map<String, Object?>? handOver,
  List<Map<String, Object?>> otherTasks = const [],
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone
      ? const Size(390, 844)
      : const Size(1280, 800);
  addTearDown(tester.view.reset);
  final json = leadDraftJson(withBase: withBase, digest: digest);
  if (reportOnly) {
    json['goals'] = [
      {
        ...((json['goals'] as List).first as Map<String, Object?>),
        'proof': {'kind': 'report'},
      },
    ];
  }
  if (firstStop != null) {
    final goals = json['goals'] as List;
    json['goals'] = [
      {...(goals.first as Map<String, Object?>), 'stop': firstStop},
      ...goals.skip(1),
    ];
  }
  if (base != null) json['base'] = base;
  if (handOver != null) json['handOver'] = handOver;
  if (newBranch != null) {
    json['newBranch'] = {'name': newBranch, 'at': leadAt(11, 40)};
  }
  final state = leadStateFixture(
    tasks: [json, ...otherTasks],
    decisions: decisions,
    lead: lead,
  );
  final task = state.tasks.firstWhere((t) => t.id == json['id']);
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(state: state, sentLog: sent, reply: reply),
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: Scaffold(
            body: SingleChildScrollView(
              child: Center(
                child: SizedBox(
                  width: phone ? 360 : 700,
                  child: LeadConfirmCard(task: task, full: full),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return task;
}

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.label == label,
);

Finder _link(String label) =>
    find.byWidgetPredicate((w) => w is CarbonLink && w.label == label);

CarbonIcons? _chevron(WidgetTester tester, String label) =>
    (tester.widget<CarbonButton>(_button(label)).icon as CarbonIcon?)?.icon;

const _leadWithMode = {
  'sessionId': 's-lead',
  'tool': 'claude',
  'status': 'running',
  'concurrency': 3,
  'workerMode': 'auto',
};

void main() {
  testWidgets('a draft that continues a session needs no branch', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      withBase: false,
      sent: sent,
      handOver: {
        'sessionId': 's1',
        'name': 'Login fix',
        'tool': 'claude',
        'step': 'planned',
        'since': 1,
      },
    );
    expect(find.text(leadHandOverDraft('Login fix')), findsOneWidget);
    expect(find.text(kLeadBaseRequired), findsNothing);
    expect(_link(kLeadChangeBase), findsNothing);
    final start = tester
        .widgetList<CarbonButton>(find.byType(CarbonButton))
        .firstWhere((b) => b.label != null && b.label!.startsWith('Start'));
    expect(start.onPressed, isNotNull);
  });

  group('worker settings', () {
    final mode = find.byKey(const ValueKey('lead-worker-mode'));

    for (final full in [true, false]) {
      testWidgets('show above Start until the first task starts (full: $full)', (
        tester,
      ) async {
        await _pump(tester, full: full, lead: _leadWithMode);
        expect(mode, findsOneWidget);
        expect(find.text('Workers: Auto'), findsOneWidget);
        expect(find.text('3 at once'), findsOneWidget);
        expect(
          tester.getTopLeft(mode).dy,
          lessThan(tester.getTopLeft(_button('Start')).dy),
        );
      });
    }

    testWidgets('leave the draft once any task has started', (tester) async {
      await _pump(
        tester,
        lead: _leadWithMode,
        otherTasks: [leadTaskJson('t1', state: 'done')],
      );
      expect(mode, findsNothing);
    });
  });

  testWidgets('full card lists goals, keeps quotes to hover, Start left of Cancel', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.text('Goals'), findsOneWidget);
    expect(find.text('1 · Add the toggle'), findsOneWidget);
    expect(find.textContaining('“add a settings toggle”'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is CarbonTooltip && w.message == '“add a settings toggle”',
      ),
      findsOneWidget,
    );
    expect(find.text('Only after goals 1 are done'), findsOneWidget);
    expect(find.textContaining("Here's how I read it"), findsNothing);
    expect(find.text('Or reply to change anything'), findsNothing);
    expect(
      tester.getTopLeft(_button('Start')).dx,
      lessThan(tester.getTopLeft(_button('Cancel')).dx),
    );
  });

  testWidgets('merge goal reads Merge with no Edit or Remove', (tester) async {
    await _pump(tester);
    expect(find.text('2 · Merge into development'), findsOneWidget);
    // Only the ordinary goal offers either action.
    expect(_link('Edit'), findsOneWidget);
    expect(_link('Remove'), findsOneWidget);
    final merge = tester.getCenter(find.text('2 · Merge into development'));
    expect(tester.getCenter(_link('Edit')).dy, lessThan(merge.dy));
  });

  testWidgets('Start sends start_task', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_button('Start'));
    await tester.pump();
    expect(sent.single, {'kind': 'start_task', 'taskId': 'd1'});
  });

  testWidgets('Start sends the fingerprint of the draft it showed', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent, digest: 'dg1');
    await tester.tap(_button('Start'));
    await tester.pump();
    expect(sent.single, {
      'kind': 'start_task',
      'taskId': 'd1',
      'digest': 'dg1',
    });
  });

  testWidgets('rename edits the title through edit_draft', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_link('Rename'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'Settings toggle');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(sent.single, {
      'kind': 'edit_draft',
      'taskId': 'd1',
      'title': 'Settings toggle',
    });
    await tester.pump();
    expect(find.byType(EditableText), findsNothing);
  });

  testWidgets('editing a goal sends its new title', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_link('Edit'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'Add the switch');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(sent.single['kind'], 'edit_draft');
    expect(sent.single['goalEdits'], [
      {'goalId': 'd1-g1', 'title': 'Add the switch'},
    ]);
  });

  testWidgets('removing a goal sends its id', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_link('Remove'));
    await tester.pump();
    expect(sent.single['removeGoalIds'], ['d1-g1']);
  });

  testWidgets('adding a goal sends add_goal', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_link('+ Add a goal'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'Write docs');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(sent.single, {
      'kind': 'add_goal',
      'taskId': 'd1',
      'text': 'Write docs',
    });
  });

  testWidgets('compact card expands in place on Details', (tester) async {
    await _pump(tester, full: false);
    expect(find.text('2 goals · Add the toggle'), findsOneWidget);
    expect(find.text('Goals'), findsNothing);
    await tester.tap(_button('Details'));
    await tester.pump();
    expect(find.text('Goals'), findsOneWidget);
    expect(find.text('2 goals · Add the toggle'), findsNothing);
  });

  testWidgets('Details is a ghost button whose label lines up with the text', (
    tester,
  ) async {
    await _pump(tester, full: false);
    final button = tester.widget<CarbonButton>(_button('Details'));
    expect(button.kind, CarbonButtonKind.ghost);
    expect(button.neutral, isTrue);
    expect(button.expanded, isFalse);
    expect(_chevron(tester, 'Details'), CarbonIcons.chevronDown);
    expect(
      tester.getTopLeft(find.text('Details')).dx,
      tester.getTopLeft(find.text('2 goals · Add the toggle')).dx,
    );
  });

  testWidgets('busy start keeps the card and toasts', (tester) async {
    await _pump(tester, reply: (_) => const LeadRefused('TASK_BUSY'));
    await tester.tap(_button('Start'));
    await tester.pump();
    await tester.pump();
    expect(
      find.text('Antgrid is still working on this task. Try again in a moment.'),
      findsOneWidget,
    );
    expect(_button('Start'), findsOneWidget);
    expect(
      tester.widget<CarbonButton>(_button('Start')).onPressed,
      isNotNull,
    );
  });

  Finder mono(WidgetTester tester, String text) {
    final code = CarbonTheme.of(
      tester.element(find.byType(LeadConfirmCard)),
    ).typography.code;
    return find.byWidgetPredicate(
      (w) =>
          w is RichText &&
          w.text.toPlainText().contains(text) &&
          _hasSpanInFamily(w.text, text, code.fontFamily!),
    );
  }

  testWidgets('full card shows the base and nothing is sent on mount', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    expect(find.textContaining('Lands on ', findRichText: true), findsOneWidget);
    expect(mono(tester, 'development'), findsOneWidget);
    expect(_link('Edit'), findsOneWidget);
    expect(sent, isEmpty);
  });

  testWidgets('compact card shows the same base line', (tester) async {
    await _pump(tester, full: false);
    expect(find.textContaining('Lands on ', findRichText: true), findsOneWidget);
    expect(mono(tester, 'development'), findsOneWidget);
    expect(_link('Change'), findsNothing);
  });

  testWidgets('Change lists branches and choosing one edits the draft', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      sent: sent,
      reply: (a) => a['kind'] == 'list_branches'
          ? const LeadOk({
              'branches': ['development', 'main'],
            })
          : const LeadOk({}),
    );
    await tester.tap(_link('Change'));
    await tester.pump();
    await tester.pump();
    expect(sent.single, {'kind': 'list_branches'});
    await tester.tap(find.byType(CarbonDropdown<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('main').last);
    await tester.pumpAndSettle();
    expect(sent.last, {'kind': 'edit_draft', 'taskId': 'd1', 'base': 'main'});
    expect(find.byType(CarbonDropdown<String>), findsNothing);
  });

  testWidgets('agent branches name their task, and one still being written '
      'cannot be picked', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      sent: sent,
      reply: (a) => a['kind'] == 'list_branches'
          ? const LeadOk({
              'branches': ['development', 'orchestrator/a/claude', 'orchestrator/b/codex'],
              'agentBranches': [
                {
                  'branch': 'orchestrator/a/claude',
                  'taskId': 't-a',
                  'title': 'Fix login',
                  'agentRunning': false,
                },
                {
                  'branch': 'orchestrator/b/codex',
                  'taskId': 't-b',
                  'title': 'Dark theme',
                  'agentRunning': true,
                },
              ],
            })
          : const LeadOk({}),
    );
    await tester.tap(_link('Change'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byType(CarbonDropdown<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('orchestrator/b/codex · Dark theme').last);
    await tester.pumpAndSettle();
    expect(sent.where((a) => a['kind'] == 'edit_draft'), isEmpty);
    await tester.tap(find.text('orchestrator/a/claude · Fix login').last);
    await tester.pumpAndSettle();
    expect(sent.last, {
      'kind': 'edit_draft',
      'taskId': 'd1',
      'base': 'orchestrator/a/claude',
    });
  });

  testWidgets('Escape puts the base line back without editing', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      sent: sent,
      reply: (a) => a['kind'] == 'list_branches'
          ? const LeadOk({
              'branches': ['development', 'main'],
            })
          : const LeadOk({}),
    );
    await tester.tap(_link('Change'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CarbonDropdown<String>), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(CarbonDropdown<String>), findsNothing);
    expect(_link('Change'), findsOneWidget);
    expect(sent, [
      {'kind': 'list_branches'},
    ]);
  });

  LeadOutcome branches(Map<String, Object?> a) => a['kind'] == 'list_branches'
      ? LeadOk({
          'branches': [
            'development',
            for (var i = 0; i < 12; i++) 'feature-$i',
          ],
        })
      : const LeadOk({});

  Future<void> openPicker(WidgetTester tester) async {
    await tester.tap(_link('Change'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CarbonDropdown<String>), findsOneWidget);
  }

  for (final phone in [false, true]) {
    final surface = phone ? 'phone' : 'desktop';

    testWidgets('$surface: a tap outside the closed picker puts the base '
        'line back without editing', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _pump(tester, sent: sent, reply: branches, phone: phone);
      await openPicker(tester);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonDropdown<String>), findsNothing);
      expect(_link('Change'), findsOneWidget);
      expect(sent, [
        {'kind': 'list_branches'},
      ]);
    });

    testWidgets('$surface: a tap outside the open list closes the picker too', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await _pump(tester, sent: sent, reply: branches, phone: phone);
      await openPicker(tester);
      await tester.tap(find.byType(CarbonDropdown<String>));
      await tester.pumpAndSettle();
      expect(find.text('feature-0'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.text('feature-0'), findsNothing);
      expect(find.byType(CarbonDropdown<String>), findsNothing);
      expect(sent.where((m) => m['kind'] == 'edit_draft'), isEmpty);
    });

    testWidgets('$surface: re-picking the current branch closes the picker', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await _pump(tester, sent: sent, reply: branches, phone: phone);
      await openPicker(tester);
      await tester.tap(find.byType(CarbonDropdown<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('development').last);
      await tester.pumpAndSettle();
      expect(find.byType(CarbonDropdown<String>), findsNothing);
      expect(_link('Change'), findsOneWidget);
      expect(sent.where((m) => m['kind'] == 'edit_draft'), isEmpty);
    });

    testWidgets('$surface: scrolling the open list keeps the picker', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await _pump(tester, sent: sent, reply: branches, phone: phone);
      await openPicker(tester);
      await tester.tap(find.byType(CarbonDropdown<String>));
      await tester.pumpAndSettle();
      await tester.drag(find.text('feature-1'), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonDropdown<String>), findsOneWidget);
      expect(find.text('feature-11'), findsOneWidget);
      await tester.tap(find.text('feature-11'));
      await tester.pumpAndSettle();
      expect(sent.last, {
        'kind': 'edit_draft',
        'taskId': 'd1',
        'base': 'feature-11',
      });
      expect(find.byType(CarbonDropdown<String>), findsNothing);
    });
  }

  testWidgets('a refused base edit keeps the picker open', (tester) async {
    await _pump(
      tester,
      reply: (a) => a['kind'] == 'list_branches'
          ? branches(a)
          : const LeadRefused('TASK_BUSY'),
    );
    await openPicker(tester);
    await tester.tap(find.byType(CarbonDropdown<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('feature-0'));
    await tester.pumpAndSettle();
    expect(find.byType(CarbonDropdown<String>), findsOneWidget);
  });

  testWidgets('opening another edit closes the base picker', (tester) async {
    await _pump(tester);
    await tester.tap(_link('Change'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CarbonDropdown<String>), findsOneWidget);
    await tester.tap(_link('Rename'));
    await tester.pump();
    expect(find.byType(CarbonDropdown<String>), findsNothing);
    await tester.tap(_link('Change'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CarbonDropdown<String>), findsOneWidget);
    expect(find.byType(CarbonTextInput), findsNothing);
  });

  testWidgets('a report-only draft reads Works from', (tester) async {
    await _pump(tester, reportOnly: true);
    expect(find.textContaining('Works from ', findRichText: true), findsOneWidget);
  });

  testWidgets('no base blocks Start on a merging draft', (tester) async {
    await _pump(tester, withBase: false);
    expect(find.text('Pick the branch this task merges into.'), findsOneWidget);
    expect(tester.widget<CarbonButton>(_button('Start')).onPressed, isNull);
  });

  testWidgets('no base blocks the compact Start too', (tester) async {
    await _pump(tester, full: false, withBase: false);
    expect(find.text('Pick the branch this task merges into.'), findsOneWidget);
    expect(tester.widget<CarbonButton>(_button('Start')).onPressed, isNull);
  });

  testWidgets('no base on a report-only draft leaves Start enabled', (
    tester,
  ) async {
    await _pump(tester, withBase: false, reportOnly: true);
    expect(find.text('Works from the checked-out commit'), findsOneWidget);
    expect(tester.widget<CarbonButton>(_button('Start')).onPressed, isNotNull);
  });

  testWidgets('an unreadable branch list says so without a toast', (
    tester,
  ) async {
    await _pump(
      tester,
      reply: (a) => a['kind'] == 'list_branches'
          ? const LeadOk({'branches': <String>[], 'readFailed': true})
          : const LeadOk({}),
    );
    await tester.tap(_link('Change'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byType(CarbonDropdown<String>));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't read the branches."), findsOneWidget);
    expect(find.byType(CarbonToast), findsNothing);
  });

  testWidgets('full card lists this draft decisions read-only', (tester) async {
    await _pump(
      tester,
      decisions: [
        leadDecisionJson('d-1', taskId: 'd1'),
        leadDecisionJson('d-2', taskId: 'd1', text: 'No new packages'),
        leadDecisionJson('d-x', taskId: 't9', text: 'Other task'),
      ],
    );
    expect(find.text('Use the existing token set'), findsNothing);
    expect(_chevron(tester, '2 decisions'), CarbonIcons.chevronDown);
    await tester.tap(_button('2 decisions'));
    await tester.pump();
    expect(_chevron(tester, '2 decisions'), CarbonIcons.chevronUp);
    expect(find.text('Use the existing token set'), findsOneWidget);
    expect(find.text('No new packages'), findsOneWidget);
    expect(find.text('Other task'), findsNothing);
    expect(find.bySemanticsLabel('Decision options'), findsNothing);
    expect(find.byType(LeadDecisionList), findsOneWidget);
    expect(find.textContaining('Start approves'), findsNothing);
  });

  testWidgets('full card with no decisions has no decisions link', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.textContaining('decision'), findsNothing);
  });

  testWidgets('compact card counts the decisions', (tester) async {
    await _pump(
      tester,
      full: false,
      decisions: [
        leadDecisionJson('d-1', taskId: 'd1'),
        leadDecisionJson('d-2', taskId: 'd1', text: 'No new packages'),
      ],
    );
    expect(find.textContaining('2 decisions'), findsOneWidget);
  });

  testWidgets('compact card says 1 decision for one', (tester) async {
    await _pump(
      tester,
      full: false,
      decisions: [leadDecisionJson('d-1', taskId: 'd1')],
    );
    expect(find.textContaining('1 decision'), findsOneWidget);
    expect(find.textContaining('1 decisions'), findsNothing);
  });

  testWidgets('compact card without decisions adds no count', (tester) async {
    await _pump(tester, full: false);
    expect(find.textContaining('decision'), findsNothing);
  });

  testWidgets('a new branch reads Works on new branch and where it is cut from', (
    tester,
  ) async {
    await _pump(tester, newBranch: 'feat/settings');
    expect(
      find.textContaining('Works on new branch ', findRichText: true),
      findsOneWidget,
    );
    expect(mono(tester, 'feat/settings'), findsOneWidget);
    expect(
      find.textContaining(' · from ', findRichText: true),
      findsOneWidget,
    );
    expect(mono(tester, 'development'), findsOneWidget);
  });

  testWidgets('an unreachable bridge reads the same, also without a toast', (
    tester,
  ) async {
    await _pump(
      tester,
      reply: (a) => a['kind'] == 'list_branches'
          ? const LeadUnreachable()
          : const LeadOk({}),
    );
    await tester.tap(_link('Change'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byType(CarbonDropdown<String>));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't read the branches."), findsOneWidget);
    expect(find.byType(CarbonToast), findsNothing);
  });

  for (final phone in [false, true]) {
    testWidgets('a stop shows between the draft goals (phone: $phone)', (
      tester,
    ) async {
      await _pump(tester, phone: phone, firstStop: {'kind': 'user'});
      final line = tester.getRect(find.text('Stops here for your OK'));
      expect(
        line.top,
        greaterThanOrEqualTo(
          tester.getRect(find.textContaining('Add the toggle')).bottom,
        ),
      );
      expect(
        line.bottom,
        lessThanOrEqualTo(
          tester.getRect(find.textContaining('2 · ')).top,
        ),
      );
    });
  }

  testWidgets('no stop line on a draft whose only goal carries it', (
    tester,
  ) async {
    await _pump(tester, reportOnly: true, firstStop: {'kind': 'user'});
    expect(find.textContaining('Stops here'), findsNothing);
  });
}

bool _hasSpanInFamily(InlineSpan root, String text, String family) {
  var found = false;
  root.visitChildren((s) {
    if (s is TextSpan && s.text == text && s.style?.fontFamily == family) {
      found = true;
    }
    return true;
  });
  return found;
}
