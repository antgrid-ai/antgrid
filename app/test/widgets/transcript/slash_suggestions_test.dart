import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/slash_suggestions.dart';

Widget _host(Widget child) => MaterialApp(
  home: AbCarbonScope(child: Scaffold(body: child)),
);

const _commands = [
  AgentCapabilityCommand(
    id: 'builtin:compact',
    name: 'compact',
    description: 'Free context',
  ),
  AgentCapabilityCommand(
    id: 'cmd:review',
    name: 'review',
    argHint: r'$ARGUMENTS',
  ),
  AgentCapabilityCommand(id: 'skill:code-review', name: 'code-review'),
];

const _caps = AgentCapabilities(sessionId: 's1', commands: _commands);

void main() {
  group('filterSlashCommands', () {
    test('prefix-matches case-insensitively', () {
      expect(filterSlashCommands(_commands, 'RE').single.id, 'cmd:review');
      expect(filterSlashCommands(_commands, '').length, 3);
      expect(filterSlashCommands(_commands, 'zzz'), isEmpty);
    });
  });

  group('resolveSubmission', () {
    test('recognized /command strips to args + commandId', () {
      final r = resolveSubmission('/review src/main.ts', _caps);
      expect(r.commandId, 'cmd:review');
      expect(r.text, 'src/main.ts');
    });

    test('bare /command yields empty args', () {
      final r = resolveSubmission('/compact', _caps);
      expect(r.commandId, 'builtin:compact');
      expect(r.text, '');
    });

    test('matches case-insensitively, mirroring the filter', () {
      final r = resolveSubmission('/Review src/main.ts', _caps);
      expect(r.commandId, 'cmd:review');
      expect(r.text, 'src/main.ts');
    });

    test('unknown /token passes through verbatim as text', () {
      final r = resolveSubmission('/nonesuch do it', _caps);
      expect(r.commandId, isNull);
      expect(r.text, '/nonesuch do it');
    });

    test('plain text and null caps pass through', () {
      expect(resolveSubmission('hello', _caps).commandId, isNull);
      expect(resolveSubmission('/review x', null).commandId, isNull);
    });
  });

  testWidgets('renders rows mono-named and tap picks the command', (
    tester,
  ) async {
    AgentCapabilityCommand? picked;
    await tester.pumpWidget(
      _host(
        SlashSuggestions(
          commands: _commands,
          selectedIndex: 0,
          onPick: (c) => picked = c,
        ),
      ),
    );
    expect(find.text('/compact'), findsOneWidget);
    expect(find.text('/review'), findsOneWidget);
    final name = tester.widget<Text>(find.text('/compact'));
    expect(name.style?.fontFamily, endsWith('IBM Plex Mono'));
    expect(find.text('Free context'), findsOneWidget);
    await tester.tap(find.text('/review'));
    expect(picked?.id, 'cmd:review');
  });

  testWidgets('long name, hint and description do not overflow at 320px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        SlashSuggestions(
          commands: const [
            AgentCapabilityCommand(
              id: 'p',
              name: 'pr-review-toolkit:review-pr',
              argHint: '[pr-number] [aspects...]',
              description: 'Comprehensive PR review using specialized agents',
            ),
            AgentCapabilityCommand(
              id: 'q',
              name: 'pr-review-toolkit:review-pr-again',
              argHint: '[pr-number] [aspects...]',
            ),
          ],
          selectedIndex: 0,
          onPick: (_) {},
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('descriptions end on one edge whatever the command length', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        SlashSuggestions(
          commands: const [
            AgentCapabilityCommand(id: 'a', name: 'init', description: 'One'),
            AgentCapabilityCommand(
              id: 'b',
              name: 'review',
              argHint: '[path]',
              description: 'Two',
            ),
          ],
          selectedIndex: 0,
          onPick: (_) {},
        ),
      ),
    );
    final one = tester.getTopRight(find.text('One')).dx;
    final two = tester.getTopRight(find.text('Two')).dx;
    expect(one, two);
    expect(one, greaterThan(1200 * 0.9));
  });

  testWidgets('caps visible rows at 6', (tester) async {
    final many = [
      for (var i = 0; i < 10; i++)
        AgentCapabilityCommand(id: 'c$i', name: 'cmd$i'),
    ];
    await tester.pumpWidget(
      _host(
        SlashSuggestions(commands: many, selectedIndex: 0, onPick: (_) {}),
      ),
    );
    expect(find.textContaining('/cmd'), findsNWidgets(6));
  });

  testWidgets('scrolls the selected row into view', (tester) async {
    final many = [
      for (var i = 0; i < 10; i++)
        AgentCapabilityCommand(id: 'c$i', name: 'cmd$i'),
    ];
    Widget build(int selected) => _host(
      SlashSuggestions(commands: many, selectedIndex: selected, onPick: (_) {}),
    );
    await tester.pumpWidget(build(0));
    expect(find.text('/cmd9'), findsNothing);
    await tester.pumpWidget(build(9));
    await tester.pump();
    expect(find.text('/cmd9'), findsOneWidget);
    expect(find.text('/cmd0'), findsNothing);
  });
}
