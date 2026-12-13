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
