import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_composer_target.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) =>
    MaterialApp(home: AbCarbonScope(child: Scaffold(body: child)));

LeadTaskModel _task(String id, String title, LeadTaskState state) =>
    LeadTaskModel(
      id: id,
      title: title,
      short: title,
      state: state,
      order: 0,
      firstMessageId: 'm-$id',
    );

void main() {
  test('hash token after whitespace', () {
    expect(leadHashToken('#', 1), (start: 0, query: ''));
    expect(leadHashToken('fix #log', 8), (start: 4, query: 'log'));
    expect(leadHashToken('a #b c', 4), (start: 2, query: 'b'));
  });

  test('no token mid-word', () {
    expect(leadHashToken('a#b', 3), isNull);
    expect(leadHashToken('#a b', 4), isNull);
    expect(leadHashToken('plain', 5), isNull);
    expect(leadHashToken('', 0), isNull);
  });

  test('filter is case-insensitive and excludes finished and draft tasks', () {
    final s = LeadStateModel(
      projectId: 'p',
      at: 0,
      quiet: false,
      tasks: [
        _task('1', 'Fix Login', LeadTaskState.working),
        _task('2', 'fix cache', LeadTaskState.done),
        _task('3', 'Fix docs', LeadTaskState.draft),
        _task('4', 'Fix gone', LeadTaskState.cancelled),
        _task('5', 'FIX queue', LeadTaskState.queued),
        _task('6', 'Other', LeadTaskState.working),
      ],
    );
    expect(leadPickerTasks(s, 'fIx').map((t) => t.id), ['1', '5']);
    expect(leadPickerTasks(s, '').map((t) => t.id), ['1', '5', '6']);
  });

  testWidgets('picker rows read title and state word', (tester) async {
    await tester.pumpWidget(
      _wrap(
        LeadTaskPickerPanel(
          tasks: [_task('1', 'Fix Login', LeadTaskState.needsYou)],
          selectedIndex: 0,
          onPick: (_) {},
        ),
      ),
    );
    expect(find.text('Fix Login · Needs you'), findsOneWidget);
  });

  testWidgets('chip remove button has the aria Remove task', (tester) async {
    var removed = 0;
    await tester.pumpWidget(
      _wrap(LeadTargetChip(title: 'Fix Login', onRemove: () => removed++)),
    );
    expect(find.text('→ Fix Login'), findsOneWidget);
    final button = find.byWidgetPredicate(
      (w) => w is CarbonButton && w.semanticLabel == 'Remove task',
    );
    expect(button, findsOneWidget);
    await tester.tap(button);
    expect(removed, 1);
  });
}
