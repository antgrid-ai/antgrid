import 'dart:convert';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/rows/tool_call_card.dart';
import 'package:antgrid/widgets/transcript/selection/transcript_selection_scope.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';

import '../../helpers/carbon_guard.dart';

final _copyButton = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Copy',
);

Finder _icon(CarbonIcons icon) =>
    find.byWidgetPredicate((w) => w is CarbonIcon && w.icon == icon);

Finder _indicator(CarbonIconIndicatorKind kind) => find.byWidgetPredicate(
  (w) => w is CarbonIconIndicator && w.kind == kind,
);

AgentItem _item({
  String itemId = 't1',
  String? status,
  String? toolKind,
  String? title,
  List<ToolContent>? content,
  AgentError? error,
  Object? rawInput,
  Object? rawOutput,
  ToolDisplay? display,
}) => AgentItem(
  itemId: itemId,
  kind: 'tool_call',
  status: status,
  toolKind: toolKind,
  title: title,
  content: content,
  error: error,
  rawInput: rawInput,
  rawOutput: rawOutput,
  display: display,
);

Future<void> _pump(
  WidgetTester tester, {
  required AgentItem item,
  bool expanded = false,
  bool isBackground = false,
  VoidCallback? onToggle,
  void Function(String path)? onOpenPath,
  CarbonDensity? density,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: AbCarbonScope(
        density: density,
        child: Scaffold(
          body: TranscriptSelectionScope(
            controller: TranscriptSelectionController(),
            child: SelectionArea(
              child: SingleChildScrollView(
                child: ToolCallCard(
                  data: ToolCallRowData(item),
                  rowIndex: 0,
                  expanded: expanded,
                  isBackground: isBackground,
                  onToggle: onToggle ?? () {},
                  onOpenPath: onOpenPath,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('renders no Ab widget inside the Carbon scope', (tester) async {
    await _pump(
      tester,
      item: _item(
        status: 'completed',
        toolKind: 'edit',
        title: 'edit file.txt',
        content: const [
          ToolContent(
            type: 'diff',
            path: 'file.txt',
            oldText: 'a',
            newText: 'b',
          ),
          ToolContent(type: 'terminal', data: 'out'),
        ],
        rawInput: {'a': 1},
      ),
      expanded: true,
    );
    await tester.pumpAndSettle();

    expect(abWidgetsInScope(tester), isEmpty);
  });

  group('kind icon', () {
    for (final (kind, icon) in [
      ('edit', CarbonIcons.document),
      ('read', CarbonIcons.document),
      ('mcp', CarbonIcons.serverDns),
      ('search', CarbonIcons.search),
      ('execute', CarbonIcons.terminal),
    ]) {
      testWidgets('$kind uses ${icon.name}', (tester) async {
        await _pump(
          tester,
          item: _item(status: 'completed', toolKind: kind, title: 't'),
        );
        await tester.pumpAndSettle();
        expect(_icon(icon), findsOneWidget);
      });
    }
  });

  group('Background tag', () {
    testWidgets('shows for an advertised background task', (tester) async {
      await _pump(
        tester,
        item: _item(status: 'running', title: 'bun dev'),
        isBackground: true,
      );
      expect(find.text('Background'), findsOneWidget);
      expect(find.text('bg'), findsNothing);
    });

    // The regression this guards: codex stamps a processId (the OS pid) on
    // EVERY unified-exec command, so a foreground `ls` used to flash "bg" for
    // its whole run. Background-ness comes from the advertised task list only.
    testWidgets('stays hidden for a running foreground command', (
      tester,
    ) async {
      await _pump(
        tester,
        item: _item(status: 'running', title: 'ls'),
        isBackground: false,
      );
      expect(find.text('Background'), findsNothing);
    });
  });

  group('header status glyph', () {
    testWidgets('running shows a spinner and no indicator', (tester) async {
      await _pump(
        tester,
        item: _item(status: 'running', title: 'Build'),
      );
      await tester.pump();

      expect(find.byType(CarbonSpinner), findsOneWidget);
      expect(find.byType(CarbonIconIndicator), findsNothing);
    });

    testWidgets('completed shows the succeeded indicator', (tester) async {
      await _pump(
        tester,
        item: _item(status: 'completed', title: 'Build'),
      );
      await tester.pumpAndSettle();

      expect(find.byType(CarbonSpinner), findsNothing);
      expect(_indicator(CarbonIconIndicatorKind.succeeded), findsOneWidget);
    });

    testWidgets('error shows the failed indicator and an error-coloured title', (
      tester,
    ) async {
      await _pump(
        tester,
        item: _item(status: 'error', title: 'Build'),
      );
      await tester.pumpAndSettle();

      expect(find.byType(CarbonSpinner), findsNothing);
      expect(_indicator(CarbonIconIndicatorKind.failed), findsOneWidget);
      final colors = CarbonTheme.of(tester.element(find.text('Build'))).colors;
      expect(
        tester.widget<Text>(find.text('Build')).style?.color,
        colors.textError,
      );
    });

    testWidgets('title renders in the Carbon mono code role', (tester) async {
      await _pump(
        tester,
        item: _item(status: 'completed', title: 'Run tests'),
      );
      await tester.pumpAndSettle();

      final textWidget = tester.widget<Text>(find.text('Run tests'));
      expect(
        textWidget.style?.fontFamily,
        endsWith(CarbonTypography.monoFamily),
      );
    });

    testWidgets('on touch a raw title stays mono in the secondary colour', (
      tester,
    ) async {
      await _pump(
        tester,
        item: _item(status: 'completed', title: 'Run tests'),
        density: CarbonDensity.touch,
      );
      await tester.pumpAndSettle();

      final style = tester.widget<Text>(find.text('Run tests')).style;
      final theme = CarbonTheme.of(tester.element(find.text('Run tests')));
      expect(style?.fontFamily, endsWith(CarbonTypography.monoFamily));
      expect(style?.color, theme.colors.textSecondary);
    });

    testWidgets('on desktop a raw title keeps the primary colour', (
      tester,
    ) async {
      await _pump(
        tester,
        item: _item(status: 'completed', title: 'Run tests'),
        density: CarbonDensity.compact,
      );
      await tester.pumpAndSettle();

      final style = tester.widget<Text>(find.text('Run tests')).style;
      final theme = CarbonTheme.of(tester.element(find.text('Run tests')));
      expect(style?.fontFamily, endsWith(CarbonTypography.monoFamily));
      expect(style?.color, theme.colors.textPrimary);
    });
  });

  group('terminal body', () {
    testWidgets('collapsed: body absent; after onToggle: shows terminal tail', (
      tester,
    ) async {
      final item = _item(
        status: 'completed',
        title: 'Run',
        content: const [
          ToolContent(type: 'terminal', data: 'line1\nline2\nline3'),
        ],
      );

      var expanded = false;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            return MaterialApp(
              theme: ThemeData.dark(),
              home: AbCarbonScope(
                child: Scaffold(
                  body: TranscriptSelectionScope(
                    controller: TranscriptSelectionController(),
                    child: SelectionArea(
                      child: SingleChildScrollView(
                        child: ToolCallCard(
                          data: ToolCallRowData(item),
                          rowIndex: 0,
                          expanded: expanded,
                          isBackground: false,
                          onToggle: () => setState(() => expanded = true),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('line1'), findsNothing);

      await tester.tap(find.text('Run'));
      await tester.pumpAndSettle();

      expect(find.textContaining('line1'), findsOneWidget);
      expect(find.textContaining('line3'), findsOneWidget);
    });

    testWidgets('100-line terminal output truncates to last 40 lines', (
      tester,
    ) async {
      final lines = List.generate(100, (i) => 'line${i + 1}');
      final item = _item(
        status: 'completed',
        title: 'Run',
        content: [ToolContent(type: 'terminal', data: lines.join('\n'))],
      );

      await _pump(tester, item: item, expanded: true);
      await tester.pumpAndSettle();

      expect(find.text('Show all (100 lines)'), findsOneWidget);
      // Last visible line (line100) is present, but an early truncated
      // line (line1) must not be.
      expect(find.textContaining('line100'), findsOneWidget);
      expect(
        find.textContaining('line61'),
        findsOneWidget,
      ); // last 40 = 61..100
      final bodyText = tester
          .widgetList<Text>(find.textContaining('line'))
          .map((t) {
            final data = t.data;
            if (data != null) return data;
            return t.textSpan?.toPlainText() ?? '';
          })
          .join('\n');
      expect(
        bodyText.contains('line1\n') || bodyText.startsWith('line1\n'),
        isFalse,
      );

      await tester.tap(find.text('Show all (100 lines)'));
      await tester.pumpAndSettle();

      expect(find.text('Show all (100 lines)'), findsNothing);
      expect(find.textContaining('line1\n'), findsOneWidget);
    });
  });

  group('diff body', () {
    testWidgets('edit card shows +1 -1 stats and a DiffView', (tester) async {
      final item = _item(
        status: 'completed',
        toolKind: 'edit',
        title: 'edit file.txt',
        content: const [
          ToolContent(
            type: 'diff',
            path: 'file.txt',
            oldText: 'old line',
            newText: 'new line',
          ),
        ],
      );

      await _pump(tester, item: item, expanded: true);
      await tester.pumpAndSettle();

      expect(find.textContaining('+1'), findsOneWidget);
      expect(find.textContaining('−1'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w.runtimeType.toString() == 'DiffView'),
        findsOneWidget,
      );
    });

    testWidgets('tapping the path calls onOpenPath with it', (tester) async {
      final item = _item(
        status: 'completed',
        toolKind: 'edit',
        title: 'edit file.txt',
        content: const [
          ToolContent(
            type: 'diff',
            path: 'src/file.txt',
            oldText: 'old line',
            newText: 'new line',
          ),
        ],
      );

      String? opened;
      await _pump(
        tester,
        item: item,
        expanded: true,
        onOpenPath: (path) => opened = path,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('src/file.txt'));
      await tester.pumpAndSettle();

      expect(opened, 'src/file.txt');
    });

    testWidgets('with no onOpenPath, tapping the path does nothing', (
      tester,
    ) async {
      final item = _item(
        status: 'completed',
        toolKind: 'edit',
        title: 'edit file.txt',
        content: const [
          ToolContent(
            type: 'diff',
            path: 'src/file.txt',
            oldText: 'old line',
            newText: 'new line',
          ),
        ],
      );

      await _pump(tester, item: item, expanded: true);
      await tester.pumpAndSettle();

      // Should not throw with no handler wired up.
      await tester.tap(find.text('src/file.txt'), warnIfMissed: false);
      await tester.pumpAndSettle();
    });
  });

  group('mcp body', () {
    testWidgets(
      'mcp card shows pretty JSON for rawInput/rawOutput with Copy affordances',
      (tester) async {
        final item = _item(
          status: 'completed',
          toolKind: 'mcp',
          title: 'call tool',
          rawInput: {'a': 1},
          rawOutput: {'b': 2},
        );

        await _pump(tester, item: item, expanded: true);
        await tester.pumpAndSettle();

        final pretty = const JsonEncoder.withIndent('  ').convert({'a': 1});
        expect(find.textContaining(pretty), findsOneWidget);
        expect(_copyButton, findsNWidgets(2));
      },
    );

    testWidgets('copy affordance copies the pretty JSON to clipboard', (
      tester,
    ) async {
      final item = _item(
        status: 'completed',
        toolKind: 'mcp',
        title: 'call tool',
        rawInput: {'a': 1},
      );

      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await _pump(tester, item: item, expanded: true);
      await tester.pumpAndSettle();

      await tester.tap(_copyButton);
      await tester.pumpAndSettle();

      expect(copied, contains('"a": 1'));
    });

    testWidgets('>4096-char payload clips with a Show all toggle', (
      tester,
    ) async {
      final bigValue = 'x' * 5000;
      final item = _item(
        status: 'completed',
        toolKind: 'mcp',
        title: 'call tool',
        rawInput: {'big': bigValue},
      );

      await _pump(tester, item: item, expanded: true);
      await tester.pumpAndSettle();

      expect(find.textContaining('Show all ('), findsOneWidget);

      await tester.tap(find.textContaining('Show all ('));
      await tester.pumpAndSettle();

      expect(find.textContaining('Show all ('), findsNothing);
      expect(find.textContaining(bigValue), findsOneWidget);
    });
  });

  group('error auto-show', () {
    testWidgets('item.error auto-shows error text even when expanded==false', (
      tester,
    ) async {
      final item = _item(
        status: 'error',
        title: 'Run',
        error: const AgentError(
          category: 'runtime',
          message: 'boom failed',
          retryable: false,
        ),
      );

      await _pump(tester, item: item, expanded: false);
      await tester.pumpAndSettle();

      expect(find.text('boom failed'), findsOneWidget);
    });
  });

  group('chevron', () {
    testWidgets('a card with a body shows the chevron and toggles on tap', (
      tester,
    ) async {
      var toggled = 0;
      await _pump(
        tester,
        item: _item(
          status: 'completed',
          title: 'Run',
          content: const [ToolContent(type: 'terminal', data: 'x')],
        ),
        onToggle: () => toggled++,
      );
      await tester.pumpAndSettle();

      expect(_icon(CarbonIcons.chevronDown), findsOneWidget);
      await tester.tap(find.text('Run'));
      expect(toggled, 1);
    });
  });

  group('no body content', () {
    testWidgets('card with no content/rawInput/rawOutput has no chevron and '
        'is not tappable', (tester) async {
      final item = _item(status: 'completed', title: 'noop');

      await _pump(tester, item: item, expanded: false);
      await tester.pumpAndSettle();

      expect(_icon(CarbonIcons.chevronDown), findsNothing);

      // Tapping should not throw and should not invoke onToggle.
      var toggled = false;
      await _pump(
        tester,
        item: item,
        expanded: false,
        onToggle: () => toggled = true,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ToolCallCard), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(toggled, isFalse);
    });
  });

  // An expanded card is rebuilt on every emission of another row's stream, so
  // its terminal split and JSON encode are cached per block and per value.
  group('render caches', () {
    testWidgets('a terminal block is re-read only when the block changes', (
      tester,
    ) async {
      final block = _CountingTerminal('one');
      final item = _item(status: 'completed', title: 'Run', content: [block]);
      await _pump(tester, item: item, expanded: true);
      final reads = block.reads;
      await _pump(tester, item: item, expanded: true);
      expect(block.reads, reads);

      await _pump(
        tester,
        item: _item(
          status: 'completed',
          title: 'Run',
          content: [ToolContent(type: 'terminal', data: 'one\ntwo')],
        ),
        expanded: true,
      );
      expect(find.textContaining('two'), findsOneWidget);
    });

    testWidgets('raw input is re-encoded only when its value changes', (
      tester,
    ) async {
      AgentItem mcp(Object input) => _item(
        status: 'completed',
        toolKind: 'mcp',
        title: 'call tool',
        rawInput: input,
      );
      final raw = _CountingJson();
      await _pump(tester, item: mcp(raw), expanded: true);
      final encodes = raw.encodes;
      await _pump(tester, item: mcp(raw), expanded: true);
      expect(raw.encodes, encodes);

      await _pump(tester, item: mcp({'a': 2}), expanded: true);
      expect(find.textContaining('"a": 2'), findsOneWidget);
    });
  });

  group('display header', () {
    Future<InlineSpan> headerOf(WidgetTester tester, String text) async {
      await tester.pumpAndSettle();
      return tester.widget<Text>(find.text(text)).textSpan!;
    }

    TextSpan child(InlineSpan root, int i) =>
        (root as TextSpan).children![i] as TextSpan;

    testWidgets('read renders a sans verb and a mono target', (tester) async {
      await _pump(
        tester,
        item: _item(
          status: 'completed',
          title: 'Read',
          display: const ToolDisplay(action: 'read', target: 'src/a.ts'),
        ),
      );
      final span = await headerOf(tester, 'Read src/a.ts');
      expect(
        child(span, 0).style?.fontFamily,
        endsWith(CarbonTypography.monoFamily),
      );
      expect(
        (span as TextSpan).style?.fontFamily,
        isNot(endsWith(CarbonTypography.monoFamily)),
      );
    });

    testWidgets('a running item uses the progressive form', (tester) async {
      await _pump(
        tester,
        item: _item(
          status: 'running',
          title: 'Bash',
          display: const ToolDisplay(action: 'run', target: 'bun test'),
        ),
      );
      await tester.pump();
      expect(find.text('Running bun test'), findsOneWidget);
    });

    ToolDisplay summarised() => const ToolDisplay(
      action: 'run',
      target: 'bun test',
      summary: 'Run the suite',
    );

    testWidgets('on touch a summary header is the label role, quiet', (
      tester,
    ) async {
      await _pump(
        tester,
        item: _item(status: 'completed', title: 'Bash', display: summarised()),
        density: CarbonDensity.touch,
      );
      final span = await headerOf(tester, 'Run the suite') as TextSpan;
      final theme = CarbonTheme.of(tester.element(find.text('Run the suite')));
      expect(span.style?.fontSize, theme.typography.label.fontSize);
      expect(span.style?.color, theme.colors.textSecondary);
      expect(
        span.style?.fontFamily,
        isNot(endsWith(CarbonTypography.monoFamily)),
      );
    });

    testWidgets('on desktop a summary header keeps the reading style', (
      tester,
    ) async {
      await _pump(
        tester,
        item: _item(status: 'completed', title: 'Bash', display: summarised()),
        density: CarbonDensity.compact,
      );
      final span = await headerOf(tester, 'Run the suite') as TextSpan;
      final theme = CarbonTheme.of(tester.element(find.text('Run the suite')));
      expect(span.style?.fontSize, theme.typography.body.fontSize);
      expect(span.style?.color, theme.colors.textPrimary);
    });

    testWidgets('a summary renders as one sans span', (tester) async {
      await _pump(
        tester,
        item: _item(
          status: 'completed',
          title: 'Bash',
          display: const ToolDisplay(
            action: 'run',
            target: 'bun test',
            summary: 'Run the suite',
          ),
        ),
      );
      final span = await headerOf(tester, 'Run the suite');
      expect(
        (span as TextSpan).style?.fontFamily,
        isNot(endsWith(CarbonTypography.monoFamily)),
      );
    });

    testWidgets('a failed row paints every span in the error colour', (
      tester,
    ) async {
      await _pump(
        tester,
        item: _item(
          status: 'error',
          title: 'Read',
          display: const ToolDisplay(action: 'read', target: 'src/a.ts'),
        ),
      );
      final span = await headerOf(tester, 'Read src/a.ts');
      final colors = CarbonTheme.of(tester.element(find.byType(Text).first)).colors;
      expect((span as TextSpan).style?.color, colors.textError);
      expect(child(span, 0).style?.color, colors.textError);
    });

    testWidgets('an unknown action falls back to the title', (tester) async {
      await _pump(
        tester,
        item: _item(
          status: 'completed',
          title: 'Mystery',
          display: const ToolDisplay(action: 'teleport', target: 'x'),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.text('Mystery')).data, 'Mystery');
    });
  });

  group('shell command block', () {
    AgentItem shell(Object? input) => _item(
      status: 'completed',
      toolKind: 'shell',
      title: 'Bash',
      rawInput: input,
    );

    testWidgets('shows the verbatim command and its cwd', (tester) async {
      await _pump(
        tester,
        item: shell({'command': 'cd site && bun test', 'cwd': '/work/site'}),
        expanded: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('cd site && bun test'), findsOneWidget);
      expect(find.text('in /work/site'), findsOneWidget);
      expect(find.textContaining('"command"'), findsNothing);
    });

    testWidgets('Copy copies the full command, not JSON', (tester) async {
      final cmd = 'echo ${'x' * 5000}';
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });
      await _pump(tester, item: shell({'command': cmd}), expanded: true);
      await tester.pumpAndSettle();

      expect(find.textContaining('Show all ('), findsOneWidget);
      await tester.tap(_copyButton);
      await tester.pumpAndSettle();
      expect(copied, cmd);
    });

    testWidgets('the description shows above the command', (tester) async {
      await _pump(
        tester,
        item: shell({'command': 'ls', 'description': 'List the files'}),
        expanded: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('List the files'), findsOneWidget);
      expect(find.text('ls'), findsOneWidget);
    });

    testWidgets('no input block when nothing is left over', (tester) async {
      await _pump(
        tester,
        item: shell({'command': 'ls', 'cwd': '/w', 'description': 'd'}),
        expanded: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('input'), findsNothing);
      expect(_copyButton, findsOneWidget);
    });

    testWidgets('a residual timeout is shown as input', (tester) async {
      await _pump(
        tester,
        item: shell({'command': 'ls', 'timeout': 5000}),
        expanded: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('input'), findsOneWidget);
      expect(find.textContaining('"timeout": 5000'), findsOneWidget);
      expect(find.textContaining('"command"'), findsNothing);
    });

    testWidgets('an MCP item with a command argument stays JSON', (
      tester,
    ) async {
      await _pump(
        tester,
        item: _item(
          status: 'completed',
          toolKind: 'mcp',
          title: 'srv/run',
          rawInput: {'command': 'ls'},
        ),
        expanded: true,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('"command": "ls"'), findsOneWidget);
    });
  });
}

class _CountingTerminal extends ToolContent {
  _CountingTerminal(this._output) : super(type: 'terminal');
  final String _output;
  int reads = 0;

  @override
  String? get data {
    reads++;
    return _output;
  }
}

class _CountingJson {
  int encodes = 0;

  Map<String, Object?> toJson() {
    encodes++;
    return {'a': 1};
  }
}
