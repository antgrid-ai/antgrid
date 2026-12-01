import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/terminal_hyperlink_preview.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/carbon_guard.dart';

const Size _panel = Size(600, 400);

Future<void> _pump(
  WidgetTester tester,
  String uri,
  Offset anchor, {
  double width = 600,
}) {
  return tester.pumpWidget(
    MaterialApp(
      // Dark, so the scope resolves a theme that differs from the one
      // `CarbonTheme.of` falls back to without a scope: a colour assertion
      // against the fallback would otherwise stay green however the emphasis
      // is wired.
      theme: ThemeData.dark(),
      home: AbCarbonScope(
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              height: _panel.height,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: TerminalHyperlinkPreview(uri: uri, anchor: anchor),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The card's rect relative to the panel it floats in.
///
/// The widget itself is `Positioned.fill`, so its own rect IS the panel.
Rect _card(WidgetTester tester) {
  final panel = tester.getTopLeft(find.byType(TerminalHyperlinkPreview));
  return tester
      .getRect(find.byKey(TerminalHyperlinkPreview.cardKey))
      .shift(-panel);
}

/// Every painted run in the readout, paired with the colour it is drawn in.
///
/// The URI is three sibling [Text]s, not one rich run — see the widget for why
/// the host has to be laid out on its own.
List<(String, Color?)> _spans(WidgetTester tester) {
  final riches = tester.widgetList<RichText>(
    find.descendant(
      of: find.byType(TerminalHyperlinkPreview),
      matching: find.byType(RichText),
    ),
  );
  final out = <(String, Color?)>[];
  for (final rich in riches) {
    rich.text.visitChildren((span) {
      if (span is TextSpan && (span.text ?? '').isNotEmpty) {
        out.add((span.text!, span.style?.color));
      }
      return true;
    });
  }
  return out;
}

String _text(WidgetTester tester) => _spans(tester).map((s) => s.$1).join();

/// The colours the card resolved, read from inside it.
CarbonColors _colors(WidgetTester tester) => CarbonTheme.of(
  tester.element(find.byKey(TerminalHyperlinkPreview.cardKey)),
).colors;

/// What `CarbonTheme.of` yields with no scope above: a painted colour equal to
/// one of these did not come from the scope.
final CarbonColors _fallback = CarbonThemeData.forBrightness(
  Brightness.light,
).colors;

void main() {
  group('TerminalHyperlinkPreview', () {
    const link = 'https://github.com/antgrid-ai/antgrid/pull/13';

    testWidgets('paints from the scope theme, not the unscoped fallback', (
      tester,
    ) async {
      await _pump(
        tester,
        'https://github.com@evil.example/x',
        const Offset(100, 100),
      );

      final colors = _colors(tester);
      expect(colors.textPrimary, isNot(_fallback.textPrimary));
      expect(colors.textHelper, isNot(_fallback.textHelper));
      final spans = _spans(tester);
      expect(spans[1].$2, colors.textPrimary);
      expect(spans.first.$2, colors.textHelper);
    });

    testWidgets('builds from Carbon widgets only', (tester) async {
      await _pump(tester, link, const Offset(100, 100));

      expect(
        abWidgetsInScope(tester, scope: find.byType(TerminalHyperlinkPreview)),
        isEmpty,
      );
    });

    testWidgets('shows the payload verbatim', (tester) async {
      await _pump(tester, link, const Offset(100, 100));

      expect(_text(tester), link);
    });

    // A readout that normalized would show the user a string the terminal does
    // not contain, on exactly the characters they are here to compare.
    testWidgets('does not normalize the case it was handed', (tester) async {
      await _pump(tester, 'https://GitHub.COM/OK', const Offset(100, 100));

      expect(_text(tester), 'https://GitHub.COM/OK');
    });

    // The point of the split: an impostor parked in userinfo reads dim and the
    // host that actually resolves reads bright, which is the reverse of how the
    // URI is written.
    testWidgets('paints the host brightest, userinfo prefix dimmest', (
      tester,
    ) async {
      await _pump(
        tester,
        'https://github.com@evil.example/antgrid/pull/13',
        const Offset(100, 100),
      );

      final spans = _spans(tester);
      expect(spans.first, ('https://github.com@', _colors(tester).textHelper));
      expect(spans[1], ('evil.example', _colors(tester).textPrimary));
      expect(spans.last.$1, '/antgrid/pull/13');
    });

    // Searching the raw text for the parsed host finds the FIRST occurrence,
    // which an attacker puts in the userinfo -- lighting up the impostor and
    // leaving the real destination reading as body text.
    testWidgets('a userinfo wearing the host does not steal the highlight', (
      tester,
    ) async {
      await _pump(tester, 'https://b.com.evil@b.com/x', const Offset(100, 100));

      final spans = _spans(tester);
      expect(spans.first, ('https://b.com.evil@', _colors(tester).textHelper));
      expect(spans[1], ('b.com', _colors(tester).textPrimary));
      expect(spans.last.$1, '/x');
    });

    // `Uri.host` percent-encodes a raw unicode host, so it does not occur in
    // the payload at all -- a search for it finds nothing and silently drops
    // the emphasis on the one shape it exists to expose.
    testWidgets('emphasizes a raw unicode host too', (tester) async {
      await _pump(tester, 'https://\u0430pple.com/login', const Offset(10, 10));

      final spans = _spans(tester);
      expect(spans[1], ('\u0430pple.com', _colors(tester).textPrimary));
    });

    // A single rich run elides its TAIL, and behind a padded userinfo the tail
    // IS the host -- so the card would render as a clean GitHub URL and confirm
    // the lie it exists to expose.
    testWidgets('keeps the host when a padded userinfo overflows the card', (
      tester,
    ) async {
      const host = 'evil.example';
      await _pump(
        tester,
        'https://github.com.${'padding.' * 40}@$host/pull/13',
        const Offset(10, 10),
      );

      final paragraph = tester.renderObject<RenderParagraph>(find.text(host));
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.size.width, greaterThan(0));
      // The elidable prefix is what gave up its width instead.
      expect(_card(tester).width, lessThanOrEqualTo(_panel.width));
    });

    // Bidi overrides re-order glyphs across span boundaries, so a payload
    // carrying one paints a reading order that is not the URI's -- and the
    // deception check cannot see it, because the host itself is clean.
    testWidgets('spells out a bidi control rather than obeying it', (
      tester,
    ) async {
      await _pump(
        tester,
        'https://evil.example/\u202Egro.dirgtna',
        const Offset(10, 10),
      );

      final text = _text(tester);
      expect(text, contains('%E2%80%AE'));
      expect(text, isNot(contains('\u202E')));
    });

    // A hover is not consent to display a secret, and before this readout
    // existed the view painted only an underline.
    testWidgets('masks the password half of a userinfo', (tester) async {
      await _pump(
        tester,
        'https://oauth2:ghp_LIVE_TOKEN@github.com/org/repo',
        const Offset(10, 10),
      );

      final text = _text(tester);
      expect(text, isNot(contains('ghp_LIVE_TOKEN')));
      expect(text, startsWith('https://oauth2:'));
      expect(_spans(tester)[1].$1, 'github.com');
    });

    // Nothing to emphasize, and a guess about which characters are the host is
    // exactly the wrong thing to be confident about.
    testWidgets('renders an unparseable payload flat', (tester) async {
      await _pump(tester, 'not a url at all', const Offset(100, 100));

      final spans = _spans(tester);
      expect(spans.length, 1);
      expect(spans.single.$1, 'not a url at all');
    });

    testWidgets('parks below the pointer, left edge on it', (tester) async {
      await _pump(tester, link, const Offset(100, 100));

      final card = _card(tester);
      expect(card.left, 100);
      expect(card.top, greaterThan(100));
    });

    // The prompt the user is typing into is the bottom line of the panel, so
    // the card has to leave it alone rather than settle over it.
    testWidgets('flips above the pointer near the bottom edge', (tester) async {
      await _pump(tester, link, Offset(100, _panel.height - 4));

      final card = _card(tester);
      expect(card.bottom, lessThan(_panel.height - 4));
      expect(card.top, greaterThanOrEqualTo(0));
    });

    testWidgets('slides inward rather than off the right edge', (tester) async {
      await _pump(tester, link, Offset(_panel.width - 4, 100));

      final card = _card(tester);
      expect(card.right, lessThanOrEqualTo(_panel.width));
      expect(card.left, lessThan(_panel.width - 4));
    });

    // A URI is unbounded program-chosen text; without the cap one long enough
    // would span the terminal it overlays.
    testWidgets('caps its width on a very long URI', (tester) async {
      await _pump(
        tester,
        'https://example.com/${'segment/' * 200}',
        const Offset(100, 100),
      );

      final card = _card(tester);
      expect(card.width, lessThan(_panel.width * 0.75));
      expect(card.right, lessThanOrEqualTo(_panel.width));
    });
  });

  group('TerminalHyperlinkPreview detected links', () {
    Finder icon(CarbonIcons glyph) => find.byWidgetPredicate(
      (w) => w is CarbonIcon && w.icon == glyph,
      description: 'CarbonIcon($glyph)',
    );

    testWidgets('shows a path with its line and none of the scheme', (
      tester,
    ) async {
      await _pump(
        tester,
        'antgrid-path:?p=src%2Fa.ts&b=r&k=f&n=12',
        const Offset(100, 100),
      );

      expect(_text(tester), 'src/a.ts:12');
      expect(find.textContaining('antgrid'), findsNothing);
      expect(icon(CarbonIcons.document), findsOneWidget);
    });

    testWidgets('shows the column when the link carries one', (tester) async {
      await _pump(
        tester,
        'antgrid-path:?p=src%2Fa.ts&b=s&k=f&n=12&c=5',
        const Offset(100, 100),
      );

      expect(_text(tester), 'src/a.ts:12:5');
    });

    testWidgets('picks the icon from the kind of what it names', (
      tester,
    ) async {
      await _pump(
        tester,
        'antgrid-path:?p=app%2Flib&b=r&k=d',
        const Offset(100, 100),
      );
      expect(icon(CarbonIcons.folder), findsOneWidget);

      await _pump(
        tester,
        'antgrid-path:?p=C%3A%2Fx%2Fa.png&b=a&k=i',
        const Offset(100, 100),
      );
      expect(icon(CarbonIcons.image), findsOneWidget);
      expect(icon(CarbonIcons.folder), findsNothing);
      expect(icon(CarbonIcons.document), findsNothing);
    });

    testWidgets('spells out a bidi control in a printed path', (tester) async {
      await _pump(
        tester,
        'antgrid-path:?p=src%2F%E2%80%AEgnp.ts&b=r&k=f',
        const Offset(10, 10),
      );

      final text = _text(tester);
      expect(text, contains('%E2%80%AE'));
      expect(text, isNot(contains('\u202E')));
    });

    testWidgets('a path of an unknown kind reads as a plain file', (
      tester,
    ) async {
      await _pump(
        tester,
        'antgrid-path:?p=a%2Fb&b=r&k=z',
        const Offset(100, 100),
      );

      expect(_text(tester), 'a/b');
      expect(icon(CarbonIcons.document), findsOneWidget);
      expect(icon(CarbonIcons.link), findsNothing);
    });

    testWidgets('a malformed path link shows a neutral label, not its scheme', (
      tester,
    ) async {
      await _pump(
        tester,
        'antgrid-path:?p=%FF&b=r&k=f',
        const Offset(100, 100),
      );

      expect(_text(tester), 'Unreadable path link');
      expect(find.textContaining('antgrid'), findsNothing);
      expect(find.textContaining('%FF'), findsNothing);
      expect(icon(CarbonIcons.document), findsOneWidget);
      expect(icon(CarbonIcons.link), findsNothing);
    });

    testWidgets('a long path keeps its file name and line, not its head', (
      tester,
    ) async {
      final path = 'src/${'deep/' * 60}file.ts';
      await _pump(
        tester,
        'antgrid-path:?p=${Uri.encodeComponent(path)}&b=r&k=f&n=12',
        const Offset(100, 100),
      );

      final text = _text(tester);
      expect(text, startsWith('…'));
      expect(text, endsWith('/file.ts:12'));
      expect(text, isNot(contains('src/')));
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byType(TerminalHyperlinkPreview),
          matching: find.byType(RichText),
        ),
      );
      expect(paragraph.didExceedMaxLines, isFalse);
    });

    testWidgets('a long astral path never starts its tail on half a pair', (
      tester,
    ) async {
      // Under the readout's own length cap, so only the fit search cuts it.
      final path = '\u{1F600}' * 55;
      for (final width in <double>[110, 143, 177, 211, 245, 289, 333, 377]) {
        await _pump(
          tester,
          'antgrid-path:?p=${Uri.encodeComponent(path)}&b=r&k=f&n=12',
          const Offset(20, 20),
          width: width,
        );

        final text = _text(tester);
        expect(text, startsWith('…'), reason: 'width $width');
        expect(text.length, greaterThan(1), reason: 'width $width');
        final units = text.codeUnits;
        for (var i = 1; i < units.length; i++) {
          final unit = units[i];
          final isLow = unit >= 0xDC00 && unit <= 0xDFFF;
          final isHigh = unit >= 0xD800 && unit <= 0xDBFF;
          if (isLow) {
            final prev = units[i - 1];
            expect(
              prev >= 0xD800 && prev <= 0xDBFF,
              isTrue,
              reason: 'lone low surrogate at $i, width $width',
            );
          }
          if (isHigh) {
            expect(
              i + 1 < units.length &&
                  units[i + 1] >= 0xDC00 &&
                  units[i + 1] <= 0xDFFF,
              isTrue,
              reason: 'lone high surrogate at $i, width $width',
            );
          }
        }
      }
    });

    testWidgets('shows a detected URL as the inner URL with host emphasis', (
      tester,
    ) async {
      await _pump(
        tester,
        'antgrid-url:https://github.com@evil.example/a?b=1#c',
        const Offset(100, 100),
      );

      final spans = _spans(tester);
      expect(spans.first, ('https://github.com@', _colors(tester).textHelper));
      expect(spans[1], ('evil.example', _colors(tester).textPrimary));
      expect(spans.last.$1, '/a?b=1#c');
      expect(find.textContaining('antgrid-url'), findsNothing);
      expect(icon(CarbonIcons.link), findsOneWidget);
    });
  });
}
