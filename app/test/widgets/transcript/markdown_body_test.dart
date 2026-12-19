import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_tokens.dart';
import 'package:antgrid/widgets/markdown_document_config.dart';
import 'package:antgrid/widgets/transcript/markdown_body.dart';
import 'package:markdown_widget/markdown_widget.dart';

import '../../helpers/carbon_guard.dart';

const _data = 'hi **bold**\n\n```dart\nfinal x = 1;\n```';

Future<void> _pump(
  WidgetTester tester, {
  CarbonDensity density = CarbonDensity.compact,
  String data = _data,
  double? width,
  TextScaler? textScaler,
}) {
  Widget markdown = TranscriptMarkdown(data: data);
  if (width != null) markdown = SizedBox(width: width, child: markdown);
  if (textScaler != null) {
    final inner = markdown;
    markdown = Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: textScaler),
        child: inner,
      ),
    );
  }
  return tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: AbCarbonScope(
            density: density,
            child: Align(
              alignment: Alignment.topLeft,
              child: SingleChildScrollView(child: markdown),
            ),
          ),
        ),
      ),
    ),
  );
}

CarbonThemeData _theme(WidgetTester tester) =>
    CarbonTheme.of(tester.element(find.byType(TranscriptMarkdown)));

/// The style the glyphs of [word] actually get: merged down the span tree to
/// the run that holds it.
TextStyle? _styleOf(WidgetTester tester, String word) {
  TextStyle? walk(InlineSpan span, TextStyle? inherited) {
    if (span is! TextSpan) return null;
    final here = inherited?.merge(span.style) ?? span.style;
    if (span.text == word) return here;
    for (final child in span.children ?? const <InlineSpan>[]) {
      final found = walk(child, here);
      if (found != null) return found;
    }
    return null;
  }

  for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
    final found = walk(rich.text, null);
    if (found != null) return found;
  }
  return null;
}

/// Every glyph run under the RichText holding [word], with its merged style.
List<(String, TextStyle?)> _runsBeside(WidgetTester tester, String word) {
  final runs = <(String, TextStyle?)>[];
  void walk(InlineSpan span, TextStyle? inherited) {
    if (span is! TextSpan) return;
    final here = inherited?.merge(span.style) ?? span.style;
    if (span.text?.isNotEmpty ?? false) runs.add((span.text!, here));
    for (final child in span.children ?? const <InlineSpan>[]) {
      walk(child, here);
    }
  }

  walk(
    tester
        .widget<RichText>(find.textContaining(word, findRichText: true).first)
        .text,
    null,
  );
  return runs;
}

/// Android 14's curve shape: small text grows by more than large text, so a
/// 17 and a 24 scale by different ratios.
class _NonLinearScaler extends TextScaler {
  const _NonLinearScaler();

  @override
  double scale(double fontSize) => fontSize < 20 ? fontSize * 1.5 : fontSize * 1.2;

  @override
  double get textScaleFactor => 1.5;
}

Size _lineSize(WidgetTester tester, String text) =>
    tester.getSize(find.textContaining(text, findRichText: true).first);

const _densities = {
  'touch': CarbonDensity.touch,
  'desktop': CarbonDensity.compact,
};

final _fade = find.byWidgetPredicate(
  (w) =>
      w is DecoratedBox &&
      w.decoration is BoxDecoration &&
      (w.decoration as BoxDecoration).gradient is LinearGradient,
);

final _copyButton = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Copy',
);

bool _copyVisible(WidgetTester tester) => tester
    .widget<Visibility>(
      find.ancestor(of: _copyButton, matching: find.byType(Visibility)).first,
    )
    .visible;

void main() {
  setUpAll(() {
    // markdown_widget uses VisibilityDetector which has a debounce timer.
    // Setting updateInterval to zero makes callbacks fire synchronously in
    // tests, preventing the "pending timer" assertion failure on teardown.
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  testWidgets('renders prose text and gives code fences a copy button', (
    tester,
  ) async {
    await _pump(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining('hi', findRichText: true), findsWidgets);
    expect(_copyButton, findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('desktop reveals the fence copy button on hover', (tester) async {
    await _pump(tester);
    await tester.pumpAndSettle();

    expect(_copyVisible(tester), isFalse);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(
      tester.getCenter(
        find.textContaining('final', findRichText: true).first,
      ),
    );
    await tester.pump();

    expect(_copyVisible(tester), isTrue);
  });

  testWidgets('touch always shows the fence copy button', (tester) async {
    await _pump(tester, density: CarbonDensity.touch);
    await tester.pumpAndSettle();

    expect(_copyButton, findsOneWidget);
    expect(
      find.ancestor(of: _copyButton, matching: find.byType(Visibility)),
      findsNothing,
    );
  });

  testWidgets('task list items draw Carbon markers, not Material icons', (
    tester,
  ) async {
    await _pump(tester, data: '- [x] done\n- [ ] todo');
    await tester.pumpAndSettle();

    expect(find.byType(Icon), findsNothing);
    expect(find.byType(CarbonIcon), findsNWidgets(2));
  });

  group('prose', () {
    for (final entry in _densities.entries) {
      testWidgets('${entry.key} prose sits on the shared 24 line', (
        tester,
      ) async {
        await _pump(tester, density: entry.value, data: 'hello world');
        await tester.pumpAndSettle();

        final size = entry.key == 'touch'
            ? AbTokens.appleBody
            : AbTokens.transcriptDesktopProse;
        expect(_lineSize(tester, 'hello world').height, closeTo(24, 0.01));
        expect(_styleOf(tester, 'hello world')?.fontSize, size);
      });

      testWidgets('${entry.key} list bullets centre on the first prose line', (
        tester,
      ) async {
        await _pump(tester, density: entry.value, data: '- item');
        await tester.pumpAndSettle();

        final bullet = find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.constraints == BoxConstraints.tight(const Size(5, 5)),
        );
        expect(bullet, findsOneWidget);
        expect(
          (tester.getCenter(bullet).dy -
                  tester.getCenter(find.textContaining('item', findRichText: true)).dy)
              .abs(),
          lessThan(0.5),
        );
      });
    }

    testWidgets('list bullets centre on the line under a non-linear scale', (
      tester,
    ) async {
      await _pump(
        tester,
        density: CarbonDensity.touch,
        data: '- item',
        textScaler: const _NonLinearScaler(),
      );
      await tester.pumpAndSettle();

      final bullet = find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.constraints == BoxConstraints.tight(const Size(5, 5)),
      );
      final item = find.textContaining('item', findRichText: true);
      expect(
        (tester.getCenter(bullet).dy - tester.getCenter(item).dy).abs(),
        lessThan(0.5),
      );
    });
  });

  group('inline code', () {
    testWidgets('touch drops to the code size without growing the line', (
      tester,
    ) async {
      await _pump(
        tester,
        density: CarbonDensity.touch,
        data: 'run `flutter test` now',
      );
      await tester.pumpAndSettle();

      final code = _styleOf(tester, 'flutter test');
      final role = _theme(tester).typography.code;
      expect(code?.fontSize, role.fontSize);
      expect(code?.fontFamily, role.fontFamily);
      expect(_lineSize(tester, 'run ').height, closeTo(24, 0.01));
    });

    testWidgets('touch code in a list item matches prose', (tester) async {
      await _pump(
        tester,
        density: CarbonDensity.touch,
        data: '- run `x` now',
      );
      await tester.pumpAndSettle();

      expect(
        _styleOf(tester, 'x')?.fontSize,
        _theme(tester).typography.code.fontSize,
      );
      expect(_lineSize(tester, 'run ').height, closeTo(24, 0.01));
    });

    testWidgets('desktop code is the compact body size on the 24 line', (
      tester,
    ) async {
      await _pump(tester, data: 'run `flutter test` now');
      await tester.pumpAndSettle();

      final code = _styleOf(tester, 'flutter test');
      final type = _theme(tester).typography;
      expect(code?.fontSize, type.body.fontSize);
      expect(code?.fontFamily, type.code.fontFamily);
      expect(_lineSize(tester, 'run ').height, closeTo(24, 0.01));
    });

    for (final entry in _densities.entries) {
      testWidgets('${entry.key} code in a heading keeps the heading size', (
        tester,
      ) async {
        await _pump(tester, density: entry.value, data: '## Title `x`');
        await tester.pumpAndSettle();

        final heading = _styleOf(tester, 'Title ');
        expect(_styleOf(tester, 'x')?.fontSize, heading?.fontSize);
      });
    }
  });

  group('headings', () {
    for (final entry in _densities.entries) {
      testWidgets('${entry.key} headings are never smaller than prose', (
        tester,
      ) async {
        await _pump(
          tester,
          density: entry.value,
          data: '# one\n\n## two\n\n### three\n\n#### four\n\n##### five\n\n###### six\n\nbody',
        );
        await tester.pumpAndSettle();

        final prose = _styleOf(tester, 'body')!.fontSize!;
        final type = _theme(tester).typography;
        for (final word in ['two', 'three', 'four', 'five', 'six']) {
          final style = _styleOf(tester, word)!;
          expect(style.fontSize, prose, reason: word);
          expect(style.fontWeight, FontWeight.w600, reason: word);
        }
        expect(_styleOf(tester, 'one')?.fontSize, type.headingLarge.fontSize);
        final colors = _theme(tester).colors;
        expect(_styleOf(tester, 'two')?.color, colors.textPrimary);
        expect(_styleOf(tester, 'four')?.color, colors.textSecondary);
      });
    }

    testWidgets('transcript headings carry no rule', (tester) async {
      await _pump(tester, data: '# Head\n\ntext');
      await tester.pumpAndSettle();

      expect(_ruledBoxes(), findsNothing);
    });
  });

  group('tables', () {
    const table = '| Name | Count |\n|:---|---:|\n| bridge | 12 |';

    for (final entry in _densities.entries) {
      testWidgets('${entry.key} renders the document table', (tester) async {
        await _pump(tester, density: entry.value, data: table);
        await tester.pumpAndSettle();

        final grid = tester.widget<Table>(find.byType(Table));
        expect(grid.border!.top.color, _theme(tester).colors.borderSubtle01);
        expect(
          grid.defaultVerticalAlignment,
          TableCellVerticalAlignment.top,
        );
        final name = tester.getRect(find.text('Name', findRichText: true));
        final bridge = tester.getRect(find.text('bridge', findRichText: true));
        expect((name.left - bridge.left).abs(), lessThan(1));
        final count = tester.getRect(find.text('Count', findRichText: true));
        final twelve = tester.getRect(find.text('12', findRichText: true));
        expect((count.right - twelve.right).abs(), lessThan(1));
      });

      testWidgets('${entry.key} cell text is top-aligned in a tall row', (
        tester,
      ) async {
        await _pump(
          tester,
          density: entry.value,
          width: 240,
          data:
              '| A | B |\n|:---|:---|\n| a long cell that has to wrap onto several lines here | x |',
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final long = tester.getRect(find.textContaining('long cell', findRichText: true));
        final short = tester.getRect(find.text('x', findRichText: true));
        expect(long.height, greaterThan(short.height));
        expect((long.top - short.top).abs(), lessThan(1));
        expect(tester.getSize(find.byType(Table)).width, lessThanOrEqualTo(240));
      });
    }

    testWidgets('touch cell text is the label size, header bold', (
      tester,
    ) async {
      await _pump(tester, density: CarbonDensity.touch, data: table);
      await tester.pumpAndSettle();

      final label = _theme(tester).typography.label;
      expect(_styleOf(tester, 'bridge')?.fontSize, label.fontSize);
      expect(_styleOf(tester, 'Name')?.fontSize, label.fontSize);
      expect(_styleOf(tester, 'Name')?.fontWeight, FontWeight.w600);
    });

    testWidgets('desktop cell text is the compact body size', (tester) async {
      await _pump(tester, data: table);
      await tester.pumpAndSettle();

      final body = _theme(tester).typography.body;
      expect(_styleOf(tester, 'bridge')?.fontSize, body.fontSize);
      expect(_styleOf(tester, 'Name')?.fontWeight, FontWeight.w600);
    });

    testWidgets('code in a table cell keeps the cell size', (tester) async {
      await _pump(
        tester,
        density: CarbonDensity.touch,
        data: '| A |\n|:---|\n| `x` |',
      );
      await tester.pumpAndSettle();

      expect(
        _styleOf(tester, 'x')?.fontSize,
        _theme(tester).typography.label.fontSize,
      );
    });
  });

  testWidgets('the transcript keeps single newlines', (tester) async {
    await _pump(tester, data: 'first\nsecond');
    await tester.pumpAndSettle();

    expect(
      find.textContaining('first second', findRichText: true),
      findsNothing,
    );
  });

  group('fences', () {
    for (final entry in _densities.entries) {
      testWidgets('${entry.key} fence code is set at 13', (tester) async {
        await _pump(tester, density: entry.value);
        await tester.pumpAndSettle();

        final runs = _runsBeside(tester, 'final');
        // The keyword alone would pass on a fence whose plain runs kept the
        // palette's own size.
        expect(runs.map((r) => r.$1).join(), 'final x = 1;');
        expect(runs.length, greaterThan(1));
        for (final (text, style) in runs) {
          expect(style?.fontSize, AbTokens.transcriptFenceFont, reason: text);
        }
      });

      testWidgets('${entry.key} fence that overflows fades until its end', (
        tester,
      ) async {
        await _pump(
          tester,
          density: entry.value,
          width: 320,
          data: '```\n${'x' * 200}\n```',
        );
        await tester.pumpAndSettle();
        expect(_fade, findsOneWidget);

        await tester.drag(
          find.byType(SingleChildScrollView).last,
          const Offset(-5000, 0),
        );
        await tester.pumpAndSettle();
        expect(_fade, findsNothing);
      });

      testWidgets('${entry.key} fence that fits shows no fade', (tester) async {
        await _pump(tester, density: entry.value);
        await tester.pumpAndSettle();

        expect(_fade, findsNothing);
      });
    }

    testWidgets('touch fence code runs on the footnote line', (tester) async {
      await _pump(tester, density: CarbonDensity.touch);
      await tester.pumpAndSettle();

      expect(_lineSize(tester, 'final').height, closeTo(18, 0.01));
    });

    testWidgets('desktop fence keeps its 1.5 leading', (tester) async {
      await _pump(tester);
      await tester.pumpAndSettle();

      expect(
        _lineSize(tester, 'final').height,
        closeTo(AbTokens.transcriptFenceFont * 1.5, 0.5),
      );
    });

    testWidgets('touch fence carries its language and Copy in a header', (
      tester,
    ) async {
      await _pump(tester, density: CarbonDensity.touch);
      await tester.pumpAndSettle();

      expect(find.text('dart'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('dart'),
          matching: find.byType(SelectionContainer),
        ),
        findsWidgets,
      );
      final copy = tester.getRect(_copyButton);
      expect(
        copy.bottom,
        lessThanOrEqualTo(
          tester
              .getRect(find.textContaining('final', findRichText: true).first)
              .top,
        ),
      );
      expect(copy.height, AbCarbonScope.touchTarget);
    });

    testWidgets('an untagged touch fence still has Copy and no label', (
      tester,
    ) async {
      await _pump(
        tester,
        density: CarbonDensity.touch,
        data: '```\nplain\n```',
      );
      await tester.pumpAndSettle();

      expect(_copyButton, findsOneWidget);
      expect(find.text(''), findsOneWidget);
    });

    testWidgets('touch fence has no end gutter, desktop keeps one', (
      tester,
    ) async {
      await _pump(tester, density: CarbonDensity.touch);
      await tester.pumpAndSettle();
      final touchScroll = tester.getRect(find.byType(SingleChildScrollView).last);
      expect(tester.getRect(_copyButton).right, touchScroll.right);

      await _pump(tester);
      await tester.pumpAndSettle();
      final desktopScroll = tester.getRect(find.byType(SingleChildScrollView).last);
      expect(
        tester.getRect(_copyButton).left,
        greaterThanOrEqualTo(desktopScroll.right),
      );
    });
  });

  group('file viewer generators', () {
    Future<void> pumpDocument(WidgetTester tester, String data) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AbCarbonScope(
                density: CarbonDensity.compact,
                child: Builder(
                  builder: (context) => MarkdownBlock(
                    data: data,
                    selectable: false,
                    generator: markdownDocumentGenerator,
                    config: buildMarkdownDocumentConfig(context),
                  ),
                ),
              ),
            ),
          ),
        );

    testWidgets('still draws ruled headings and the document prose leading', (
      tester,
    ) async {
      await pumpDocument(tester, '# Head\n\nsome `code` text');
      await tester.pumpAndSettle();

      expect(_ruledBoxes(), findsOneWidget);
      final theme = CarbonTheme.of(tester.element(find.byType(MarkdownBlock)));
      final body = theme.typography.body;
      final prose = tester.widget<RichText>(
        find.textContaining('some', findRichText: true),
      );
      TextStyle? code;
      void walk(InlineSpan span, TextStyle? inherited) {
        if (span is! TextSpan) return;
        final here = inherited?.merge(span.style) ?? span.style;
        if (span.text == 'code') code = here;
        for (final child in span.children ?? const <InlineSpan>[]) {
          walk(child, here);
        }
      }

      walk(prose.text, null);
      expect(code?.fontSize, body.fontSize);
      expect(code?.height, 1.55);
    });
  });
}

final _ruledBoxesFinder = find.byWidgetPredicate((w) {
  if (w is! Container) return false;
  final decoration = w.decoration;
  return decoration is BoxDecoration &&
      decoration.border is Border &&
      (decoration.border! as Border).bottom != BorderSide.none &&
      (decoration.border! as Border).top == BorderSide.none;
});

Finder _ruledBoxes() => _ruledBoxesFinder;
