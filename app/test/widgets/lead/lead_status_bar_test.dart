// The status bar: what it shows is read off the laid-out tree (text found,
// rects measured), not off constructor arguments.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/sessions.dart' show activeSessionIdProvider;
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/widgets/lead/lead_status_bar.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

void main() {
  Future<ProviderContainer> pump(
    WidgetTester tester,
    LeadStateModel state, {
    bool phone = false,
    bool aside = false,
    VoidCallback? onShowNeedsYou,
  }) async {
    tester.view.physicalSize = Size(phone ? 390 : 1800, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: leadTestOverrides(state: state),
        child: MaterialApp(
          home: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: LeadStatusBar(
                  state: state,
                  sessionId: 's-lead',
                  phone: phone,
                  needsYouAside: aside,
                  onShowNeedsYou: onShowNeedsYou,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return ProviderScope.containerOf(tester.element(find.byType(LeadStatusBar)));
  }

  /// The Tasks tab the bar asked for, once the tab is on screen: no shell is
  /// mounted here, so the reveal is handed over as a pending view.
  LeadTasksTabState? opened(ProviderContainer c) =>
      c.read(pendingWorkspaceViewProvider)?.value == WorkspaceView.tasks
      ? c.read(leadTasksTabProvider('s-lead'))
      : null;

  testWidgets('is hidden with no open work', (tester) async {
    await pump(tester, leadStateFixture(tasks: const []));
    expect(find.byType(CarbonInteraction), findsNothing);
    expect(find.textContaining('working'), findsNothing);
  });

  testWidgets('counts need-you cards, working and waiting; waiting is not '
      'need-you', (tester) async {
    await pump(tester, leadTasksViewFixture());
    // Two cards, one running task, four waiting (two queued, two paused).
    expect(find.text('2 need you · 1 working · 4 waiting · 1 to review'), findsOneWidget);
  });

  testWidgets('one card reads as one, and a paused orchestrator leads the line', (
    tester,
  ) async {
    await pump(
      tester,
      leadStateFixture(
        lead: leadRunJson(status: 'paused'),
        tasks: [leadTaskJson('a', state: 'queued', order: 1)],
        approvals: const [],
        needsYou: [leadNeedsYouJson(id: 'b', kind: 'cleanup_held', detail: {'reason': 'busy'})],
      ),
    );
    expect(find.text('Orchestrator paused · 1 needs you · 1 waiting'), findsOneWidget);
  });

  testWidgets('leaves out a part with nothing in it', (tester) async {
    await pump(
      tester,
      leadStateFixture(
        tasks: [
          leadTaskJson('a', state: 'queued', order: 1),
          leadTaskJson('b', state: 'queued', order: 2),
        ],
        approvals: const [],
        needsYou: const [],
      ),
    );
    expect(find.text('2 waiting'), findsOneWidget);
    expect(find.textContaining('need you'), findsNothing);
  });

  testWidgets('a tap opens the Tasks tab on desktop', (tester) async {
    final container = await pump(tester, leadTasksViewFixture());
    await tester.tap(find.textContaining('need you'));
    await tester.pump();

    expect(opened(container)?.side, LeadTasksSide.tasks);
    expect(opened(container)?.jumpTo, isNull);
  });

  testWidgets('a tap opens the Tasks tab on the phone, 44pt tall', (
    tester,
  ) async {
    final container = await pump(tester, leadTasksViewFixture(), phone: true);
    final bar = find.ancestor(
      of: find.textContaining('need you'),
      matching: find.byType(CarbonInteraction),
    );
    expect(tester.getSize(bar).height, 44);

    await tester.tap(find.textContaining('need you'));
    await tester.pumpAndSettle();
    expect(opened(container)?.side, LeadTasksSide.tasks);
  });

  testWidgets('on a phone the chips take a line under the counts', (tester) async {
    await pump(
      tester,
      leadStateFixture(
        tasks: [leadTaskJson('a', state: 'queued', order: 1)],
        approvals: const [],
        needsYou: const [],
        todos: leadTodosJson(items: [leadTodoItemJson('b1', position: 1)]),
      ),
      phone: true,
    );
    final counts = tester.getRect(find.text('1 waiting'));
    final chip = tester.getRect(find.text('1 up next'));
    expect(chip.top, greaterThanOrEqualTo(counts.bottom));
  });

  testWidgets('the up next chip jumps to Up next', (tester) async {
    final container = await pump(
      tester,
      leadStateFixture(
        todos: leadTodosJson(
          items: [
            leadTodoItemJson('b1', position: 1),
            leadTodoItemJson('s1', suggested: true),
          ],
        ),
      ),
    );
    // Up next wins over suggestions: one to-do chip, never two.
    expect(find.textContaining('suggested'), findsNothing);
    await tester.tap(find.text('1 up next'));
    expect(opened(container)?.jumpTo, LeadTaskGroup.upNext);
  });

  testWidgets('with only suggestions the chip jumps to Suggested', (
    tester,
  ) async {
    final container = await pump(
      tester,
      leadStateFixture(
        todos: leadTodosJson(
          items: [leadTodoItemJson('s1', suggested: true)],
        ),
      ),
    );
    await tester.tap(find.text('1 suggested'));
    expect(opened(container)?.jumpTo, LeadTaskGroup.suggested);
  });

  testWidgets('a waiting plan alone gets no chip: its card is in the chat', (
    tester,
  ) async {
    await pump(
      tester,
      leadStateFixture(
        tasks: const [],
        approvals: const [],
        needsYou: const [],
        todos: leadTodosJson(plans: [leadPlanHeaderJson('p1')]),
      ),
    );
    expect(find.byType(CarbonInteraction), findsNothing);
  });

  testWidgets('with no open task, to-dos and decisions keep the bar up', (
    tester,
  ) async {
    final container = await pump(
      tester,
      leadStateFixture(
        tasks: const [],
        approvals: const [],
        needsYou: const [],
        todos: leadTodosJson(items: [leadTodoItemJson('b1', position: 1)]),
        decisions: [
          leadDecisionJson('d1', text: 'Use spaces', scope: 'project', taskId: null),
        ],
      ),
    );
    expect(find.textContaining('working'), findsNothing);
    expect(find.textContaining('waiting'), findsNothing);
    expect(find.byType(CarbonInteraction), findsNWidgets(2));
    await tester.tap(find.text('Decisions · 1'));
    expect(opened(container)?.side, LeadTasksSide.decisions);
  });

  group('need-you aside', () {
    Finder interactionOf(String text) => find.ancestor(
      of: find.text(text),
      matching: find.byType(CarbonInteraction),
    );

    testWidgets('splits into a link and the rest', (tester) async {
      var shown = 0;
      await pump(
        tester,
        leadTasksViewFixture(),
        aside: true,
        onShowNeedsYou: () => shown++,
      );
      expect(find.text('2 need you'), findsOneWidget);
      expect(find.text('1 working · 4 waiting · 1 to review'), findsOneWidget);
      expect(find.text('2 need you · 1 working · 4 waiting · 1 to review'), findsNothing);
      expect(
        find.descendant(
          of: interactionOf('2 need you'),
          matching: find.byType(CarbonIcon),
        ),
        findsOneWidget,
      );
      final link = tester.widget<Text>(find.text('2 need you'));
      final plain = tester.widget<Text>(find.text('1 working · 4 waiting · 1 to review'));
      expect(link.style!.color, isNot(plain.style!.color));
      expect(
        tester.getRect(find.text('2 need you')).right,
        lessThan(tester.getRect(find.text('1 working · 4 waiting · 1 to review')).left),
      );
      expect(shown, 0);
    });

    testWidgets('the link unfolds and does not open Tasks', (tester) async {
      var shown = 0;
      final container = await pump(
        tester,
        leadTasksViewFixture(),
        aside: true,
        onShowNeedsYou: () => shown++,
      );
      await tester.tap(find.text('2 need you'));
      await tester.pump();
      expect(shown, 1);
      expect(opened(container), isNull);
    });

    testWidgets('the rest still opens Tasks', (tester) async {
      var shown = 0;
      final container = await pump(
        tester,
        leadTasksViewFixture(),
        aside: true,
        onShowNeedsYou: () => shown++,
      );
      await tester.tap(find.text('1 working · 4 waiting · 1 to review'));
      await tester.pump();
      expect(shown, 0);
      expect(opened(container), isNotNull);
    });

    testWidgets('a paused orchestrator stays in the rest', (tester) async {
      await pump(
        tester,
        leadStateFixture(
          lead: leadRunJson(status: 'paused'),
          tasks: [leadTaskJson('a', state: 'queued', order: 1)],
          approvals: const [],
          needsYou: [
            leadNeedsYouJson(id: 'b', kind: 'cleanup_held', detail: {'reason': 'busy'}),
          ],
        ),
        aside: true,
        onShowNeedsYou: () {},
      );
      expect(find.text('1 needs you'), findsOneWidget);
      expect(find.text('Orchestrator paused · 1 waiting'), findsOneWidget);
    });

    testWidgets('with nothing else to count the rest is an empty area that '
        'opens Tasks', (tester) async {
      final container = await pump(
        tester,
        leadStateFixture(
          tasks: const [],
          approvals: const [],
          needsYou: [
            leadNeedsYouJson(id: 'b', kind: 'cleanup_held', detail: {'reason': 'busy'}),
          ],
        ),
        aside: true,
        onShowNeedsYou: () {},
      );
      final link = tester.getRect(interactionOf('1 needs you'));
      final bar = tester.getRect(find.byType(LeadStatusBar));
      await tester.tapAt(Offset(bar.right - 10, link.center.dy));
      await tester.pump();
      expect(opened(container), isNotNull);
    });

    testWidgets('not aside keeps the single counts button', (tester) async {
      await pump(
        tester,
        leadTasksViewFixture(),
        aside: false,
        onShowNeedsYou: () {},
      );
      expect(find.text('2 need you · 1 working · 4 waiting · 1 to review'), findsOneWidget);
      expect(find.byType(CarbonIcon), findsNothing);
    });

    testWidgets('on a phone the link is 44pt tall', (tester) async {
      await pump(
        tester,
        leadTasksViewFixture(),
        phone: true,
        aside: true,
        onShowNeedsYou: () {},
      );
      expect(tester.getSize(interactionOf('2 need you')).height, 44);
      expect(tester.getSize(interactionOf('1 working · 4 waiting · 1 to review')).height, 44);
    });
  });

  group('phone chips', () {
    LeadStateModel withChips({bool openWork = true, bool both = true}) =>
        leadStateFixture(
          tasks: openWork ? [leadTaskJson('a', state: 'queued', order: 1)] : const [],
          approvals: const [],
          needsYou: const [],
          todos: leadTodosJson(items: [leadTodoItemJson('b1', position: 1)]),
          decisions: both
              ? [leadDecisionJson('d1', text: 'Use spaces', scope: 'project', taskId: null)]
              : null,
        );

    Rect chipRect(WidgetTester tester, String text) => tester.getRect(
      find.ancestor(of: find.text(text), matching: find.byType(CarbonInteraction)),
    );

    testWidgets('are equal halves edge to edge with centred text', (tester) async {
      await pump(tester, withChips(), phone: true);
      final a = chipRect(tester, '1 up next');
      final b = chipRect(tester, 'Decisions · 1');
      final bar = tester.getRect(find.byType(LeadStatusBar));
      expect(a.width, closeTo(b.width, 0.01));
      expect(a.left, closeTo(bar.left, 0.01));
      expect(b.right, closeTo(bar.right, 0.01));
      expect(a.width + b.width + CarbonSpacing.spacing01, closeTo(bar.width, 0.01));
      expect(tester.getCenter(find.text('1 up next')).dx, closeTo(a.center.dx, 0.5));
      expect(
        tester.getCenter(find.text('Decisions · 1')).dx,
        closeTo(b.center.dx, 0.5),
      );
    });

    testWidgets('with no open work they are the whole bar', (tester) async {
      await pump(tester, withChips(openWork: false), phone: true);
      final a = chipRect(tester, '1 up next');
      final b = chipRect(tester, 'Decisions · 1');
      final bar = tester.getRect(find.byType(LeadStatusBar));
      expect(a.width, closeTo(b.width, 0.01));
      expect(a.width + b.width + CarbonSpacing.spacing01, closeTo(bar.width, 0.01));
    });

    testWidgets('a single chip spans the full width', (tester) async {
      await pump(tester, withChips(both: false), phone: true);
      final bar = tester.getRect(find.byType(LeadStatusBar));
      final chip = chipRect(tester, '1 up next');
      expect(chip.width, closeTo(bar.width, 0.01));
      expect(chip.height, 44);
    });
  });

  testWidgets('the decisions chip opens the Decisions side', (tester) async {
    final container = await pump(
      tester,
      leadStateFixture(
        tasks: [leadTaskJson('a', state: 'queued', order: 1)],
        decisions: [
          leadDecisionJson('d1', text: 'Use spaces', scope: 'project', taskId: null),
        ],
      ),
    );
    await tester.tap(find.text('Decisions · 1'));
    expect(opened(container)?.side, LeadTasksSide.decisions);
  });

  group('pinned count', () {
    LeadStateModel only(Map<String, Object?> row) => leadStateFixture(
      tasks: const [],
      approvals: const [],
      needsYou: [row],
    );

    testWidgets('a cancel confirmation never makes the link, and the counts '
        'still open Tasks', (tester) async {
      final container = await pump(
        tester,
        only(leadNeedsYouJson(id: 'c', taskId: null, kind: 'cancel_confirm')),
        aside: true,
        onShowNeedsYou: () {},
      );
      expect(find.byType(CarbonIcon), findsNothing);
      expect(find.text('1 needs you'), findsOneWidget);
      await tester.tap(find.text('1 needs you'));
      await tester.pump();
      expect(opened(container), isNotNull);
    });

    testWidgets('a card held for the Lead shows the link while aside', (
      tester,
    ) async {
      final state = only(
        leadNeedsYouJson(
          id: 'h',
          taskId: null,
          kind: 'cleanup_held',
          waitsOn: 'lead',
        ),
      );
      expect(leadTasksView(state).needsYouCards, 0);
      await pump(tester, state, aside: true, onShowNeedsYou: () {});
      expect(find.text('1 needs you'), findsOneWidget);
      expect(find.byType(CarbonIcon), findsOneWidget);
    });
  });

  testWidgets('an answered task keeps the bar up, and is not to review', (
    tester,
  ) async {
    await pump(
      tester,
      leadStateFixture(
        tasks: [
          leadTaskJson('a', state: 'done', noBranch: true, answeredAt: 5),
        ],
        approvals: const [],
        needsYou: const [],
      ),
    );
    expect(find.text('1 answered'), findsOneWidget);
    expect(find.textContaining('to review'), findsNothing);
    final theme = CarbonTheme.of(tester.element(find.byType(LeadStatusBar)));
    expect(
      tester.widget<ColoredBox>(find.byKey(kLeadStatusAccentKey)).color,
      theme.colors.borderStrong01,
    );
  });

  group('ready for review', () {
    LeadStateModel finished() => leadStateFixture(
      tasks: [leadTaskJson('a', state: 'done', order: 1)],
      approvals: const [],
      needsYou: const [],
    );

    testWidgets('keeps the bar up with a neutral edge', (tester) async {
      await pump(tester, finished());
      expect(find.text('1 to review'), findsOneWidget);
      final edge = tester.widget<ColoredBox>(
        find.byKey(kLeadStatusAccentKey),
      );
      final theme = CarbonTheme.of(tester.element(find.byType(LeadStatusBar)));
      expect(edge.color, theme.colors.borderStrong01);
    });

    testWidgets('is counted last', (tester) async {
      await pump(tester, leadTasksViewFixture());
      final text = tester
          .widgetList<Text>(find.textContaining('to review'))
          .single
          .data!;
      expect(text, endsWith(' · 1 to review'));
    });

    testWidgets('a request for this chat opens its Tasks tab once', (
      tester,
    ) async {
      final container = await pump(tester, finished());
      container.read(leadTasksRequestProvider.notifier).set('s-lead');
      await tester.pump();
      await tester.pump();
      expect(container.read(leadTasksRequestProvider), isNull);
      expect(opened(container)?.side, LeadTasksSide.tasks);
      expect(opened(container)?.taskId, isNull);
    });

    testWidgets('a request for another chat is left alone', (tester) async {
      final container = await pump(tester, finished());
      container.read(leadTasksRequestProvider.notifier).set('other');
      await tester.pump();
      await tester.pump();
      expect(container.read(leadTasksRequestProvider), 'other');
      expect(opened(container), isNull);
    });

    test('a request is forgotten once the user leaves for another session', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final active = c.read(activeSessionIdProvider.notifier);
      active.set('s-lead');
      c.read(leadTasksRequestProvider.notifier).set('s-lead');
      expect(c.read(leadTasksRequestProvider), 's-lead');
      // No bar is mounted to watch the request while the chat still loads.
      active.set('other');
      active.set('s-lead');
      expect(c.read(leadTasksRequestProvider), isNull);
    });

    testWidgets('on a phone a request opens the tab too', (tester) async {
      final container = await pump(tester, finished(), phone: true);
      container.read(leadTasksRequestProvider.notifier).set('s-lead');
      await tester.pumpAndSettle();
      expect(opened(container)?.side, LeadTasksSide.tasks);
    });
  });

  group('start-edge accent', () {
    Finder accent() => find.byKey(kLeadStatusAccentKey);

    Color edge(WidgetTester tester) =>
        tester.widget<ColoredBox>(accent()).color;

    CarbonThemeData theme(WidgetTester tester) =>
        CarbonTheme.of(tester.element(find.byType(LeadStatusBar)));

    testWidgets('is the warning colour when something needs you', (
      tester,
    ) async {
      await pump(tester, leadTasksViewFixture());
      expect(edge(tester), theme(tester).colors.supportWarning);
    });

    testWidgets('stays warning when the need-you cards are aside', (
      tester,
    ) async {
      await pump(
        tester,
        leadStateFixture(
          tasks: const [],
          approvals: const [],
          needsYou: [
            leadNeedsYouJson(
              id: 'h',
              taskId: null,
              kind: 'cleanup_held',
              waitsOn: 'lead',
            ),
          ],
        ),
        aside: true,
        onShowNeedsYou: () {},
      );
      expect(edge(tester), theme(tester).colors.supportWarning);
    });

    testWidgets('is the info colour when work is only running', (tester) async {
      await pump(
        tester,
        leadStateFixture(
          tasks: [leadTaskJson('a', order: 1)],
          approvals: const [],
          needsYou: const [],
          workers: [leadWorkerJson(sessionId: 'w', taskId: 'a')],
        ),
      );
      expect(find.textContaining('working'), findsOneWidget);
      expect(edge(tester), theme(tester).colors.supportInfo);
    });

    testWidgets('is painted beside the counts, not under their fill', (
      tester,
    ) async {
      await pump(
        tester,
        leadStateFixture(
          tasks: [leadTaskJson('a', order: 1)],
          approvals: const [],
          needsYou: const [],
          workers: [leadWorkerJson(sessionId: 'w', taskId: 'a')],
        ),
      );
      final bar = tester.getRect(find.byType(LeadStatusBar));
      final strip = tester.getRect(accent());
      final button = tester.getRect(
        find.ancestor(
          of: find.textContaining('working'),
          matching: find.byType(CarbonInteraction),
        ),
      );
      expect(strip.left, closeTo(bar.left, 0.01));
      expect(strip.width, 3);
      expect(strip.height, bar.height);
      expect(button.left, closeTo(strip.right, 0.01));
    });

    testWidgets('is neutral when work is only waiting', (tester) async {
      await pump(
        tester,
        leadStateFixture(
          tasks: [leadTaskJson('a', state: 'queued', order: 1)],
          approvals: const [],
          needsYou: const [],
        ),
      );
      expect(edge(tester), theme(tester).colors.borderStrong01);
    });

    testWidgets('is absent when only the chips show', (tester) async {
      await pump(
        tester,
        leadStateFixture(
          tasks: const [],
          approvals: const [],
          needsYou: const [],
          todos: leadTodosJson(items: [leadTodoItemJson('b1', position: 1)]),
        ),
      );
      expect(find.text('1 up next'), findsOneWidget);
      expect(accent(), findsNothing);
    });

    testWidgets('does not shift the phone halves off the counts block', (
      tester,
    ) async {
      await pump(
        tester,
        leadStateFixture(
          tasks: [leadTaskJson('a', state: 'queued', order: 1)],
          approvals: const [],
          needsYou: const [],
          todos: leadTodosJson(items: [leadTodoItemJson('b1', position: 1)]),
        ),
        phone: true,
      );
      final bar = tester.getRect(find.byType(LeadStatusBar));
      final counts = tester.getRect(
        find.ancestor(of: accent(), matching: find.byType(Row)).first,
      );
      expect(counts.left, closeTo(bar.left, 0.01));
      expect(counts.right, closeTo(bar.right, 0.01));
      expect(counts.height, 44);
    });
  });
}
