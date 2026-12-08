import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/background_tasks_strip.dart';
import 'package:antgrid/widgets/transcript/transcript_carbon_kit.dart';

Widget _wrap(Widget child) => MaterialApp(home: AbCarbonScope(child: Scaffold(body: child)));

const _task = AgentBackgroundTask(
  taskId: 'task-1',
  kind: 'shell',
  title: 'bun dev',
  status: 'running',
);

bool _isStop(Widget w) => w is CarbonButton && w.semanticLabel == 'Stop task';

String? _family(WidgetTester tester, String text) =>
    tester.widget<Text>(find.text(text)).style?.fontFamily;

void main() {
  testWidgets('renders nothing when there are no tasks', (tester) async {
    await tester.pumpWidget(
      _wrap(BackgroundTasksStrip(tasks: const [], onStop: (_) {})),
    );
    expect(find.text('1 background task'), findsNothing);
    expect(find.byType(TranscriptDisclosureRow), findsNothing);
  });

  testWidgets('shows a count summary and expands to task rows', (tester) async {
    await tester.pumpWidget(
      _wrap(BackgroundTasksStrip(tasks: const [_task], onStop: (_) {})),
    );
    expect(find.text('1 background task'), findsOneWidget);
    expect(find.text('bun dev'), findsNothing);
    expect(
      tester
          .widget<TranscriptDisclosureRow>(
            find.byType(TranscriptDisclosureRow).first,
          )
          .expanded,
      isFalse,
    );

    await tester.tap(find.text('1 background task'));
    await tester.pump();
    expect(find.text('bun dev'), findsOneWidget);
    expect(
      tester
          .widget<TranscriptDisclosureRow>(
            find.byType(TranscriptDisclosureRow).first,
          )
          .expanded,
      isTrue,
    );
  });

  testWidgets('stop button fires onStop with the task', (tester) async {
    final stopped = <String>[];
    await tester.pumpWidget(
      _wrap(
        BackgroundTasksStrip(
          tasks: const [_task],
          onStop: (t) => stopped.add(t.taskId),
        ),
      ),
    );
    await tester.tap(find.text('1 background task'));
    await tester.pump();
    await tester.tap(find.byWidgetPredicate(_isStop));
    expect(stopped, ['task-1']);
  });

  testWidgets('a task that is not killable has no stop button', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BackgroundTasksStrip(
          tasks: const [
            AgentBackgroundTask(
              taskId: 'task-2',
              kind: 'shell',
              title: 'bun dev',
              status: 'running',
              killable: false,
            ),
          ],
          onStop: (_) {},
        ),
      ),
    );
    await tester.tap(find.text('1 background task'));
    await tester.pump();
    expect(find.text('bun dev'), findsOneWidget);
    expect(find.byWidgetPredicate(_isStop), findsNothing);
  });

  testWidgets('a paused task still shows a status glyph', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BackgroundTasksStrip(
          tasks: const [
            AgentBackgroundTask(
              taskId: 'task-3',
              kind: 'subagent',
              title: 'Review the auth flow',
              status: 'paused',
            ),
          ],
          onStop: (_) {},
        ),
      ),
    );
    await tester.tap(find.text('1 background task'));
    await tester.pump();
    final indicator = tester.widget<CarbonIconIndicator>(
      find.byType(CarbonIconIndicator),
    );
    expect(indicator.kind, CarbonIconIndicatorKind.incomplete);
    expect(indicator.label, 'Paused');
  });

  testWidgets('only a shell title is set in the mono role', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BackgroundTasksStrip(
          tasks: const [
            _task,
            AgentBackgroundTask(
              taskId: 'task-4',
              kind: 'subagent',
              title: 'Review the auth flow',
              status: 'running',
            ),
          ],
          onStop: (_) {},
        ),
      ),
    );
    await tester.tap(find.text('2 background tasks'));
    await tester.pump();
    expect(_family(tester, 'bun dev'), endsWith('IBM Plex Mono'));
    expect(_family(tester, 'Review the auth flow'), endsWith('IBM Plex Sans'));
  });
}
