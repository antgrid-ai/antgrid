import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/agent_work_status.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_attention.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/project_work_status.dart';
import 'package:antgrid/providers/session_attention.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/widgets/needs_you_card.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _entryId = 'uuidA.projRemote';

NeedsYouItem _item({
  AgentWorkStatus status = AgentWorkStatus.attention,
  String id = 's1',
  String name = 'Fix auth bug',
  int lastUsedAt = 0,
}) => NeedsYouItem(
  row: RecentSessionRow(
    session: SessionEntry(
      id: id,
      name: name,
      createdAt: 0,
      lastUsedAt: lastUsedAt,
      archived: false,
      running: true,
    ),
    origin: const RecentOrigin(
      isLocal: false,
      registrationId: _entryId,
      projectId: 'projRemote',
      machineUuid: 'uuidA',
      projectName: 'antgrid',
      deviceName: 'BuildBox',
    ),
  ),
  status: status,
  machineName: 'BuildBox',
  projectName: 'antgrid',
);

class _SeededAttention extends SessionAttentionController {
  _SeededAttention(this.seed);
  final Map<String, SessionAttention> seed;
  @override
  Map<String, SessionAttention> build() => seed;
}

Future<ProviderContainer> _pump(
  WidgetTester tester,
  List<Widget> cards, {
  Map<String, SessionAttention> attention = const {},
  double width = 360,
  bool row = false,
  double textScale = 1,
  CarbonDensity? density,
}) async {
  late ProviderContainer container;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionAttentionProvider.overrideWith(() => _SeededAttention(attention)),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: AbCarbonScope(
          density: density,
          child: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: width,
                    child: row
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [for (final c in cards) Expanded(child: c)],
                          )
                        : cards.single,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

void main() {
  testWidgets('waiting copy and action label', (tester) async {
    await _pump(tester, [NeedsYouCard(item: _item())]);
    expect(find.text('WAITING FOR YOU'), findsOneWidget);
    expect(find.text('Open and respond'), findsOneWidget);
  });

  testWidgets('failed copy and action label', (tester) async {
    await _pump(tester, [
      NeedsYouCard(item: _item(status: AgentWorkStatus.error)),
    ]);
    expect(find.text('FAILED'), findsOneWidget);
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Stopped with an error.'), findsOneWidget);
  });

  testWidgets('detail comes from the advert, else the fallback', (
    tester,
  ) async {
    await _pump(
      tester,
      [NeedsYouCard(item: _item())],
      attention: {
        recentStatusKey(_entryId, 's1'): const SessionAttention(
          message: 'Allow rm -rf build?',
          since: 1000,
        ),
      },
    );
    expect(find.text('Allow rm -rf build?'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await _pump(tester, [NeedsYouCard(item: _item())]);
    expect(find.text('Waiting for your answer.'), findsOneWidget);
  });

  testWidgets('title uses the 16px heading role on compact density', (
    tester,
  ) async {
    await _pump(
      tester,
      [NeedsYouCard(item: _item())],
      density: CarbonDensity.compact,
    );
    final title = tester.widget<Text>(find.text('Fix auth bug'));
    expect(title.style!.fontSize, 16);
  });

  for (final scale in const [1.0, 1.3]) {
  testWidgets('detail clamps to two lines and cards stay one height at '
      'text scale $scale', (tester) async {
    // The test font is wider than the real one, so the action row needs room
    // beyond the default window at the larger scale.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(2600, 900);
    addTearDown(tester.view.reset);
    final longMessage = List.filled(60, 'word').join(' ');
    await _pump(
      tester,
      [
        NeedsYouCard(item: _item(id: 's1')),
        NeedsYouCard(item: _item(id: 's2')),
      ],
      width: 2400,
      row: true,
      textScale: scale,
      attention: {
        recentStatusKey(_entryId, 's1'): const SessionAttention(
          message: 'short',
          since: 1000,
        ),
        recentStatusKey(_entryId, 's2'): SessionAttention(
          message: longMessage,
          since: 1000,
        ),
      },
    );
    final text = tester.widget<Text>(find.text(longMessage));
    expect(text.maxLines, 2);
    final cards = find.byType(NeedsYouCard);
    expect(
      tester.getSize(cards.at(0)).height,
      tester.getSize(cards.at(1)).height,
    );
  });
  }

  testWidgets('footer sets the machine in a second, mono style', (
    tester,
  ) async {
    await _pump(tester, [NeedsYouCard(item: _item())]);
    final footer = tester.widget<RichText>(
      find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == 'antgrid · BuildBox',
      ),
    );
    final spans = <TextSpan>[];
    (footer.text as TextSpan).visitChildren((s) {
      if (s is TextSpan && s.text != null) spans.add(s);
      return true;
    });
    final machine = spans.firstWhere((s) => s.text == 'BuildBox');
    final project = spans.firstWhere((s) => s.text == 'antgrid');
    expect(machine.style?.fontFamily, isNotNull);
    expect(project.style, isNull);
  });

  testWidgets('compact drops the age and detail and fills the width', (
    tester,
  ) async {
    await _pump(tester, [NeedsYouCard(item: _item(), compact: true)]);
    expect(find.text('Waiting for your answer.'), findsNothing);
    expect(find.textContaining('ago'), findsNothing);
    expect(find.byType(CarbonLink), findsNothing);
    final button = find.byType(CarbonButton);
    expect(button, findsOneWidget);
    final card = tester.getSize(find.byType(CarbonLayerSurface)).width;
    expect(
      tester.getSize(button).width,
      card - 2 * CarbonSpacing.spacing05,
    );
  });

  testWidgets('tapping the action opens the session', (tester) async {
    final container = await _pump(tester, [NeedsYouCard(item: _item())]);
    final seen = <String?>[];
    container.listen(pendingActiveSessionIdProvider, (_, next) => seen.add(next));
    await tester.tap(find.text('Open and respond'));
    expect(seen, contains('s1'));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the age uses since and does not double "ago"', (tester) async {
    final since = DateTime.now()
        .subtract(const Duration(minutes: 5))
        .millisecondsSinceEpoch;
    await _pump(
      tester,
      [NeedsYouCard(item: _item())],
      attention: {
        recentStatusKey(_entryId, 's1'): SessionAttention(
          message: null,
          since: since,
        ),
      },
    );
    final ages = find.textContaining('ago');
    expect(ages, findsOneWidget);
    final label = tester.widget<Text>(ages).data!;
    expect(label.contains('ago ago'), isFalse);
    expect(label.startsWith('5'), isTrue);
  });

  testWidgets('the action target is at least 44 on touch', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await _pump(tester, [NeedsYouCard(item: _item())]);
      final link = tester.getSize(find.byType(CarbonLink));
      expect(link.height, greaterThanOrEqualTo(44));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('needsYouStateLine reads for 0, 1 and many', () {
    expect(needsYouStateLine(0), 'Nothing is waiting on you.');
    expect(needsYouStateLine(1), '1 session needs you.');
    expect(needsYouStateLine(3), '3 sessions need you.');
  });

  test('needsYouCardColumns is 1 when narrow and 2 when wide', () {
    expect(needsYouCardColumns(300), 1);
    expect(needsYouCardColumns(680), 2);
  });
}
