import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/explore_items.dart';
import 'package:antgrid/widgets/transcript/tool_display.dart';

AgentItem _item(
  String action, {
  String? target,
  String? scope,
  String? summary,
  int? more,
  String? status,
  String id = 'i',
}) => AgentItem(
  itemId: id,
  kind: 'tool_call',
  status: status,
  display: ToolDisplay(
    action: action,
    target: target,
    scope: scope,
    summary: summary,
    more: more,
  ),
);

Future<InlineSpan?> _span(
  WidgetTester tester,
  AgentItem item, {
  bool failed = false,
  CarbonDensity density = CarbonDensity.compact,
}) async {
  InlineSpan? out;
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: CarbonTheme(
        data: CarbonThemeData.forBrightness(
          Brightness.light,
        ).copyWith(density: density),
        child: Builder(
          builder: (context) {
            out = toolHeaderSpan(context, item, failed: failed);
            return const SizedBox();
          },
        ),
      ),
    ),
  );
  return out;
}

String _plain(InlineSpan s) => s.toPlainText();

List<TextSpan> _flat(InlineSpan s) {
  final t = s as TextSpan;
  return [TextSpan(text: t.text, style: t.style), ...?t.children?.cast<TextSpan>()];
}

void main() {
  testWidgets('on touch the sans and mono spans are both quiet', (
    tester,
  ) async {
    final span =
        await _span(
              tester,
              _item('read', target: 'a.ts'),
              density: CarbonDensity.touch,
            )
            as TextSpan;
    final touch = CarbonThemeData.forBrightness(
      Brightness.light,
    ).copyWith(density: CarbonDensity.touch);
    final target = span.children!.first as TextSpan;
    expect(target.text, 'a.ts');
    expect(span.style?.color, touch.colors.textSecondary);
    expect(span.style?.fontSize, touch.typography.label.fontSize);
    expect(target.style?.color, touch.colors.textSecondary);
    expect(target.style?.fontSize, touch.typography.code.fontSize);
    expect(target.style?.fontFamily, isNot(span.style?.fontFamily));
  });

  testWidgets('tense follows status', (tester) async {
    for (final e in {
      'running': 'Reading a.ts',
      'pending': 'Reading a.ts',
      'completed': 'Read a.ts',
      null: 'Read a.ts',
    }.entries) {
      final s = await _span(tester, _item('read', target: 'a.ts', status: e.key));
      expect(_plain(s!), e.value);
    }
  });

  testWidgets('summary wins', (tester) async {
    final s = await _span(
      tester,
      _item('run', target: 'bun test', summary: 'Run the tests'),
    );
    expect(_plain(s!), 'Run the tests');
  });

  testWidgets('prose targets are sans, others mono', (tester) async {
    final web = _flat((await _span(tester, _item('web', target: 'q')))!);
    expect(web[1].style, web[0].style);
    final read = _flat((await _span(tester, _item('read', target: 'a')))!);
    expect(read[1].style?.fontFamily, isNot(read[0].style?.fontFamily));
  });

  testWidgets('connectors', (tester) async {
    expect(
      _plain((await _span(tester, _item('search', target: 'foo', scope: 'src')))!),
      'Searched for foo in src',
    );
    expect(
      _plain((await _span(tester, _item('move', target: 'a', scope: 'b')))!),
      'Moved a → b',
    );
    expect(
      _plain((await _span(tester, _item('search', target: 'foo')))!),
      'Searched for foo',
    );
  });

  testWidgets('more trails the target in sans', (tester) async {
    final s = (await _span(tester, _item('read', target: 'a.ts', more: 2)))!;
    expect(_plain(s), 'Read a.ts +2 more');
    final spans = _flat(s);
    expect(spans.last.style, spans.first.style);
  });

  testWidgets('no-target verbs and missing targets', (tester) async {
    expect(_plain((await _span(tester, _item('todo')))!), 'Updated todos');
    expect(_plain((await _span(tester, _item('ask')))!), 'Asked a question');
    expect(_plain((await _span(tester, _item('plan')))!), 'Presented plan');
    expect(await _span(tester, _item('read')), isNull);
  });

  testWidgets('unknown action and absent display give null', (tester) async {
    expect(await _span(tester, _item('teleport', target: 'x')), isNull);
    expect(
      await _span(tester, const AgentItem(itemId: 'i', kind: 'tool_call')),
      isNull,
    );
  });

  testWidgets('failed paints every span in the error colour', (tester) async {
    final s = await _span(
      tester,
      _item('search', target: 'foo', scope: 'src'),
      failed: true,
    );
    final spans = _flat(s!);
    expect(spans.length, 4);
    final c = spans.first.style?.color;
    expect(c, isNotNull);
    for (final t in spans) {
      expect(t.style?.color, c);
    }
  });

  test('isExploreItem', () {
    expect(isExploreItem(_item('read', target: 'a')), isTrue);
    expect(isExploreItem(_item('run', target: 'a')), isFalse);
    expect(isExploreItem(_item('read', target: 'a', status: 'error')), isFalse);
    expect(
      isExploreItem(_item('read', target: 'a', status: 'cancelled')),
      isFalse,
    );
    expect(
      isExploreItem(
        const AgentItem(
          itemId: 'x',
          kind: 'tool_call',
          toolKind: 'read',
        ),
      ),
      isFalse,
    );
  });

  test('exploreGroupTitle counts distinct files and pluralizes', () {
    final items = [
      _item('read', target: 'a', id: '1'),
      _item('read', target: 'a', id: '2'),
      _item('read', target: 'b', id: '3'),
      _item('search', target: 'q', id: '4'),
      _item('list', target: '.', id: '5'),
      _item('list', target: 'src', id: '6'),
    ];
    expect(
      exploreGroupTitle(items, live: false),
      'Explored 2 files, 1 search, 2 directories',
    );
    expect(
      exploreGroupTitle(items.sublist(0, 1) + items.sublist(3, 4), live: true),
      'Exploring 1 file, 1 search',
    );
    expect(
      exploreGroupTitle([_item('search'), _item('search', id: 'b')], live: false),
      'Explored 2 searches',
    );
  });

  test('exploreGroupTitle counts the extra targets one call reports', () {
    expect(
      exploreGroupTitle([
        _item('read', target: 'a', more: 2, id: '1'),
        _item('read', target: 'a', id: '2'),
        _item('search', target: 'q', more: 1, id: '3'),
      ], live: false),
      'Explored 3 files, 2 searches',
    );
  });
}
