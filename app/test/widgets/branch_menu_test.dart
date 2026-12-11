import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/git_branch.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/widgets/new_session/branch_menu.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';

Widget _wrap(Widget child, ProviderContainer container) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: buildAbTheme(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: AbCarbonScope(child: child),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('BranchChip is absent when no target project is selected', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    expect(find.byType(BranchChip), findsOneWidget);
    expect(find.text('Loading branches…'), findsNothing);
  });

  testWidgets('BranchChip shows loaded current branch', (tester) async {
    final container = _repoContainer(branches: ['main', 'dev', 'feature']);
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    await tester.pumpAndSettle();

    expect(find.text('main'), findsOneWidget);
  });

  testWidgets('BranchChip shows Loading branches… until the catalog lands', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        selectedTargetProjectProvider.overrideWith(
          () => ValueController(_project),
        ),
        newSessionBranchCatalogProvider.overrideWith(
          (ref) => Future<GitBranchCatalog?>.delayed(
            const Duration(seconds: 1),
            () => const GitBranchCatalog(
              isRepository: true,
              current: 'main',
              branches: ['main'],
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    await tester.pump();

    expect(find.text('Loading branches…'), findsOneWidget);
    // A pending timer schedules no frame, so settling alone never advances it.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('main'), findsOneWidget);
  });

  testWidgets('BranchChip shows No Git repository for non-repo folder', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        selectedTargetProjectProvider.overrideWith(
          () => ValueController(_project),
        ),
        newSessionBranchCatalogProvider.overrideWith(
          (ref) async => const GitBranchCatalog(
            isRepository: false,
            current: null,
            branches: [],
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    await tester.pumpAndSettle();

    expect(find.text('No Git repository'), findsOneWidget);
    await tester.tap(find.byType(BranchChip));
    await tester.pumpAndSettle();
    expect(find.text('Filter branches'), findsNothing);
  });

  testWidgets('BranchChip says Detached HEAD when no branch is checked out', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        selectedTargetProjectProvider.overrideWith(
          () => ValueController(_project),
        ),
        newSessionBranchCatalogProvider.overrideWith(
          (ref) async => const GitBranchCatalog(
            isRepository: true,
            current: null,
            branches: ['main'],
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    await tester.pumpAndSettle();

    expect(find.text('Detached HEAD'), findsOneWidget);
  });

  testWidgets('BranchChip shows Branches unavailable when the read fails', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        selectedTargetProjectProvider.overrideWith(
          () => ValueController(_project),
        ),
        newSessionBranchCatalogProvider.overrideWith(
          (ref) => Future<GitBranchCatalog?>.error(StateError('offline')),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    await tester.pumpAndSettle();

    expect(find.text('Branches unavailable'), findsOneWidget);
  });

  testWidgets(
    'the list filters branches case-insensitively and writes the selection',
    (tester) async {
      final container = _repoContainer(
        branches: ['main', 'dev-feature', 'Alpha-Fix'],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrap(const BranchChip(), container));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(BranchChip));
      await tester.pumpAndSettle();

      // The trigger already reads "main", so the list row makes two.
      expect(find.text('main'), findsNWidgets(2));
      expect(find.text('dev-feature'), findsOneWidget);
      expect(find.text('Alpha-Fix'), findsOneWidget);
      expect(find.text('Current'), findsOneWidget);
      expect(find.text('Filter branches'), findsWidgets);

      await tester.enterText(find.byType(EditableText), 'alpha');
      await tester.pumpAndSettle();

      expect(find.text('Alpha-Fix'), findsOneWidget);
      expect(find.text('dev-feature'), findsNothing);

      await tester.tap(find.text('Alpha-Fix'));
      await tester.pumpAndSettle();

      final selection = container.read(newSessionBranchSelectionProvider);
      expect(selection?.targetId, 'p1');
      expect(selection?.branch, 'Alpha-Fix');
    },
  );

  testWidgets('a filter with no match says so', (tester) async {
    final container = _repoContainer(branches: ['main', 'dev']);
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BranchChip));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText), 'zzz');
    await tester.pumpAndSettle();

    expect(find.text('No matching branches'), findsOneWidget);
  });

  testWidgets('an isolated session shows the bare branch and names the base '
      'in its semantics and list', (tester) async {
    final handle = tester.ensureSemantics();
    final container = _repoContainer(
      branches: ['main', 'dev'],
      isolated: true,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    await tester.pumpAndSettle();

    expect(find.text('main'), findsOneWidget);
    expect(find.textContaining('Base:'), findsNothing);
    expect(find.bySemanticsLabel('Base branch: main'), findsOneWidget);

    await tester.tap(find.byType(BranchChip));
    await tester.pumpAndSettle();

    expect(find.text('Base branch'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a session on the main checkout names the field Branch', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final container = _repoContainer(branches: ['main', 'dev']);
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrap(const BranchChip(), container));
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Branch: main'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a frozen context row does not open the list', (tester) async {
    final container = _repoContainer(branches: ['main', 'dev']);
    addTearDown(container.dispose);

    await tester.pumpWidget(
      _wrap(const BranchChip(enabled: false), container),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(BranchChip));
    await tester.pumpAndSettle();

    expect(find.text('dev'), findsNothing);
  });
}

const _project = PickerProject(
  id: 'p1',
  name: 'Project 1',
  detail: '/path/p1',
  isLocal: true,
);

ProviderContainer _repoContainer({
  required List<String> branches,
  bool isolated = false,
}) {
  return ProviderContainer(
    overrides: [
      selectedTargetProjectProvider.overrideWith(
        () => ValueController(_project),
      ),
      newSessionBranchCatalogProvider.overrideWith(
        (ref) async => GitBranchCatalog(
          isRepository: true,
          current: 'main',
          branches: branches,
        ),
      ),
      if (isolated)
        newSessionIsolatedProvider.overrideWith(() => ValueController(true)),
    ],
  );
}
