import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/transcript_row_memo.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

AgentItem _item(String id, {String? text}) =>
    AgentItem(itemId: id, kind: 'message', role: 'assistant', text: text);

void main() {
  group('TranscriptRowWidgetMemo', () {
    late TranscriptRowWidgetMemo memo;
    var builds = 0;
    Widget build() {
      builds++;
      return const SizedBox();
    }

    setUp(() {
      memo = TranscriptRowWidgetMemo();
      builds = 0;
    });

    test('rebuilds when the item, index or variant moves', () {
      final item = _item('a');
      MessageRowData row(AgentItem i) => MessageRowData(i, isUser: false);
      memo.widgetFor(row(item), 0, 0, build);
      expect(builds, 1);

      memo.widgetFor(row(_item('a')), 0, 0, build);
      expect(builds, 2);
      final next = _item('a');
      memo.widgetFor(row(next), 1, 0, build);
      expect(builds, 3);
      memo.widgetFor(row(next), 1, 1, build);
      expect(builds, 4);
      memo.widgetFor(row(next), 1, 1, build);
      expect(builds, 4);

    });

    test('message rows differing only in isReply are not interchangeable', () {
      final item = _item('a');
      memo.widgetFor(MessageRowData(item, isUser: false), 0, 0, build);
      memo.widgetFor(
        MessageRowData(item, isUser: false, isReply: true),
        0,
        0,
        build,
      );
      expect(builds, 2);
    });

    test('message rows reuse their widget for an equal reply menu only', () {
      final item = _item('a');
      MessageRowData row(String target) => MessageRowData(
        item,
        isUser: false,
        isReply: true,
      ).withReplyChrome(menu: (kind: 'demo', target: target));
      memo.widgetFor(row('u1'), 0, 0, build);
      memo.widgetFor(row('u1'), 0, 0, build);
      expect(builds, 1);
      memo.widgetFor(row('u2'), 0, 0, build);
      expect(builds, 2);
      memo.widgetFor(
        MessageRowData(item, isUser: false, isReply: true),
        0,
        0,
        build,
      );
      expect(builds, 3);
    });

    test('message rows reuse their widget for an equal footer only', () {
      final item = _item('a');
      MessageRowData row(Object? payload) =>
          MessageRowData(item, isUser: false, isReply: true).withReplyChrome(
            menu: (kind: 'demo', target: 'u1'),
            footer: payload == null ? null : (kind: 'demo', payload: payload),
          );
      memo.widgetFor(row((name: 'x', at: (id: 't1'))), 0, 0, build);
      memo.widgetFor(row((name: 'x', at: (id: 't1'))), 0, 0, build);
      expect(builds, 1);
      memo.widgetFor(row((name: 'x', at: (id: 't2'))), 0, 0, build);
      expect(builds, 2);
      memo.widgetFor(row(null), 0, 0, build);
      expect(builds, 3);
    });

    test('extension rows reuse their widget while kind, key and payload are '
        'equal', () {
      ExtensionRowData row(Object payload, {String key = 'k'}) =>
          ExtensionRowData('demo', payload, key: key);
      memo.widgetFor(row((a: 1, b: 'x')), 0, 0, build);
      memo.widgetFor(row((a: 1, b: 'x')), 0, 0, build);
      expect(builds, 1);
      memo.widgetFor(row((a: 1, b: 'x'), key: 'other'), 0, 0, build);
      expect(builds, 2);
    });

    test('a new payload object rebuilds the row', () {
      final first = Object();
      memo.widgetFor(ExtensionRowData('demo', first, key: 'k'), 0, 0, build);
      memo.widgetFor(ExtensionRowData('demo', Object(), key: 'k'), 0, 0, build);
      expect(builds, 2);
    });

    test('group rows hit while unchanged and miss on any input', () {
      final a = AgentItem(itemId: 'a', kind: 'tool_call');
      final b = AgentItem(itemId: 'b', kind: 'tool_call');
      ExploreGroupRowData group(
        List<AgentItem> items, {
        bool live = false,
        bool expanded = false,
      }) => ExploreGroupRowData(items: items, live: live, expanded: expanded);
      memo.widgetFor(group([a, b]), 0, 0, build);
      memo.widgetFor(group([a, b]), 0, 0, build);
      expect(builds, 1);
      memo.widgetFor(group([a, b], live: true), 0, 0, build);
      expect(builds, 2);
      memo.widgetFor(group([a, b], live: true, expanded: true), 0, 0, build);
      expect(builds, 3);
      memo.widgetFor(group([a, b, a], live: true, expanded: true), 0, 0, build);
      expect(builds, 4);
      memo.widgetFor(group([a, a], live: true, expanded: true), 0, 0, build);
      expect(builds, 5);
    });

    test('nested is part of a tool or reasoning row key', () {
      final t = AgentItem(itemId: 't', kind: 'tool_call');
      memo.widgetFor(ToolCallRowData(t), 0, 0, build);
      memo.widgetFor(ToolCallRowData(t), 0, 0, build);
      expect(builds, 1);
      memo.widgetFor(ToolCallRowData(t, nested: true), 0, 0, build);
      expect(builds, 2);
      final r = AgentItem(itemId: 'r', kind: 'reasoning');
      memo.widgetFor(ReasoningRowData(r, isStreaming: false), 1, 0, build);
      memo.widgetFor(
        ReasoningRowData(r, isStreaming: false, nested: true),
        1,
        0,
        build,
      );
      expect(builds, 4);
    });

    test('retainOnly drops rows that left the list', () {
      final a = MessageRowData(_item('a'), isUser: false);
      final b = MessageRowData(_item('b'), isUser: false);
      memo.widgetFor(a, 0, 0, build);
      memo.widgetFor(b, 1, 0, build);
      expect(memo.length, 2);

      memo.retainOnly([b]);
      expect(memo.length, 1);
      memo.widgetFor(a, 0, 0, build);
      expect(builds, 3);
    });
  });
}
