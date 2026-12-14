import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/rows/compaction_divider.dart';
import 'package:antgrid/widgets/transcript/rows/error_banner.dart';
import 'package:antgrid/widgets/transcript/rows/prompt_marker_row.dart';
import 'package:antgrid/widgets/transcript/rows/subtask_row.dart';
import 'package:antgrid/widgets/transcript/rows/unknown_row.dart';
import 'package:antgrid/widgets/transcript/transcript_carbon_kit.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';
import 'package:antgrid/widgets/agent_error_presentation.dart';

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(MaterialApp(home: Scaffold(body: AbCarbonScope(child: child))));
}

CarbonNotification _notification(WidgetTester tester) =>
    tester.widget<CarbonNotification>(find.byType(CarbonNotification));

void main() {
  group('ErrorBanner', () {
    test('maps every known category and falls back for unknown values', () {
      const cases = {
        'rate_limited': 'Rate limit reached',
        'quota_exceeded': 'Usage limit reached',
        'auth': 'Sign-in required',
        'network': 'Connection interrupted',
        'context_overflow': 'Conversation too long',
        'server_error': 'Agent service error',
        'aborted': 'Request stopped',
        'future_category': 'Agent error',
      };
      for (final entry in cases.entries) {
        expect(agentErrorCategoryLabel(entry.key), entry.value);
      }
    });

    testWidgets('shows friendly category, provider, and provider message', (
      tester,
    ) async {
      final data = ErrorRowData(
        turnId: 't1',
        error: const AgentError(
          category: 'network',
          message: 'connection lost',
          retryable: false,
          provider: 'OpenAI',
        ),
      );
      await _pump(tester, ErrorBanner(data: data, onDismiss: () {}));

      final n = _notification(tester);
      expect(n.kind, CarbonNotificationKind.error);
      expect(n.title, 'Connection interrupted · OpenAI');
      expect(n.subtitle, 'connection lost');
      expect(find.textContaining('try again'), findsNothing);
    });

    testWidgets('shows a retry delay without internal retryable wording', (
      tester,
    ) async {
      final data = ErrorRowData(
        turnId: 't1',
        error: const AgentError(
          category: 'network',
          message: 'connection lost',
          retryable: true,
          retryAfterMs: 30000,
        ),
      );
      await _pump(tester, ErrorBanner(data: data, onDismiss: () {}));

      expect(
        _notification(tester).subtitle,
        'connection lost\nTry again in 30 seconds.',
      );
      expect(find.textContaining('retryable'), findsNothing);
    });

    testWidgets('offers another attempt when no retry delay is provided', (
      tester,
    ) async {
      final data = ErrorRowData(
        turnId: 't1',
        error: const AgentError(
          category: 'network',
          message: 'connection lost',
          retryable: true,
        ),
      );
      await _pump(tester, ErrorBanner(data: data, onDismiss: () {}));

      expect(
        _notification(tester).subtitle,
        'connection lost\nYou can try again.',
      );
    });

    testWidgets('an empty provider message leaves the subtitle off', (
      tester,
    ) async {
      final data = ErrorRowData(
        turnId: 't1',
        error: const AgentError(
          category: 'auth',
          message: '',
          retryable: false,
        ),
      );
      await _pump(tester, ErrorBanner(data: data, onDismiss: () {}));

      final n = _notification(tester);
      expect(n.title, 'Sign-in required');
      expect(n.subtitle, isNull);
    });

    testWidgets('onDismiss fires when the close button is tapped', (
      tester,
    ) async {
      var dismissed = false;
      final data = ErrorRowData(
        turnId: 't1',
        error: const AgentError(
          category: 'network',
          message: 'connection lost',
          retryable: false,
        ),
      );
      await _pump(
        tester,
        ErrorBanner(data: data, onDismiss: () => dismissed = true),
      );

      await tester.tap(
        find.descendant(
          of: find.byType(CarbonNotification),
          matching: find.byType(CarbonButton),
        ),
      );
      await tester.pump();

      expect(dismissed, isTrue);
    });
  });

  group('CompactionDivider', () {
    testWidgets('shows context compacted', (tester) async {
      final data = CompactionRowData(
        const AgentItem(itemId: 'i1', kind: 'compaction'),
      );
      await _pump(tester, CompactionDivider(data: data));

      expect(find.text('Context compacted'), findsOneWidget);
    });
  });

  group('SubtaskRow', () {
    testWidgets('shows agent name and a status icon', (tester) async {
      final data = SubtaskRowData(
        const AgentItem(
          itemId: 'i1',
          kind: 'subtask',
          agent: 'reviewer',
          status: 'completed',
        ),
      );
      await _pump(tester, SubtaskRow(data: data));

      expect(find.text('reviewer'), findsOneWidget);
      expect(
        tester
            .widget<TranscriptStatusIcon>(find.byType(TranscriptStatusIcon))
            .status,
        'completed',
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is CarbonIconIndicator &&
              w.kind == CarbonIconIndicatorKind.succeeded,
        ),
        findsOneWidget,
      );
    });
  });

  group('PromptMarkerRow', () {
    testWidgets('shows waiting for approval when isPermission', (tester) async {
      const data = PromptMarkerRowData(id: 'p1', isPermission: true);
      await _pump(tester, const PromptMarkerRow(data: data));

      expect(find.text('Waiting for your approval'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is CarbonIconIndicator &&
              w.kind == CarbonIconIndicatorKind.cautionMinor,
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows waiting for an answer when not isPermission', (
      tester,
    ) async {
      const data = PromptMarkerRowData(id: 'q1', isPermission: false);
      await _pump(tester, const PromptMarkerRow(data: data));

      expect(find.text('Waiting for your answer'), findsOneWidget);
    });

    testWidgets('pluralises a grouped question marker', (tester) async {
      const data = PromptMarkerRowData(
        id: 'group:g-1',
        isPermission: false,
        questionCount: 3,
      );
      await _pump(tester, const PromptMarkerRow(data: data));

      expect(find.text('Waiting for your answers'), findsOneWidget);
    });
  });

  group('UnknownRow', () {
    testWidgets('shows {kind}: {text}', (tester) async {
      final data = UnknownRowData(
        const AgentItem(itemId: 'i1', kind: 'mystery', text: 'huh'),
      );
      await _pump(tester, UnknownRow(data: data));

      expect(find.text('mystery: huh'), findsOneWidget);
    });
  });
}
