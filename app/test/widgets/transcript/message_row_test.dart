import 'dart:ui' show PointerDeviceKind;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_tokens.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/widgets/transcript/markdown_body.dart';
import 'package:antgrid/widgets/transcript/rows/message_row.dart';
import 'package:antgrid/widgets/transcript/selection/copy_resolver.dart';
import 'package:antgrid/widgets/transcript/selection/transcript_clipboard.dart';
import 'package:antgrid/widgets/transcript/selection/transcript_selection_scope.dart';
import 'package:antgrid/widgets/transcript/transcript_carbon_kit.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';

import '../../helpers/carbon_guard.dart';

AgentItem _item({required String text, String role = 'assistant'}) =>
    AgentItem(itemId: 'i1', kind: 'message', role: role, text: text);

class _FakeSink implements TranscriptClipboardSink {
  final writes = <(CopyKind, CopyOutput)>[];
  @override
  Future<void> write(CopyKind kind, CopyOutput out) async =>
      writes.add((kind, out));
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  CarbonDensity? density,
  TranscriptSelectionController? controller,
}) {
  // MessageRow needs both a pinned "now" (its meta row reads nowMinuteProvider)
  // and an ambient selection scope (its SelectableBlock registers with it).
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        nowMinuteProvider.overrideWith(
          (ref) => Stream.value(DateTime(2026, 7, 3, 12, 5)),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: TranscriptSelectionScope(
            controller: controller ?? TranscriptSelectionController(),
            child: AbCarbonScope(
              density: density,
              child: SelectionArea(child: child),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    // markdown_widget uses VisibilityDetector which has a debounce timer.
    // Setting updateInterval to zero makes callbacks fire synchronously in
    // tests, preventing the "pending timer" assertion failure on teardown.
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  testWidgets('assistant message renders TranscriptMarkdown', (tester) async {
    final data = MessageRowData(_item(text: 'hello **world**'), isUser: false);
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    expect(find.byType(TranscriptMarkdown), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('a user prompt is a ruleless layer01 block hugging the end edge', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'hi there', role: 'user'),
      isUser: true,
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    expect(find.byType(TranscriptMarkdown), findsNothing);
    expect(find.text('hi there'), findsOneWidget);
    expect(find.byType(TranscriptBand), findsOneWidget);

    final theme = CarbonTheme.of(tester.element(find.byType(TranscriptBand)));
    final boxes = tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(TranscriptBand),
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((box) => box.decoration)
        .whereType<BoxDecoration>();
    expect(boxes.map((d) => d.border).whereType<BorderDirectional>(), isEmpty);
    expect(boxes.first.color, theme.layer(1));

    expect(
      tester.getTopRight(find.byType(TranscriptBand)).dx,
      closeTo(
        tester.getTopRight(find.byType(MessageRow)).dx -
            CarbonSpacing.spacing03,
        0.5,
      ),
    );
    expect(
      tester.getSize(find.byType(TranscriptBand)).width,
      lessThan(tester.getSize(find.byType(MessageRow)).width * 0.5),
    );
  });

  testWidgets('a long prompt is capped at 80% of the row', (tester) async {
    final data = MessageRowData(
      _item(text: 'word ' * 100, role: 'user'),
      isUser: true,
    );
    await _pump(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 400,
          child: MessageRow(data: data, rowIndex: 0),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byType(TranscriptBand)).width,
      lessThanOrEqualTo((400 - 2 * CarbonSpacing.spacing03) * 0.8 + 0.5),
    );
  });

  testWidgets(
    'long user message (12 lines) shows Show more toggle that expands',
    (tester) async {
      final longText = List.generate(12, (i) => 'line $i').join('\n');
      final data = MessageRowData(
        _item(text: longText, role: 'user'),
        isUser: true,
      );
      await _pump(tester, MessageRow(data: data, rowIndex: 0));
      await tester.pumpAndSettle();

      expect(find.text('Show more'), findsOneWidget);
      expect(find.text('Show less'), findsNothing);

      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();

      expect(find.text('Show less'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);
    },
  );

  testWidgets('the Show more toggle is a neutral ghost button with a chevron', (
    tester,
  ) async {
    final longText = List.generate(12, (i) => 'line $i').join('\n');
    final data = MessageRowData(
      _item(text: longText, role: 'user'),
      isUser: true,
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    CarbonButton toggle() => tester.widget<CarbonButton>(
      find.byWidgetPredicate((w) => w is CarbonButton && w.expanded != null),
    );
    expect(toggle().kind, CarbonButtonKind.ghost);
    expect(toggle().neutral, isTrue);
    expect((toggle().icon! as CarbonIcon).icon, CarbonIcons.chevronDown);

    await tester.tap(find.text('Show more'));
    await tester.pumpAndSettle();
    expect((toggle().icon! as CarbonIcon).icon, CarbonIcons.chevronUp);
    expect(toggle().expanded, isTrue);
    expect(
      tester.getTopLeft(find.text('Show less')).dx,
      tester.getTopLeft(find.textContaining('line 0')).dx,
    );
  });

  testWidgets(
    'long single-line user message (no newlines) still shows Show more toggle',
    (tester) async {
      // No newlines, but far past the character budget — must still collapse.
      final longLine = 'x' * 500;
      final data = MessageRowData(
        _item(text: longLine, role: 'user'),
        isUser: true,
      );
      await _pump(tester, MessageRow(data: data, rowIndex: 0));
      await tester.pumpAndSettle();

      expect(find.text('Show more'), findsOneWidget);
    },
  );

  testWidgets('short user message (2 lines) shows no Show more toggle', (
    tester,
  ) async {
    final shortText = 'line 0\nline 1';
    final data = MessageRowData(
      _item(text: shortText, role: 'user'),
      isUser: true,
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    expect(find.text('Show more'), findsNothing);
    expect(find.text('Show less'), findsNothing);
  });

  Finder revertButton() => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.semanticLabel == 'Revert conversation',
  );

  testWidgets('revert sits left of the prompt block, centred on it', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'can you revert from here?', role: 'user'),
      isUser: true,
      timestamp: DateTime(2026, 7, 3, 12),
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0, onRevert: () {}));
    await tester.pumpAndSettle();

    final revert = tester.getCenter(revertButton());
    final band = tester.getCenter(find.byType(TranscriptBand));
    expect(revert.dx, lessThan(tester.getTopLeft(find.byType(TranscriptBand)).dx));
    expect((revert.dy - band.dy).abs(), lessThanOrEqualTo(1));
    expect(tester.getSize(revertButton()), const Size(44, 44));
    expect(find.text('5 mins ago'), findsNothing);
  });

  testWidgets('on desktop revert stays visible and the time reveals on hover', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'can you revert from here?', role: 'user'),
      isUser: true,
      timestamp: DateTime(2026, 7, 3, 12),
    );
    await _pump(
      tester,
      MessageRow(data: data, rowIndex: 0, onRevert: () {}),
      density: CarbonDensity.compact,
    );
    await tester.pumpAndSettle();

    // Undo is never behind the reveal: no hidden Visibility wraps it.
    expect(revertButton(), findsOneWidget);
    expect(
      tester
          .widgetList<Visibility>(
            find.ancestor(
              of: revertButton(),
              matching: find.byType(Visibility),
            ),
          )
          .where((v) => !v.visible),
      isEmpty,
    );
    expect(tester.getSize(revertButton()).height, greaterThan(0));
    bool timeVisible() => tester
        .widget<Visibility>(
          find.ancestor(
            of: find.text('5 mins ago'),
            matching: find.byType(Visibility),
          ),
        )
        .visible;
    expect(timeVisible(), isFalse);

    final size = tester.getSize(find.byType(MessageRow));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(MessageRow)));
    await tester.pump();

    expect(timeVisible(), isTrue);
    expect(tester.getSize(find.byType(MessageRow)), size);
  });

  testWidgets('assistant usage shares the timestamp row', (tester) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      timestamp: DateTime(2026, 7, 3, 12),
      usage: const AgentTokenUsage(
        inputTokens: 1500,
        outputTokens: 200,
        totalTokens: 1700,
      ),
    );
    await _pump(
      tester,
      MessageRow(data: data, rowIndex: 0),
      density: CarbonDensity.compact,
    );
    await tester.pumpAndSettle();

    final timestampCenter = tester.getCenter(find.text('5 mins ago'));
    final usageCenter = tester.getCenter(
      find.text('1.5k in · 200 out · 1.7k tok'),
    );

    expect((timestampCenter.dy - usageCenter.dy).abs(), lessThanOrEqualTo(1));
    expect(usageCenter.dx, greaterThan(timestampCenter.dx));
  });

  testWidgets('assistant usage renders when timestamp is unknown', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      usage: const AgentTokenUsage(totalTokens: 1700),
    );
    await _pump(
      tester,
      MessageRow(data: data, rowIndex: 0),
      density: CarbonDensity.compact,
    );
    await tester.pumpAndSettle();

    expect(find.text('1.7k tok'), findsOneWidget);
  });

  testWidgets('assistant metadata stays single-line at narrow widths', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      timestamp: DateTime(2026, 7, 3, 12),
      usage: const AgentTokenUsage(
        inputTokens: 1500,
        outputTokens: 200,
        totalTokens: 1700,
        cacheReadTokens: 8200,
      ),
    );
    await _pump(
      tester,
      SizedBox(width: 190, child: MessageRow(data: data, rowIndex: 0)),
      density: CarbonDensity.compact,
    );
    await tester.pumpAndSettle();

    expect(find.text('5 mins ago'), findsOneWidget);
    const full = '1.5k in · 200 out · 1.7k tok · 8.2k cached';
    final usageText = tester.widget<Text>(
      find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == full),
    );
    expect(usageText.maxLines, 1);
    // Whole segments only, in their original order: a clipped number reads as
    // a different one.
    final shown = usageText.data!.split(' · ');
    expect(shown.length, lessThan(4));
    expect(full.split(' · ').where(shown.contains).toList(), shown);
    expect(tester.takeException(), isNull);
  });

  Finder copyButton() => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.semanticLabel == 'Copy reply',
  );

  testWidgets('on touch a reply has a 44pt Copy and no time or usage', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      isReply: true,
      timestamp: DateTime(2026, 7, 3, 12),
      usage: const AgentTokenUsage(totalTokens: 1700),
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    expect(find.text('5 mins ago'), findsNothing);
    expect(find.text('1.7k tok'), findsNothing);
    expect(tester.getSize(copyButton()), const Size(44, 44));
  });

  testWidgets("tapping Copy writes the reply's Markdown source", (
    tester,
  ) async {
    final sink = _FakeSink();
    final data = MessageRowData(
      _item(text: 'hi **bold**'),
      isUser: false,
      isReply: true,
    );
    await _pump(
      tester,
      MessageRow(data: data, rowIndex: 0),
      controller: TranscriptSelectionController(sink: sink),
    );
    await tester.pumpAndSettle();

    await tester.tap(copyButton());
    await tester.pump();

    expect(sink.writes, hasLength(1));
    final (kind, out) = sink.writes.single;
    expect(kind, CopyKind.rich);
    expect(out.plain, 'hi **bold**');
    expect(out.markdown, 'hi **bold**');
    expect(out.html, contains('<strong>bold</strong>'));

    // The glyph confirms the write, then reverts.
    Finder glyph(CarbonIcons icon) => find.descendant(
      of: copyButton(),
      matching: find.byWidgetPredicate(
        (w) => w is CarbonIcon && w.icon == icon,
      ),
    );
    expect(glyph(CarbonIcons.checkmark), findsOneWidget);
    expect(tester.takeAnnouncements().single.message, 'Copied');
    await tester.pump(const Duration(seconds: 2));
    expect(glyph(CarbonIcons.copy), findsOneWidget);
    expect(glyph(CarbonIcons.checkmark), findsNothing);
  });

  testWidgets('a non-reply assistant message has no Copy', (tester) async {
    final data = MessageRowData(_item(text: 'answer'), isUser: false);
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    expect(copyButton(), findsNothing);
  });

  testWidgets('the desktop meta row reveals on hover without moving layout', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      isReply: true,
      timestamp: DateTime(2026, 7, 3, 12),
    );
    await _pump(
      tester,
      MessageRow(data: data, rowIndex: 0),
      density: CarbonDensity.compact,
    );
    await tester.pumpAndSettle();

    bool metaVisible() => tester
        .widget<Visibility>(
          find.ancestor(
            of: find.text('5 mins ago'),
            matching: find.byType(Visibility),
          ),
        )
        .visible;
    expect(metaVisible(), isFalse);
    final size = tester.getSize(find.byType(MessageRow));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(MessageRow)));
    await tester.pump();

    expect(metaVisible(), isTrue);
    expect(tester.getSize(find.byType(MessageRow)), size);
    // The desktop Copy rides the revealed line, at the compact size.
    expect(
      find.ancestor(of: copyButton(), matching: find.byType(Visibility)),
      findsOneWidget,
    );
    expect(tester.getSize(copyButton()).height, lessThan(44));
  });

  testWidgets('on desktop keyboard focus on Copy reveals the meta row', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      isReply: true,
      timestamp: DateTime(2026, 7, 3, 12),
    );
    await _pump(
      tester,
      MessageRow(data: data, rowIndex: 0),
      density: CarbonDensity.compact,
    );
    await tester.pumpAndSettle();

    bool metaVisible() => tester
        .widget<Visibility>(
          find.ancestor(
            of: find.text('5 mins ago'),
            matching: find.byType(Visibility),
          ),
        )
        .visible;
    expect(metaVisible(), isFalse);

    bool copyFocused() {
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused == null) return false;
      var inCopy = false;
      focused.visitAncestorElements((e) {
        inCopy = e.widget is CarbonButton &&
            (e.widget as CarbonButton).semanticLabel == 'Copy reply';
        return !inCopy;
      });
      return inCopy;
    }

    for (var i = 0; i < 8 && !copyFocused(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(copyFocused(), isTrue);
    expect(metaVisible(), isTrue);
  });

  testWidgets('the prompt sits on the 24pt prose line on both densities', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'hi there', role: 'user'),
      isUser: true,
    );
    for (final density in [CarbonDensity.touch, CarbonDensity.compact]) {
      await _pump(
        tester,
        MessageRow(data: data, rowIndex: 0),
        density: density,
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.text('hi there')).height,
        closeTo(AbTokens.transcriptProseLine, 0.5),
        reason: '$density',
      );
    }
  });

  // A session-bus thread reuses these same rows rather than growing a screen of
  // its own. These pin the two things that
  // reuse has to get right, and that nothing in the panel's own test can see.
  testWidgets('a rebuild reuses the markdown until the text changes', (
    tester,
  ) async {
    Future<TranscriptMarkdown> pumpRow([String text = 'hi **bold**']) async {
      await _pump(
        tester,
        MessageRow(
          data: MessageRowData(_item(text: text), isUser: false),
          rowIndex: 0,
        ),
      );
      await tester.pumpAndSettle();
      return tester.widget<TranscriptMarkdown>(find.byType(TranscriptMarkdown));
    }

    final first = await pumpRow();
    expect(identical(await pumpRow(), first), isTrue);

    expect(identical(await pumpRow('hi **bold** again'), first), isFalse);
  });

  group('with a reply menu', () {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      isReply: true,
      timestamp: DateTime(2026, 7, 3, 12),
    );
    final menu = find.byType(CarbonOverflowMenu, skipOffstage: false);

    Future<void> pumpRow(
      WidgetTester tester, {
      bool withMenu = true,
      bool withEntries = true,
      CarbonDensity density = CarbonDensity.compact,
      TranscriptClipboardSink? sink,
    }) => _pump(
      tester,
      MessageRow(
        data: data,
        rowIndex: 0,
        replyMenu: withMenu
            ? (context, ref) => [
                if (withEntries)
                  CarbonMenuItem(label: 'Extra', onPressed: () {}),
              ]
            : null,
      ),
      density: density,
      controller: sink == null
          ? null
          : TranscriptSelectionController(sink: sink),
    );

    Future<void> open(WidgetTester tester) async {
      await tester.tap(menu, warnIfMissed: false);
      await tester.pumpAndSettle();
    }

    testWidgets('Copy leads it and shows a checkmark for a moment', (
      tester,
    ) async {
      final sink = _FakeSink();
      await pumpRow(tester, density: CarbonDensity.touch, sink: sink);
      await tester.pumpAndSettle();
      expect(copyButton(), findsNothing);
      final trigger = tester.getSize(
        find.descendant(of: menu, matching: find.byType(CarbonButton)),
      );
      expect(trigger.width, greaterThanOrEqualTo(44));
      expect(trigger.height, greaterThanOrEqualTo(44));

      await open(tester);
      expect(
        tester.getTopLeft(find.text(kCopyReplyLabel)).dy,
        lessThan(tester.getTopLeft(find.text('Extra')).dy),
      );
      await tester.tap(find.text(kCopyReplyLabel));
      await tester.pumpAndSettle();
      expect(sink.writes, hasLength(1));
      final check = find.byWidgetPredicate(
        (w) => w is CarbonIcon && w.icon == CarbonIcons.checkmark,
      );
      expect(check, findsOneWidget);
      expect(tester.takeAnnouncements().single.message, 'Copied');
      await tester.pump(const Duration(milliseconds: 1600));
      expect(check, findsNothing);
    });

    testWidgets('Copy alone is a plain button', (tester) async {
      await pumpRow(tester, withEntries: false, density: CarbonDensity.touch);
      await tester.pumpAndSettle();
      expect(menu, findsNothing);
      expect(copyButton(), findsOneWidget);
    });

    testWidgets('losing its entries waits for it to close and keeps focus', (
      tester,
    ) async {
      await pumpRow(tester, density: CarbonDensity.touch);
      await tester.pumpAndSettle();
      final trigger = find.descendant(
        of: menu,
        matching: find.byType(CarbonButton),
      );
      final node = tester.widget<CarbonButton>(trigger).focusNode!;
      node.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Extra'), findsOneWidget);

      await pumpRow(tester, withEntries: false, density: CarbonDensity.touch);
      await tester.pumpAndSettle();
      expect(find.text('Extra'), findsNothing);
      expect(find.text(kCopyReplyLabel), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(menu, findsNothing);
      expect(tester.widget<CarbonButton>(copyButton()).focusNode, same(node));
      expect(node.hasPrimaryFocus, isTrue);
    });

    testWidgets('the footer stays shown only while it is open', (tester) async {
      bool metaVisible() => tester
          .widget<Visibility>(
            find.ancestor(of: menu, matching: find.byType(Visibility)).first,
          )
          .visible;
      Future<void> openByKey() async {
        Focus.of(
          tester.element(
            find
                .descendant(
                  of: menu,
                  matching: find.byType(CarbonIcon, skipOffstage: false),
                )
                .first,
          ),
        ).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.text('Extra'), findsOneWidget);
      }

      await pumpRow(tester);
      await tester.pumpAndSettle();
      expect(metaVisible(), isFalse);
      await openByKey();
      expect(metaVisible(), isTrue);

      // A menu unmounted while open never reports that it closed.
      await pumpRow(tester, withMenu: false);
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await pumpRow(tester);
      await tester.pumpAndSettle();
      expect(metaVisible(), isFalse);
    });
  });
}
