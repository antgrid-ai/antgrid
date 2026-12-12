import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:antgrid/providers/relay_connection.dart';

import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/models/file_tree_models.dart';
import 'package:antgrid/models/command_models.dart';
import 'package:antgrid/models/preview_models.dart';
import 'package:antgrid/models/preferences_models.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/scope_control_planes.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/screens/app_shell.dart';
import 'package:antgrid/screens/workspace_shell.dart';

import '../helpers/test_store_overrides.dart';
import '../helpers/prefs_test_mock.dart';

const _testAgentDeviceId = 'agent-123.test-project';

class _ResumeManager extends MachineConnectionManager {
  _ResumeManager() : super(crypto: CryptoService());
  int resumes = 0;
  @override
  void noteResume() => resumes++;
}

void main() {
  late TestStoreOverrides stores;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
  });

  tearDown(() => stores.close());

  Widget buildTestShell({
    required double width,
    MachineConnectionManager? manager,
    List<Override> extraOverrides = const [],
  }) {
    return ProviderScope(
      overrides: [
        ...stores.overrides,
        ...extraOverrides,
        if (manager != null)
          relayConnectionManagerProvider.overrideWithValue(manager),
        selectedRegistrationIdProvider.overrideWith(
          (ref) => _testAgentDeviceId,
        ),
        terminalStateProvider.overrideWith(
          (ref) => Stream.value(const TerminalState()),
        ),
        fileTreeStateProvider.overrideWith(
          (ref) => Stream.value(const FileTreeState()),
        ),
        previewStateProvider.overrideWith(
          (ref) => Stream.value(const PreviewState()),
        ),
        commandStateProvider.overrideWith(
          (ref) => Stream.value(const CommandState()),
        ),
        projectPreferencesProvider.overrideWith(
          (ref) => Stream.value(const ProjectPreferences()),
        ),
      ],
      child: MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: Size(width, 800)),
          child: const AppShell(),
        ),
      ),
    );
  }

  group('AppShell eager dial kicks', () {
    final targets = NotifierProvider<ValueController<Set<String>>, Set<String>>(
      () => ValueController(const <String>{}),
    );
    late List<Completer<void>> kicks;

    Future<ProviderContainer> mount(
      WidgetTester tester, {
      required bool holdKicks,
    }) async {
      kicks = [];
      await tester.pumpWidget(
        buildTestShell(
          width: 1000,
          extraOverrides: [
            scopeControlPlaneTargetsProvider.overrideWith(
              (ref) => ref.watch(targets),
            ),
            eagerDialKickProvider.overrideWithValue((_) {
              final c = Completer<void>();
              if (!holdKicks) c.complete();
              kicks.add(c);
              return c.future;
            }),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();
      return ProviderScope.containerOf(tester.element(find.byType(AppShell)));
    }

    Future<void> setTargets(
      WidgetTester tester,
      ProviderContainer c,
      Set<String> next,
    ) async {
      c.read(targets.notifier).set(next);
      await tester.pump();
      await tester.pump();
    }

    testWidgets('a machine coming into scope after launch is dialled', (
      tester,
    ) async {
      final c = await mount(tester, holdKicks: false);
      expect(kicks, hasLength(1));

      await setTargets(tester, c, {'a'});
      expect(kicks, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a shrinking or unchanged target set does not kick', (
      tester,
    ) async {
      final c = await mount(tester, holdKicks: false);
      await setTargets(tester, c, {'a', 'b'});
      expect(kicks, hasLength(2));

      await setTargets(tester, c, {'a'});
      expect(kicks, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a kick asked for mid-flight runs once after it settles', (
      tester,
    ) async {
      final c = await mount(tester, holdKicks: true);
      expect(kicks, hasLength(1));

      await setTargets(tester, c, {'a'});
      await setTargets(tester, c, {'a', 'b'});
      expect(kicks, hasLength(1), reason: 'the launch kick is still running');

      kicks.first.complete();
      await tester.pump();
      await tester.pump();
      expect(kicks, hasLength(2));

      kicks.last.complete();
      await tester.pump();
      await tester.pump();
      expect(kicks, hasLength(2), reason: 'two requests collapse into one');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('AppShell layout', () {
    testWidgets('notification shade does not resume mobile connections', (
      tester,
    ) async {
      final manager = _ResumeManager();
      addTearDown(manager.disposeAll);
      await tester.pumpWidget(buildTestShell(width: 400, manager: manager));
      await tester.pump();
      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(manager.resumes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets(
      'one foreground transition refreshes remote authorization once',
      (tester) async {
        final manager = _ResumeManager();
        addTearDown(manager.disposeAll);
        await tester.pumpWidget(buildTestShell(width: 400, manager: manager));
        await tester.pump();
        final binding = tester.binding;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        expect(manager.resumes, 0);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(manager.resumes, 1);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(manager.resumes, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets('renders WorkspaceShell when paired', (tester) async {
      await tester.pumpWidget(buildTestShell(width: 1000));
      await tester.pump();

      expect(find.byType(WorkspaceShell), findsOneWidget);
    });

    testWidgets('renders WorkspaceShell at compact width', (tester) async {
      await tester.pumpWidget(buildTestShell(width: 400));
      await tester.pump();

      expect(find.byType(WorkspaceShell), findsOneWidget);
    });

    // AppBackScope owns the app's ONLY PopScope. A second one on the same route
    // would double-handle every system back press.
    testWidgets('mounts exactly one PopScope', (tester) async {
      await tester.pumpWidget(buildTestShell(width: 400));
      await tester.pump();

      expect(find.byType(PopScope<Object?>), findsOneWidget);
    });
  });
}
