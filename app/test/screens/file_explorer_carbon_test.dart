import 'package:antgrid/models/file_tree_models.dart';
import 'package:antgrid/models/search_models.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/screens/file_explorer_screen.dart';
import 'package:antgrid/services/file_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';


import '../helpers/carbon_guard.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

const _tree = FileNode(
  name: 'project',
  path: 'project',
  type: FileNodeType.directory,
  children: [
    FileNode(name: 'src', path: 'project/src', type: FileNodeType.directory),
    FileNode(
      name: 'README.md',
      path: 'project/README.md',
      type: FileNodeType.file,
      extension: 'md',
    ),
  ],
);

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == label,
  description: 'CarbonButton "$label"',
);

Future<Widget> _host(
  AsyncValue<FileTreeState> state, {
  double width = 900,
  Brightness brightness = Brightness.light,
  FakeAgentTransport? transport,
  SearchState? searchState,
}) async {
  useInMemoryPrefs();
  transport ??= FakeAgentTransport();
  final fake = transport;
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'test',
    transport: fake,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => fake.dispose(),
  );
  return ProviderScope(
    overrides: [
      selectedRegistrationIdProvider.overrideWithValue('test'),
      // Off screen the explorer mutes its subtree's TickerMode, which also
      // pauses Riverpod listeners below it: the search panel would never see
      // its state arrive.
      visibleWorkspaceViewProvider.overrideWith(
        () => ValueController(WorkspaceView.files),
      ),
      projectSessionProvider('test').overrideWith((ref) => session),
      fileTreeStateProvider.overrideWith(
        (ref) => switch (state) {
          AsyncError(:final error, :final stackTrace) => Stream.error(
            error,
            stackTrace,
          ),
          _ => Stream.value(state.value ?? const FileTreeState()),
        },
      ),
      fileServiceProvider.overrideWithValue(session.fileService),
      if (searchState != null)
        searchStateProvider.overrideWith((ref) => Stream.value(searchState)),
    ],
    child: MaterialApp(
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      themeAnimationDuration: Duration.zero,
      theme: ThemeData(brightness: Brightness.light),
      darkTheme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        body: SizedBox(width: width, child: const FileExplorerScreen()),
      ),
    ),
  );
}

void main() {
  for (final brightness in Brightness.values) {
    for (final touch in [false, true]) {
      final name = '${brightness.name} ${touch ? 'touch' : 'desktop'}';

      testWidgets('loaded tree has no Ab widget ($name)', (tester) async {
        debugDefaultTargetPlatformOverride = touch
            ? TargetPlatform.android
            : TargetPlatform.windows;
        await tester.pumpWidget(
          await _host(
            const AsyncData(FileTreeState(root: _tree)),
            brightness: brightness,
          ),
        );
        await tester.pump();

        expect(find.text('README.md'), findsOneWidget);
        expect(abWidgetsInScope(tester), isEmpty);
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }

  testWidgets('compact width has no Ab widget', (tester) async {
    await tester.pumpWidget(
      await _host(const AsyncData(FileTreeState(root: _tree)), width: 360),
    );
    await tester.pump();

    expect(find.text('src'), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('a tree still loading has no Ab widget', (tester) async {
    await tester.pumpWidget(await _host(const AsyncData(FileTreeState())));
    await tester.pump();

    expect(find.byType(CarbonLoading), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('error state has no Ab widget', (tester) async {
    await tester.pumpWidget(await _host(AsyncError('boom', StackTrace.empty)));
    await tester.pump();

    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('loading state has no Ab widget', (tester) async {
    await tester.pumpWidget(await _host(const AsyncLoading()));

    expect(find.byType(CarbonLoading), findsOneWidget);
    // Carbon's loading does not centre itself; the panel must.
    // Measured against the host, not the screen: unfixed, the screen shrinks
    // to the spinner and is trivially centred on it.
    final panel = tester.getRect(find.byType(Scaffold));
    final spinner = tester.getRect(find.byType(CarbonLoading));
    expect((spinner.center.dx - panel.center.dx).abs(), lessThan(1));
    expect((spinner.center.dy - panel.center.dy).abs(), lessThan(48));
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('filter text typed in the field leaves no Ab widget', (
    tester,
  ) async {
    final t = FakeAgentTransport();
    await tester.pumpWidget(
      await _host(const AsyncData(FileTreeState(root: _tree)), transport: t),
    );
    await tester.pump();

    await tester.enterText(find.byType(EditableText).first, 'read');
    await tester.pump(FileService.findDebounce + const Duration(milliseconds: 20));
    final sent = t.sent.lastWhere((m) => m['type'] == 'file:find');
    t.emit('file:find-result', {
      'projectId': 'test',
      'requestId': sent['requestId'],
      'entries': const [],
      'truncated': false,
      'engine': 'git-ls-files',
    });
    await tester.pumpAndSettle();

    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('the open search panel leaves no Ab widget', (tester) async {
    await tester.pumpWidget(
      await _host(const AsyncData(FileTreeState(root: _tree))),
    );
    await tester.pump();

    await tester.tap(_button('Search in files'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(_button('Case sensitive'), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('the copy-path menu leaves no Ab widget', (tester) async {
    await tester.pumpWidget(
      await _host(const AsyncData(FileTreeState(root: _tree))),
    );
    await tester.pump();

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('README.md')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Copy path'), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  for (final (matches, files, label) in [
    (1, 1, '1 match in 1 file'),
    (3, 1, '3 matches in 1 file'),
    (5, 2, '5 matches in 2 files'),
  ]) {
    testWidgets('the content-search count reads "$label"', (tester) async {
      await tester.pumpWidget(
        await _host(
          const AsyncData(FileTreeState(root: _tree)),
          searchState: SearchState(
            query: 'needle',
            totalMatches: matches,
            totalFiles: files,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(_button('Search in files'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      expect(find.text(label), findsOneWidget);
    });
  }

  /// Every hairline rule on screen, with its rendered size.
  List<Size> rules(WidgetTester tester) => [
    for (final element in find
        .byWidgetPredicate(
          (w) =>
              w is SizedBox &&
              w.child is ColoredBox &&
              (w.width == CarbonBorders.hairline ||
                  w.height == CarbonBorders.hairline),
        )
        .evaluate())
      (element.renderObject! as RenderBox).size,
  ];

  void expectRulesSpan(WidgetTester tester, int count) {
    final sizes = rules(tester);
    expect(sizes, hasLength(count));
    for (final size in sizes) {
      expect(size.longestSide, greaterThan(CarbonBorders.hairline), reason: '$size');
    }
  }

  testWidgets('the tree, its toolbar and the viewer are ruled apart', (
    tester,
  ) async {
    await tester.pumpWidget(
      await _host(const AsyncData(FileTreeState(root: _tree))),
    );
    await tester.pump();

    expectRulesSpan(tester, 2);
    // The subtle rule, as Git's and Memory's splits use: strong reads as a
    // heavy line between two panes on the same fill.
    final finder = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is SizedBox && w.width == CarbonBorders.hairline,
      ),
      matching: find.byType(ColoredBox),
    );
    final at = tester.element(finder);
    expect(
      tester.widget<ColoredBox>(finder).color,
      CarbonTheme.of(at).borderSubtle(CarbonLayer.of(at)),
    );
  });

  testWidgets('the search panel is ruled off from its results', (
    tester,
  ) async {
    await tester.pumpWidget(
      await _host(
        const AsyncData(FileTreeState(root: _tree)),
        searchState: const SearchState(query: 'needle'),
      ),
    );
    await tester.pump();

    await tester.tap(_button('Search in files'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expectRulesSpan(tester, 3);
  });

  Future<void> openSearch(WidgetTester tester, SearchState state) async {
    await tester.pumpWidget(
      await _host(
        const AsyncData(FileTreeState(root: _tree)),
        searchState: state,
      ),
    );
    await tester.pump();
    await tester.tap(_button('Search in files'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  testWidgets('a failed search says so with Retry, not "no results"', (
    tester,
  ) async {
    await openSearch(
      tester,
      const SearchState(query: 'needle', error: 'Search timed out.'),
    );
    expect(find.text("Couldn't finish the search"), findsOneWidget);
    expect(find.text('Search timed out.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.byType(CarbonTag), findsNothing);
  });

  testWidgets('a search waiting for the machine is not a failure', (
    tester,
  ) async {
    await openSearch(
      tester,
      const SearchState(
        query: 'needle',
        error: 'Not connected',
        awaitingUp: true,
      ),
    );
    expect(find.text('Waiting for the machine'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });
}
