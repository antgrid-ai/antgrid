import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/memory.dart';
import 'package:antgrid/providers/memory.dart';
import 'package:antgrid/widgets/memory/memory_detail_pane.dart';
import 'package:antgrid/widgets/memory/memory_markdown.dart';
import 'package:antgrid/widgets/memory/memory_record_details.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/toast_host.dart';

const _target = MemoryTarget.machine();

Map<String, dynamic> _record({
  String id = 'mem_7f3a91c2',
  String content = 'Delete app/build/windows after a failed CMake configure.',
  String? title,
  String? description,
  String memoryType = 'observation',
  String scope = 'project',
  String applicability = 'Windows desktop builds',
  List<String> evidence = const ['app/windows/CMakeLists.txt'],
  String actor = 'agent',
  String lifecycle = 'active',
  String? supersededBy,
  String? taskId,
  String? checkoutId,
  int? createdAt,
}) => {
  'id': id,
  'content': content,
  'title': ?title,
  'description': ?description,
  'memory_type': memoryType,
  'scope': scope,
  'project_id': 'antgrid',
  'applicability': applicability,
  'evidence': evidence,
  'source': {'actor': actor, 'agent_id': 'codex'},
  'lifecycle': lifecycle,
  'created_at': createdAt ?? DateTime.now().millisecondsSinceEpoch,
  'updated_at': createdAt ?? DateTime.now().millisecondsSinceEpoch,
  'task_id': ?taskId,
  'checkout_id': ?checkoutId,
  'superseded_by': ?supersededBy,
};

Map<String, dynamic> _status(String search) => {
  'available': true,
  'enabled': true,
  'paused': false,
  'project_paused': false,
  'search_status': search,
  'recovery_status': 'ready',
  'pending_operations': 0,
};

class _Harness {
  final calls = <Map<String, dynamic>>[];
  final saved = <String>[];
  var forgotten = 0;
  Object? forgetError;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(useInMemoryPrefs);

  Future<_Harness> pumpPane(
    WidgetTester tester, {
    Map<String, dynamic>? record,
    List<Map<String, dynamic>> earlier = const [],
    bool earlierHasMore = false,
    String search = 'ready',
    Size size = const Size(1280, 820),
    bool compact = false,
    bool page = false,
    double keyboard = 0,
    Object? forgetError,
    bool projectRemoved = false,
  }) async {
    final h = _Harness()..forgetError = forgetError;
    final rec = record ?? _record();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewInsets();
    });
    Future<Map<String, dynamic>> request(Map<String, dynamic> r) async {
      h.calls.add(r);
      switch (r['op']) {
        case 'status':
          return _status(search);
        case 'projects':
          return {
            'projects': [
              {
                'project_id': 'antgrid',
                'label': 'antgrid',
                'memories': 1,
                'cataloged': !projectRemoved,
              },
            ],
            'memories': 1,
            'earlier_versions': earlier.length,
          };
        case 'get':
          return {
            'record': rec,
            'earlier': earlier,
            'earlier_has_more': earlierHasMore,
          };
        case 'save':
          return {'id': 'mem_new'};
        case 'forget':
          if (h.forgetError != null) throw h.forgetError!;
          return {};
      }
      return {};
    }

    final Widget body = page
        ? MemoryRecordDetails(target: _target, id: rec['id'] as String)
        : Scaffold(
            body: _host(
              compact: compact,
              child: MemoryDetailPane(
                target: _target,
                id: rec['id'] as String,
                compact: compact,
                onSaved: h.saved.add,
                onForgotten: () => h.forgotten++,
              ),
            ),
          );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [memoryRequestProvider(_target).overrideWithValue(request)],
        child: MaterialApp(
          theme: buildAbTheme(),
          builder: appToastHostBuilder,
          home: body,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return h;
  }

  Finder button(String label) => find.widgetWithText(CarbonButton, label);
  VoidCallback? tapOf(WidgetTester tester, String label) =>
      tester.widget<CarbonButton>(button(label)).onPressed;

  Finder remove(String source) => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.semanticLabel == 'Remove $source',
  );

  Future<void> tapButton(WidgetTester tester, String label) async {
    await tester.ensureVisible(button(label));
    await tester.tap(button(label));
    await tester.pumpAndSettle();
  }

  bool focusIsInside(Finder container) {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return find
        .descendant(
          of: container,
          matching: find.byElementPredicate((e) => e == context),
        )
        .evaluate()
        .isNotEmpty;
  }

  Future<void> pressEsc(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  }

  testWidgets('selecting the content opens the Carbon menu, not the platform '
      'toolbar', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pumpPane(tester);
      final content = find.text(
        'Delete app/build/windows after a failed CMake configure.',
      );

      await tester.longPress(content);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(platformSelectionToolbars(), isEmpty);
      expect(find.text('Copy'), findsOneWidget);
      expect(selectionStyleViolations(tester), isEmpty);
      expect(content, findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('one meta line under the title carries kind, scope, project, '
      'agent and age', (tester) async {
    await pumpPane(tester, record: _record(title: 'Windows rebuild'));
    final meta = find.textContaining(
      'Observation · Project memory · antgrid · ',
    );
    expect(meta, findsOneWidget);
    expect(
      tester.widget<Text>(meta).data,
      matches(RegExp(r'· now$')),
    );
    expect(find.text('Project memory'), findsNothing);
    expect(find.text('Replaced by a newer version'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Windows rebuild')).dy,
      lessThan(tester.getTopLeft(meta).dy),
    );
  });

  testWidgets('a removed project is named in the meta line', (tester) async {
    await pumpPane(tester, projectRemoved: true);
    expect(
      find.textContaining('Observation · Project memory · antgrid (removed) · '),
      findsOneWidget,
    );
  });

  testWidgets('title, meta line, lead and body share one selection area', (
    tester,
  ) async {
    await pumpPane(
      tester,
      record: _record(title: 'Windows rebuild', description: 'Why this.'),
    );
    final parts = [
      find.text('Windows rebuild'),
      find.textContaining('Observation · Project memory · antgrid · '),
      find.text('Why this.'),
      find.textContaining('Delete app/build/windows', findRichText: true),
    ];
    final nearest = {
      for (final part in parts)
        tester.widget<SelectionArea>(
          find
              .ancestor(of: part.first, matching: find.byType(SelectionArea))
              .first,
        ),
    };
    expect(nearest, hasLength(1));
    expect(find.byWidget(nearest.single), findsOneWidget);
  });

  testWidgets('the lead sits a step above the body, whose inline code is '
      'body-sized', (tester) async {
    await pumpPane(
      tester,
      record: _record(
        title: 'Windows rebuild',
        description: 'Why this matters.',
        content: 'Run `flutter clean` first.',
      ),
    );
    final t = CarbonTheme.of(tester.element(find.text('Why this matters.')));
    final title = _paragraphStyle(tester, find.text('Windows rebuild'));
    final lead = _paragraphStyle(tester, find.text('Why this matters.'));
    final body = _runs(tester, _body());
    final prose = body.firstWhere((r) => r.text.startsWith('Run')).style;
    final code = body.firstWhere((r) => r.text == 'flutter clean').style;

    expect(prose.fontSize, t.typography.body.fontSize);
    expect(lead.fontSize, greaterThan(prose.fontSize!));
    expect(lead.fontWeight, FontWeight.w400);
    expect(lead.color, t.colors.textSecondary);
    expect(title.fontSize, greaterThan(lead.fontSize!));

    expect(code.fontSize, prose.fontSize);
    expect(code.fontFamily, contains('Mono'));
    expect(code.backgroundColor, isNotNull);
    expect(code.backgroundColor, isNot(prose.backgroundColor));
  }, variant: _densities);

  testWidgets('the divider under the lead has equal space either side', (
    tester,
  ) async {
    await pumpPane(
      tester,
      record: _record(title: 'T', description: 'Why this matters.'),
    );
    final lead = tester.getRect(find.text('Why this matters.'));
    final rule = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('memory-lead-divider')),
        matching: find.byType(ColoredBox),
      ),
    );
    final firstBlock = tester.getRect(_body().first);
    expect(rule.height, CarbonBorders.hairline);
    expect(rule.top - lead.bottom, moreOrLessEquals(CarbonSpacing.spacing06));
    expect(
      firstBlock.top - rule.bottom,
      moreOrLessEquals(CarbonSpacing.spacing06),
    );
  }, variant: _densities);

  testWidgets('a body heading stays under the pane title', (tester) async {
    await pumpPane(
      tester,
      record: _record(
        title: 'Windows rebuild',
        content: '# Big\n\nText.\n\n## Smaller\n\n### Least',
      ),
    );
    final title = _paragraphStyle(tester, find.text('Windows rebuild'));
    final body = _runs(tester, _body());
    for (final heading in ['Big', 'Smaller', 'Least']) {
      expect(
        body.firstWhere((r) => r.text == heading).style.fontSize,
        lessThan(title.fontSize!),
        reason: heading,
      );
    }
  }, variant: _densities);

  testWidgets('single newlines in the body stay line breaks', (tester) async {
    await pumpPane(tester, record: _record(content: 'first line\nsecond line'));
    expect(
      find.textContaining('first line\nsecond line', findRichText: true),
      findsWidgets,
    );
  });

  testWidgets('a long fence and a table lay out on the Carbon table', (
    tester,
  ) async {
    final fence = [
      '```',
      for (var i = 0; i < 30; i++) 'line $i ${'x' * 240}',
      '```',
    ].join('\n');
    const table =
        '| Name | Value |\n| --- | :---: |\n| alpha | 1 |\n| beta | 2 |';
    await pumpPane(
      tester,
      record: _record(content: 'Intro.\n\n$fence\n\n$table'),
    );
    expect(tester.takeException(), isNull);
    final t = CarbonTheme.of(tester.element(find.byType(MemoryMarkdown)));
    final grid = tester.widget<Table>(
      find.descendant(
        of: find.byType(MemoryMarkdown),
        matching: find.byType(Table),
      ),
    );
    expect(grid.border!.top.color, t.colors.borderSubtle01);
    expect(grid.border!.top.color, isNot(t.colors.textPrimary));
    expect(
      grid.children.first.decoration,
      BoxDecoration(color: t.colors.layerAccent01),
    );
  });

  testWidgets('an earlier version reads at helper size in textSecondary', (
    tester,
  ) async {
    await pumpPane(
      tester,
      record: _record(title: 'Now'),
      earlier: [
        _record(
          id: 'e1',
          title: 'Old',
          content: 'Older `code` body.\n\n# Old heading',
        ),
      ],
    );
    await tester.tap(find.text('1 earlier version'));
    await tester.pumpAndSettle();
    final t = CarbonTheme.of(tester.element(find.text('Old')));
    final title = _paragraphStyle(tester, find.text('Old'));
    final body = _runs(
      tester,
      find.descendant(
        of: find.byWidgetPredicate((w) => w is MemoryMarkdown && w.compact),
        matching: find.byType(RichText),
      ),
    );
    final prose = body.firstWhere((r) => r.text.startsWith('Older')).style;
    expect(prose.fontSize, t.typography.helper.fontSize);
    expect(prose.color, t.colors.textSecondary);
    expect(
      body.firstWhere((r) => r.text == 'code').style.fontSize,
      t.typography.helper.fontSize,
    );
    expect(
      body.firstWhere((r) => r.text == 'Old heading').style.fontSize,
      lessThanOrEqualTo(title.fontSize!),
    );
  }, variant: _densities);

  testWidgets('a refused link names the memory, not the terminal', (
    tester,
  ) async {
    await pumpPane(
      tester,
      record: _record(content: 'See [notes](file:///tmp/notes.md).'),
    );
    final link = _spans(tester, _body()).firstWhere(
      (s) => s.text == 'notes' && s.recognizer != null,
    );
    (link.recognizer! as TapGestureRecognizer).onTap!();
    await tester.pump();
    expect(
      find.text('Only http and https links open from a memory.'),
      findsOneWidget,
    );
    expect(find.textContaining('from the terminal'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('a web image in a memory is never fetched', (tester) async {
    await pumpPane(
      tester,
      record: _record(content: 'See ![beacon](https://example.com/p.png).'),
    );
    expect(
      find.descendant(
        of: find.byType(MemoryMarkdown),
        matching: find.byType(Image),
      ),
      findsNothing,
    );
  });

  testWidgets('only the current version gets the lead divider', (
    tester,
  ) async {
    await pumpPane(
      tester,
      record: _record(title: 'T', description: 'Now.'),
      earlier: [_record(id: 'e1', title: 'Old', description: 'Before.')],
    );
    await tester.tap(find.text('1 earlier version'));
    await tester.pumpAndSettle();
    expect(find.text('Before.'), findsOneWidget);
    expect(find.byKey(const ValueKey('memory-lead-divider')), findsOneWidget);
  });

  testWidgets('no summary, no lead and no divider', (tester) async {
    await pumpPane(tester, record: _record(title: 'T'));
    expect(find.byKey(const ValueKey('memory-lead-divider')), findsNothing);
  });

  testWidgets('the body renders markdown without raw backticks', (
    tester,
  ) async {
    await pumpPane(
      tester,
      record: _record(content: 'Run `flutter clean` first.\n\n- one\n- two'),
    );
    expect(
      find.textContaining('flutter clean', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('`', findRichText: true), findsNothing);
    expect(find.text('one', findRichText: true), findsOneWidget);
  });

  testWidgets('the body stays selectable', (tester) async {
    await pumpPane(tester);
    expect(find.byType(SelectionArea), findsWidgets);
  });

  testWidgets('a replaced memory carries the filled lifecycle tag', (
    tester,
  ) async {
    await pumpPane(
      tester,
      record: _record(lifecycle: 'superseded', supersededBy: 'mem_newer'),
    );
    expect(find.text('Replaced by a newer version'), findsOneWidget);
    expect(button('Edit'), findsNothing);
  });

  testWidgets('applies-when falls back by scope', (tester) async {
    await pumpPane(tester, record: _record(applicability: ''));
    expect(
      find.text('Not stated. Agents treat it as a general note for antgrid.'),
      findsOneWidget,
    );
  });

  testWidgets('applies-when for a session memory names the session', (
    tester,
  ) async {
    await pumpPane(
      tester,
      record: _record(
        applicability: '  ',
        scope: 'task',
        memoryType: 'task_state',
        taskId: 'abcd1234efgh',
      ),
    );
    expect(find.text('Only inside session abcd1234.'), findsOneWidget);
    expect(
      find.textContaining('Session progress · Session abcd1234 only'),
      findsOneWidget,
    );
  });

  testWidgets('an uncited memory says so', (tester) async {
    await pumpPane(tester, record: _record(evidence: const []));
    expect(find.text("The agent didn't cite any files."), findsOneWidget);
  });

  testWidgets('a memory saved from the app names you in the meta line', (
    tester,
  ) async {
    await pumpPane(tester, record: _record(actor: 'app'));
    expect(
      find.text('Observation · Project memory · antgrid · you · now'),
      findsOneWidget,
    );
  });

  testWidgets('earlier versions are listed under their disclosure', (
    tester,
  ) async {
    await pumpPane(
      tester,
      earlier: [
        _record(id: 'e1', content: 'Older text one'),
        _record(id: 'e2', content: 'Older text two'),
      ],
    );
    expect(find.text('2 earlier versions'), findsOneWidget);
    expect(find.text('Older text one'), findsNothing);
    await tester.tap(find.text('2 earlier versions'));
    await tester.pumpAndSettle();
    expect(find.text('Older text one'), findsOneWidget);
    expect(find.text('Older text two'), findsOneWidget);
  });

  testWidgets('no disclosure when there are no earlier versions', (
    tester,
  ) async {
    await pumpPane(tester);
    expect(find.textContaining('earlier version'), findsNothing);
  });

  testWidgets('technical details list the ids', (tester) async {
    await pumpPane(tester, record: _record(actor: 'app'));
    expect(find.text('Memory id'), findsNothing);
    await tester.tap(find.text('Technical details'));
    await tester.pumpAndSettle();
    for (final label in [
      'Memory id',
      'Project id',
      'Session',
      'Checkout',
      'Saved by',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('mem_7f3a91c2'), findsOneWidget);
    expect(find.text('antgrid'), findsWidgets);
    expect(find.text('Any session'), findsOneWidget);
    expect(find.text('Any checkout'), findsOneWidget);
    expect(find.text('you (app)'), findsOneWidget);
  });

  testWidgets('Keep it closes the forget confirm without sending anything', (
    tester,
  ) async {
    final h = await pumpPane(tester);
    await tapButton(tester, 'Forget');
    expect(find.text('Forget this memory?'), findsOneWidget);
    await tapButton(tester, 'Keep it');
    expect(find.text('Forget this memory?'), findsNothing);
    expect(h.calls.where((c) => c['op'] == 'forget'), isEmpty);
    expect(h.forgotten, 0);
  });

  testWidgets('confirming forget sends it, toasts and reports', (tester) async {
    final h = await pumpPane(tester);
    await tapButton(tester, 'Forget');
    await tapButton(tester, 'Forget');
    expect(h.calls.where((c) => c['op'] == 'forget'), [
      {'op': 'forget', 'id': 'mem_7f3a91c2'},
    ]);
    expect(find.text('Memory forgotten'), findsOneWidget);
    expect(h.forgotten, 1);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a failed forget stays open with a banner', (tester) async {
    final h = await pumpPane(
      tester,
      forgetError: const MemoryException('BUSY', 'x'),
    );
    await tapButton(tester, 'Forget');
    await tapButton(tester, 'Forget');
    expect(find.text('Memory is busy. Try again in a moment.'), findsOneWidget);
    expect(find.text('Forget this memory?'), findsOneWidget);
    expect(h.forgotten, 0);
  });

  testWidgets('a forget whose cleanup failed still counts as forgotten', (
    tester,
  ) async {
    final h = await pumpPane(
      tester,
      forgetError: const MemoryException('CLEANUP_FAILED', 'x'),
    );
    await tapButton(tester, 'Forget');
    await tapButton(tester, 'Forget');
    expect(h.forgotten, 1);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('Esc after Forget closes the confirm and refocuses Forget', (
    tester,
  ) async {
    await pumpPane(tester);
    await tester.tap(button('Forget'));
    await tester.pumpAndSettle();
    expect(find.text('Forget this memory?'), findsOneWidget);
    expect(focusIsInside(button('Keep it')), isTrue);
    await pressEsc(tester);
    expect(find.text('Forget this memory?'), findsNothing);
    expect(focusIsInside(button('Forget')), isTrue);
  });

  testWidgets('a replaced memory warns the whole chain goes', (tester) async {
    await pumpPane(
      tester,
      record: _record(lifecycle: 'superseded', supersededBy: 'mem_newer'),
    );
    await tapButton(tester, 'Forget');
    expect(
      find.text(
        "Agents won't recall it again, and every other version of it, including the current one, is deleted too. Your files and conversations aren't touched.",
      ),
      findsOneWidget,
    );
  });

  testWidgets('a current memory warns its earlier versions go', (tester) async {
    await pumpPane(tester);
    await tapButton(tester, 'Forget');
    expect(
      find.text(
        "Agents won't recall it again, and its earlier versions are deleted too. Your files and conversations aren't touched.",
      ),
      findsOneWidget,
    );
  });

  testWidgets('Esc after Edit leaves edit mode and refocuses Edit', (
    tester,
  ) async {
    await pumpPane(tester);
    await tester.tap(button('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Save changes'), findsOneWidget);
    await pressEsc(tester);
    expect(find.text('Save changes'), findsNothing);
    expect(button('Edit'), findsOneWidget);
    expect(focusIsInside(button('Edit')), isTrue);
  });

  testWidgets('Cancel leaves edit mode without a request', (tester) async {
    final h = await pumpPane(tester);
    await tapButton(tester, 'Edit');
    await tapButton(tester, 'Cancel');
    expect(find.text('Save changes'), findsNothing);
    expect(h.calls.where((c) => c['op'] == 'save'), isEmpty);
  });

  testWidgets('the meta line stays visible in edit mode', (tester) async {
    await pumpPane(tester);
    await tapButton(tester, 'Edit');
    expect(
      find.textContaining('Observation · Project memory · antgrid'),
      findsOneWidget,
    );
  });

  testWidgets('Edit is disabled until search is ready', (tester) async {
    await pumpPane(tester, search: 'rebuilding');
    expect(tapOf(tester, 'Edit'), isNull);
    await tester.tap(button('Edit'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Save changes'), findsNothing);
  });

  testWidgets('eight sources disable Add; removing one re-enables it', (
    tester,
  ) async {
    final sources = [for (var i = 0; i < 8; i++) 'docs/page$i.md'];
    await pumpPane(tester, record: _record(evidence: sources));
    await tapButton(tester, 'Edit');
    expect(
      find.text('That’s the limit of 8 sources. Remove one to add another.'),
      findsOneWidget,
    );
    expect(tapOf(tester, 'Add'), isNull);
    await tester.ensureVisible(remove('docs/page3.md'));
    await tester.tap(remove('docs/page3.md'));
    await tester.pumpAndSettle();
    expect(
      find.text('Files or doc sections that back this memory up.'),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const Key('memory-edit-source')),
      'docs/new.md',
    );
    await tester.pumpAndSettle();
    expect(tapOf(tester, 'Add'), isNotNull);
    await tapButton(tester, 'Add');
    expect(remove('docs/new.md'), findsOneWidget);
    expect(tapOf(tester, 'Add'), isNull);
  });

  testWidgets('Save sends the correction, toasts and reports the new id', (
    tester,
  ) async {
    final h = await pumpPane(
      tester,
      record: _record(
        scope: 'task',
        memoryType: 'task_state',
        taskId: 'abcd1234efgh',
        checkoutId: 'checkout-1',
      ),
    );
    await tapButton(tester, 'Edit');
    expect(tapOf(tester, 'Save changes'), isNull);
    await tester.enterText(
      find.byKey(const Key('memory-edit-content')),
      'Fixed text',
    );
    await tester.pumpAndSettle();
    await tapButton(tester, 'Save changes');
    final save = h.calls.singleWhere((c) => c['op'] == 'save');
    expect(save['operation_key'], isA<String>());
    final body = save['save'] as Map;
    expect(body['content'], 'Fixed text');
    expect(body['scope'], 'task');
    expect(body['restrict_to_checkout'], true);
    expect(body['supersedes'], 'mem_7f3a91c2');
    expect(body.containsKey('task_id'), false);
    expect(find.text('Changes saved'), findsOneWidget);
    expect(h.saved, ['mem_new']);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('compact edit bar offers Save changes and Cancel only', (
    tester,
  ) async {
    await pumpPane(tester, compact: true, size: const Size(390, 844));
    expect(button('Edit'), findsOneWidget);
    expect(button('Forget'), findsOneWidget);
    await tapButton(tester, 'Edit');
    expect(button('Save changes'), findsOneWidget);
    expect(button('Cancel'), findsOneWidget);
    expect(button('Forget'), findsNothing);
    expect(button('Edit'), findsNothing);
  });

  testWidgets('compact forget confirm puts Keep it in the bar', (tester) async {
    await pumpPane(tester, compact: true, size: const Size(390, 844));
    await tapButton(tester, 'Forget');
    expect(find.text('Forget this memory?'), findsOneWidget);
    expect(button('Keep it'), findsOneWidget);
    expect(button('Edit'), findsNothing);
    await tapButton(tester, 'Keep it');
    expect(button('Edit'), findsOneWidget);
  });

  group('layout', () {
    final long = List.filled(
      60,
      'A very long sentence about builds.',
    ).join(' ');
    final earlier = [
      for (var i = 0; i < 20; i++) _record(id: 'e$i', content: '$long $i'),
    ];

    Future<void> expandAll(WidgetTester tester) async {
      await tester.ensureVisible(find.textContaining('20 earlier versions'));
      await tester.tap(find.textContaining('20 earlier versions'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Technical details'));
      await tester.tap(find.text('Technical details'));
      await tester.pumpAndSettle();
    }

    testWidgets('wide, long memory with everything expanded', (tester) async {
      await pumpPane(
        tester,
        record: _record(
          content: long,
          evidence: [for (var i = 0; i < 8; i++) 'docs/long/path/page$i.md'],
        ),
        earlier: earlier,
      );
      await expandAll(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('phone page, long memory with everything expanded', (
      tester,
    ) async {
      await pumpPane(
        tester,
        record: _record(
          content: long,
          evidence: [for (var i = 0; i < 8; i++) 'docs/long/path/page$i.md'],
        ),
        earlier: earlier,
        page: true,
        size: const Size(390, 844),
      );
      await expandAll(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('phone page, edit mode with 8 sources and the keyboard up', (
      tester,
    ) async {
      await pumpPane(
        tester,
        record: _record(
          content: long,
          evidence: [for (var i = 0; i < 8; i++) 'docs/long/path/page$i.md'],
        ),
        page: true,
        size: const Size(390, 844),
        keyboard: 300,
      );
      await tapButton(tester, 'Edit');
      expect(remove('docs/long/path/page7.md'), findsOneWidget);
      expect(button('Save changes'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('the record page carries its own Carbon scope and no Ab widget', (
    tester,
  ) async {
    await pumpPane(
      tester,
      page: true,
      size: const Size(390, 844),
      earlier: [_record(id: 'e1', content: 'older')],
    );
    final scopes = find.descendant(
      of: find.byType(MemoryRecordDetails),
      matching: find.byType(AbCarbonScope),
    );
    expect(scopes, findsOneWidget);
    final found = <String>[];
    void visit(Element element) {
      final name = element.widget.runtimeType.toString();
      if (name.startsWith('Ab')) found.add(name);
      element.visitChildren(visit);
    }

    tester.element(scopes).visitChildren(visit);
    expect(found, isEmpty);
  });

  testWidgets('a forgotten memory shows the gone state and reports once', (
    tester,
  ) async {
    var gone = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 820);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          memoryRequestProvider(_target).overrideWithValue((r) async {
            if (r['op'] == 'get') {
              throw const MemoryException('FORGOTTEN', 'gone');
            }
            return r['op'] == 'projects'
                ? {'projects': <Object>[], 'memories': 0, 'earlier_versions': 0}
                : _status('ready');
          }),
        ],
        child: MaterialApp(
          theme: buildAbTheme(),
          builder: appToastHostBuilder,
          home: Scaffold(
            body: AbCarbonScope(
              child: MemoryDetailPane(
                target: _target,
                id: 'x',
                onSaved: (_) {},
                onForgotten: () {},
                onGone: () => gone++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('This memory was forgotten.'), findsOneWidget);
    expect(find.text('Pick another memory from the list.'), findsOneWidget);
    expect(button('Retry'), findsNothing);
    expect(gone, 1);
  });
}

/// Touch density on a phone, compact on a desktop: type sizes differ per
/// density, so a hierarchy check has to hold at both.
final _densities = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.windows,
});

/// The paragraphs of the current version's markdown body.
Finder _body() => find.descendant(
  of: find.byWidgetPredicate((w) => w is MemoryMarkdown && !w.compact),
  matching: find.byType(RichText),
);

TextStyle _paragraphStyle(WidgetTester tester, Finder text) => tester
    .renderObject<RenderParagraph>(
      find.descendant(of: text, matching: find.byType(RichText)),
    )
    .text
    .style!;

/// Every text span painted by [paragraphs], depth first.
List<TextSpan> _spans(WidgetTester tester, Finder paragraphs) {
  final out = <TextSpan>[];
  void visit(InlineSpan span) {
    if (span is! TextSpan) return;
    out.add(span);
    span.children?.forEach(visit);
  }

  for (final paragraph in tester.renderObjectList<RenderParagraph>(
    paragraphs,
  )) {
    visit(paragraph.text);
  }
  return out;
}

/// Every run of text painted by [paragraphs], with the style it paints in:
/// each span's style merged over its parents', as the engine resolves it.
List<({String text, TextStyle style})> _runs(
  WidgetTester tester,
  Finder paragraphs,
) {
  final out = <({String text, TextStyle style})>[];
  void visit(InlineSpan span, TextStyle parent) {
    if (span is! TextSpan) return;
    final style = parent.merge(span.style);
    if (span.text case final text? when text.isNotEmpty) {
      out.add((text: text, style: style));
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, style);
    }
  }

  for (final paragraph in tester.renderObjectList<RenderParagraph>(
    paragraphs,
  )) {
    visit(paragraph.text, const TextStyle());
  }
  return out;
}

/// The wide pane does not scroll itself, so its host does; the compact pane
/// needs a bounded height for its fixed action bar.
Widget _host({required bool compact, required Widget child}) => AbCarbonScope(
  child: compact
      ? child
      : SingleChildScrollView(padding: const EdgeInsets.all(24), child: child),
);
