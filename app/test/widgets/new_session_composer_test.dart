import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/docked_column.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/design/widgets/ab_agent_mark.dart';
import 'package:antgrid/launcher/host_control_client.dart'
    show HostControlException;
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/models/branch_remote_status.dart';
import 'package:antgrid/models/git_branch.dart';
import 'package:antgrid/providers/agent_catalog.dart';
import 'package:antgrid/providers/account_machines.dart' show kLocalMachineKey;
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/providers/new_session_action.dart';
import 'package:antgrid/providers/new_session_model_pick.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/new_session_start.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/sessions_service.dart'
    show SessionOperationException;
import 'package:antgrid/utils/platform_utils.dart';
import 'package:antgrid/widgets/ab_status_helpers.dart' show friendlyErrorCopy;
import 'package:antgrid/widgets/composer/carbon_composer_frame.dart';
import 'package:antgrid/widgets/carbon_inline_confirm.dart';
import 'package:antgrid/widgets/composer/composer_summary.dart';
import 'package:antgrid/widgets/new_session/branch_menu.dart';
import 'package:antgrid/widgets/new_session/branch_remote_advisory.dart';
import 'package:antgrid/widgets/new_session/environment_menu.dart';
import 'package:antgrid/widgets/new_session/new_session_composer.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:antgrid/widgets/new_session/project_menu.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/toast_host.dart';

// Fabricated sources follow the pattern used in test/widgets/project_menu_test.dart
// and test/widgets/environment_menu_test.dart: pickerSourcesProvider is a pure
// Provider<List<PickerSource>>, so it can be overridden with a literal list.
const _project = PickerProject(
  id: 'p-my-repo',
  name: 'my-repo',
  detail: '/home/me/my-repo',
  isLocal: true,
);

const _localSource = PickerSource(
  id: 'local',
  label: 'Local',
  isLocal: true,
  projects: [_project],
);

/// A re-emittable driver for the chat-capability re-emission regression test.
/// The other tests override newSessionChatCapableToolsProvider with a
/// single-shot Future; this NotifierProvider lets a test push a fresh value
/// (a reference-distinct Set) to simulate a control-plane heartbeat / project
/// start-stop re-emitting the provider.
final _chatCapDriver =
    NotifierProvider<ValueController<Set<String>?>, Set<String>?>(
      () => ValueController(<String>{'claude-code'}),
    );

/// Mounts/unmounts the composer inside a single, persistent ProviderScope so a
/// mount → unmount → re-mount cycle keeps the SAME container — the setup the
/// autoDispose regression test needs (a fresh ProviderScope per pumpWidget
/// would drop the very provider state under test).
final _composerVisible = NotifierProvider<ValueController<bool>, bool>(
  () => ValueController(true),
);

final _toolsDriver =
    NotifierProvider<
      ValueController<AsyncValue<Map<String, String?>?>>,
      AsyncValue<Map<String, String?>?>
    >(() => ValueController(const AsyncData(_installed)));

/// A catalog notifier seeded with a fixed map, bypassing the disk hydration.
/// Stands in for "some bridge has already described these agents".
class _SeededCatalog extends AgentCatalogNotifier {
  _SeededCatalog(this.seed);

  final Map<String, AgentDescriptor> seed;

  @override
  Map<String, AgentDescriptor> build() => seed;
}

AgentDescriptor _descriptor(
  String tool,
  String label, {
  bool chatCapable = false,
  List<String> terminalApprovalPolicies = const ['default'],
  List<String> chatApprovalPolicies = const ['default'],
  String? approvalPolicyRisk,
}) => AgentDescriptor(
  tool: tool,
  label: label,
  chatCapable: chatCapable,
  terminalApprovalPolicies: terminalApprovalPolicies,
  chatApprovalPolicies: chatApprovalPolicies,
  approvalPolicyRisk: approvalPolicyRisk,
);

/// The catalog a machine running today's bridge advertises, in registry order.
final _fullCatalog = <String, AgentDescriptor>{
  'claude-code': _descriptor('claude-code', 'Claude Code', chatCapable: true),
  'codex': _descriptor(
    'codex',
    'Codex',
    chatCapable: true,
    terminalApprovalPolicies: const ['default', 'bypass'],
    chatApprovalPolicies: const ['default', 'bypass'],
    approvalPolicyRisk: 'bypasses-approvals-and-sandbox',
  ),
  'opencode': _descriptor('opencode', 'opencode', chatCapable: true),
  'cursor-agent': _descriptor('cursor-agent', 'Cursor'),
  'github-copilot': _descriptor('github-copilot', 'Copilot'),
};

/// Base overrides every test needs: one local source, and detection/chat-
/// capability futures stubbed so the widget never touches a real host
/// controller. Detection defaults to installed agents; the agent
/// catalog is seeded to what a current bridge advertises, and `catalog: const
/// {}` is the older-bridge case where nothing has described any agent. Callers
/// append target/agent overrides on top.
List<Override> _baseOverrides({
  PickerProject? target,
  Future<Map<String, String?>?>? detection,
  Set<String>? chatCapable,
  Map<String, AgentDescriptor>? catalog,
  bool worktreeSupported = false,
  String currentBranch = 'main',
  List<PickerSource> sources = const [_localSource],
  List<MachineInfo> directory = const [],
  VoidCallback? onLocalScan,
}) {
  return [
    pickerSourcesProvider.overrideWithValue(sources),
    machineDirectoryProvider.overrideWithValue(directory),
    workbenchSurfaceProvider.overrideWith(
      () => ValueController(WorkbenchSurface.newSession),
    ),
    localDetectedToolsProvider.overrideWith((_) async {
      onLocalScan?.call();
      return detection == null ? _installed : (await detection) ?? {};
    }),
    detectedToolsForProvider.overrideWith(
      (ref, target) => detection ?? Future.value(_installed),
    ),
    newSessionChatCapableToolsProvider.overrideWith((ref) async => chatCapable),
    agentCatalogProvider.overrideWith(
      () => _SeededCatalog(catalog ?? _fullCatalog),
    ),
    newSessionBranchCatalogProvider.overrideWith(
      (ref) async => target == null
          ? null
          : GitBranchCatalog(
              isRepository: true,
              current: currentBranch,
              branches: ['main', 'dev', currentBranch],
              worktreeSessionsSupported: worktreeSupported,
            ),
    ),
    if (target != null)
      selectedTargetProjectProvider.overrideWith(() => ValueController(target)),
  ];
}

/// The mode dropdown shows only the current mode, so its trigger label IS
/// the selection. The label Text is the trigger's first.
String _selectedMode(WidgetTester tester) => tester
    .widget<Text>(
      find
          .descendant(
            of: find.byKey(const Key('new-session-mode-chip')),
            matching: find.byType(Text),
          )
          .first,
    )
    .data!
    .toLowerCase();

/// Open the mode dropdown and tap one of its rows. A disabled row leaves the
/// menu open, so callers testing that path dismiss it themselves.
Future<void> _openModeMenu(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('new-session-mode-chip')));
  await tester.pumpAndSettle();
}

/// The Chat row's label: the alpha marker rides in it everywhere but iOS.
String _chatRowLabel() =>
    defaultTargetPlatform == TargetPlatform.iOS ? 'Chat' : 'Chat (alpha)';

/// Menu rows carry no keys, so a row is found by its label; `.last` because
/// the trigger, which may show the same word, comes first in the tree.
Future<void> _pickMode(WidgetTester tester, String mode) async {
  await _openModeMenu(tester);
  await tester.tap(
    find.text(mode == 'chat' ? _chatRowLabel() : 'Terminal').last,
  );
  await tester.pumpAndSettle();
}

/// The send key's activation callback; null when it is disabled.
VoidCallback? _sendOnPressed(WidgetTester tester) => tester
    .widget<CarbonButton>(find.byKey(const Key('new-session-send-button')))
    .onPressed;

/// What [_project]'s machine reports installed: a subset of [_fullCatalog].
const _installed = <String, String?>{
  'claude-code': 'Claude Code',
  'codex': 'Codex',
};

/// Mount with detection held open; the caller supplies the machine's answer.
Future<Completer<Map<String, String?>?>> _mountPending(
  WidgetTester tester,
) async {
  final detection = Completer<Map<String, String?>?>();
  await tester.pumpWidget(
    _host(
      overrides: _baseOverrides(
        target: _project,
        detection: detection.future,
      ),
    ),
  );
  // Bounded pumps: the checking spinner never settles.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return detection;
}

Widget _host({
  required List<Override> overrides,
  StartNewSessionCallback? submit,
  VoidCallback? onOpenFolder,
  Widget Function(Widget composer)? wrap,
  bool compact = false,
}) {
  final composer = NewSessionComposer(
    compact: compact,
    onOpenFolder: onOpenFolder ?? () {},
    submit:
        submit ??
        (_, {allowActiveSessions = false}) async {},
  );
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      theme: buildAbTheme(),
      builder: appToastHostBuilder,
      // The canvas scopes the composer in production; without it the theme
      // falls back to compact on every platform.
      // The app shell holds the route's pop for its own back handling, so a
      // guard that read the route's pop state would be fooled in production;
      // hold it here too.
      home: PopScope(
        canPop: false,
        child: Scaffold(
          body: AbCarbonScope(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: wrap != null ? wrap(composer) : composer,
            ),
          ),
        ),
      ),
    ),
  );
}

/// The branch chip's trigger showing [text]; scoped to the chip so a branch
/// name repeated elsewhere on the page is not counted.
Finder _fieldShowing(String text) =>
    find.descendant(of: find.byType(BranchChip), matching: find.text(text));

// The composer's own prompt field; agent setup takes the composer's place.
final _promptField = find.byKey(const Key('new-session-prompt-field'));

void main() {
  testWidgets('setup detects the local machine before any project is chosen', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(overrides: _baseOverrides(detection: Future.value({}))),
    );
    await tester.pumpAndSettle();
    expect(find.text('Set up an agent to start coding'), findsOneWidget);
    expect(_promptField, findsNothing);
    expect(find.byType(EnvironmentDropdown), findsOneWidget);
  });

  testWidgets(
    'early detection switches an unavailable default without capability rebuild errors',
    (tester) async {
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(detection: Future.value({'codex': 'Codex'})),
            newSessionAgentProvider.overrideWith(
              () => ValueController(const KnownAgent('cursor-agent')),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      expect(
        container.read(newSessionAgentProvider),
        const KnownAgent('codex'),
      );
      expect(_promptField, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'setup switches machines and restores the previous project and prompt',
    (tester) async {
      const remote = PickerSource(
        id: 'machine:work',
        label: 'Work laptop',
        isLocal: false,
        machineUuid: 'work',
        projects: [],
      );
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(
              target: _project,
              detection: Future.value({}),
              sources: const [_localSource, remote],
            ),
            remoteDetectedToolsProvider(
              'work',
            ).overrideWithValue(const AsyncData({'codex': 'Codex'})),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      container.read(newSessionPromptProvider.notifier).set('Keep the draft');
      await tester.tap(find.byType(EnvironmentDropdown));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Work laptop'));
      await tester.pumpAndSettle();
      expect(container.read(selectedTargetProjectProvider), isNull);
      expect(_promptField, findsOneWidget);
      expect(find.text('Keep the draft'), findsOneWidget);
      expect(container.read(newSessionHasValidTargetProvider), isFalse);
      await tester.tap(find.byType(EnvironmentChip));
      await tester.pumpAndSettle();
      // Last: the menu's 'Local' group heading comes before its option row.
      await tester.tap(find.text('Local').last);
      await tester.pumpAndSettle();
      expect(container.read(selectedTargetProjectProvider), _project);
      expect(container.read(newSessionPromptProvider), 'Keep the draft');
      expect(_promptField, findsNothing);
    },
  );

  testWidgets('expanded setup scrolls in a short narrow viewport', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(detection: Future.value({})),
        wrap: (composer) => SizedBox(
          width: 320,
          height: 220,
          child: DockedColumn(
            header: const SizedBox.shrink(),
            body: const SizedBox.shrink(),
            dock: SingleChildScrollView(child: composer),
            pinned: const [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Use a custom command'));
    await tester.tap(find.text('Use a custom command'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Use this command'));
    expect(find.text('Use this command').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'custom command is entered inline and confirmed before showing the composer',
    (tester) async {
      var submitted = 0;
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(
            target: _project,
            detection: Future.value({}),
          ),
          submit: (_, {allowActiveSessions = false}) async {
            submitted++;
          },
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      await tester.tap(find.text('Use a custom command'));
      await tester.pumpAndSettle();
      final command = find.byKey(const Key('new-session-setup-command'));
      await tester.enterText(command, '   ');
      expect(
        tester
            .widget<CarbonButton>(
              find.widgetWithText(CarbonButton, 'Use this command'),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(command, '/opt/agents/my-agent');
      await tester.pump();
      expect(_promptField, findsNothing);
      expect(
        container.read(newSessionAgentProvider),
        isNot(isA<CustomAgent>()),
      );
      await tester.tap(find.text('Use this command'));
      await tester.pumpAndSettle();
      expect(_promptField, findsOneWidget);
      expect(
        container.read(newSessionCustomCmdProvider),
        '/opt/agents/my-agent',
      );
      expect(container.read(newSessionAgentProvider), const CustomAgent());
      expect(container.read(newSessionAgentTouchedProvider), isTrue);
      expect(find.text('Starts a terminal session with your custom command'), findsOneWidget);
      expect(submitted, 0);
    },
  );

  testWidgets(
    'a draft and project survive unavailable, empty and recovered detection',
    (tester) async {
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(target: _project),
            newSessionDetectedToolsProvider.overrideWith(
              (ref) => ref.watch(_toolsDriver),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      await tester.enterText(
        find.byKey(const Key('new-session-prompt-field')),
        'Keep my draft',
      );
      for (final state in <AsyncValue<Map<String, String?>?>>[
        const AsyncLoading(),
        AsyncError(StateError('offline'), StackTrace.current),
        const AsyncData({}),
      ]) {
        container.read(_toolsDriver.notifier).set(state);
        // Bounded pumps: the checking spinner never settles.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(_promptField, findsNothing);
        expect(container.read(newSessionPromptProvider), 'Keep my draft');
        expect(container.read(selectedTargetProjectProvider), _project);
      }
      container
          .read(_toolsDriver.notifier)
          .set(const AsyncData({'codex': 'Codex'}));
      await tester.pumpAndSettle();
      expect(find.text('Keep my draft'), findsOneWidget);
      expect(
        container.read(newSessionAgentProvider),
        const KnownAgent('codex'),
      );
    },
  );

  testWidgets(
    'no computer on mobile asks for connection without scanning locally',
    (tester) async {
      var localScans = 0;
      final overrides = _baseOverrides(
        onLocalScan: () => localScans++,
        sources: const [
          PickerSource(
            id: 'machine:none',
            label: 'Remote',
            isLocal: false,
            projects: [],
          ),
        ],
      );
      await tester.pumpWidget(_host(overrides: overrides));
      await tester.pumpAndSettle();
      expect(find.text('Connect a computer to start coding'), findsOneWidget);
      expect(_promptField, findsNothing);
      expect(find.text('Use a custom command'), findsNothing);
      expect(localScans, 0);
    },
  );

  testWidgets('no agents offers setup without selecting Custom or submitting', (
    tester,
  ) async {
    var submitted = 0;
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(
          target: _project,
          detection: Future.value({}),
        ),
        submit: (_, {allowActiveSessions = false}) async {
          submitted++;
        },
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    expect(container.read(newSessionAgentProvider), isNot(isA<CustomAgent>()));
    expect(find.text('Set up a coding agent'), findsOneWidget);
    expect(find.byKey(const Key('new-session-send-button')), findsNothing);
    expect(_promptField, findsNothing);
    expect(find.byType(ProjectChip), findsNothing);
    expect(find.byKey(const Key('new-session-mode-chip')), findsNothing);
    expect(find.byType(EnvironmentDropdown), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(submitted, 0);
  });

  testWidgets('empty prompt is explicitly optional and can start by button', (
    tester,
  ) async {
    var submitCount = 0;
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(target: _project),
        submit:
            (ref, {allowActiveSessions = false}) async {
              submitCount++;
            },
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Describe a task or ask a question (optional)'),
      findsOneWidget,
    );
    expect(_sendOnPressed(tester), isNotNull);

    await tester.tap(find.byKey(const Key('new-session-send-button')));
    await tester.pumpAndSettle();
    expect(submitCount, 1);
  });

  testWidgets('the desktop placeholder also says files can be pasted or '
      'dropped', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Describe a task or ask a question (optional). '
          'Paste or drop files to attach them.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Describe a task or ask a question (optional)'),
        findsNothing,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Enter starts a session with an empty prompt', (tester) async {
    var submitCount = 0;
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(target: _project),
        submit:
            (ref, {allowActiveSessions = false}) async {
              submitCount++;
            },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('new-session-prompt-field')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(submitCount, 1);
  });

  testWidgets(
    'typing and pressing Enter writes prompt provider and triggers submit',
    (tester) async {
      var submitCount = 0;
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project),
          submit:
              (ref, {allowActiveSessions = false}) async {
                submitCount++;
              },
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );

      await tester.enterText(
        find.byKey(const Key('new-session-prompt-field')),
        'fix the bug',
      );
      await tester.pump();

      expect(container.read(newSessionPromptProvider), 'fix the bug');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(submitCount, 1);
    },
  );

  testWidgets('Shift+Enter inserts a newline instead of submitting', (
    tester,
  ) async {
    var submitCount = 0;
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(target: _project),
        submit:
            (ref, {allowActiveSessions = false}) async {
              submitCount++;
            },
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );

    await tester.enterText(
      find.byKey(const Key('new-session-prompt-field')),
      'line one',
    );
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    expect(submitCount, 0);
    expect(container.read(newSessionPromptProvider), contains('\n'));
  });

  testWidgets('custom agent disables the input and requires a command', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        overrides: [
          ..._baseOverrides(target: _project),
          newSessionAgentProvider.overrideWith(
            () => ValueController(const CustomAgent()),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final promptField = tester.widget<CarbonTextInput>(
      find.byKey(const Key('new-session-prompt-field')),
    );
    expect(promptField.enabled, isFalse);

    expect(_sendOnPressed(tester), isNull);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    container
        .read(newSessionCustomCmdProvider.notifier)
        .set('my-agent --serve');
    await tester.pumpAndSettle();

    expect(_sendOnPressed(tester), isNotNull);
  });

  testWidgets('no target: send disabled, chip shows Select project…', (
    tester,
  ) async {
    await tester.pumpWidget(_host(overrides: _baseOverrides()));
    await tester.pumpAndSettle();

    expect(find.text('Select project…'), findsOneWidget);

    expect(_sendOnPressed(tester), isNull);
  });

  testWidgets('context row survives a long machine label at phone width', (
    tester,
  ) async {
    // A machine label carrying its device-uuid suffix used to push the
    // environment + project chips past a 1080px-class phone width, tripping
    // the render overflow (which flutter_test surfaces as a test failure).
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _host(
        overrides: [
          machineDirectoryProvider.overrideWithValue(const []),
          pickerSourcesProvider.overrideWithValue(const [
            PickerSource(
              id: 'machine:M',
              label: 'RadhaAI - 96352d',
              isLocal: false,
              projects: [],
              machineUuid: 'M',
            ),
          ]),
          remoteDetectedToolsProvider(
            'M',
          ).overrideWithValue(const AsyncData(_installed)),
          newSessionChatCapableToolsProvider.overrideWith((ref) async => null),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('RadhaAI - 96352d'), findsOneWidget);
    expect(find.text('Select project…'), findsOneWidget);
    // No branch is drawn without a project, so nothing follows "from".
    expect(find.text('from'), findsNothing);
  });

  testWidgets('full context row keeps the branch legible at phone width', (
    tester,
  ) async {
    // Every term of the row long at once — a machine name, a project name, a
    // branch AND the worktree chip. The chips' own chrome (glyph + chevron +
    // padding) already exceeded what a phone row could hand out, so the branch
    // slot fell below the chip's floor and overflowed by ~17px, rendering as a
    // glyph and a chevron either side of nothing.
    const machine = 'DESKTOP-TMDH9M9';
    const project = PickerProject(
      id: 'p-iter-compiler',
      name: 'iter-compiler',
      detail: '/home/me/iter-compiler',
      isLocal: false,
      machineUuid: 'M',
    );
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _host(
        overrides: [
          ..._baseOverrides(
            target: project,
            worktreeSupported: true,
            currentBranch: 'Revoke1',
            sources: const [
              PickerSource(
                id: 'machine:M',
                label: machine,
                isLocal: false,
                projects: [project],
                machineUuid: 'M',
              ),
            ],
          ),
          remoteDetectedToolsProvider('M').overrideWithValue(
            const AsyncData(_installed),
          ),
        ],
        // The canvas pads the composer; without it the row under test is
        // wider than the phone it is meant to reproduce.
        wrap: (composer) =>
            Padding(padding: const EdgeInsets.all(16), child: composer),
      ),
    );
    await tester.pumpAndSettle();

    // Ellipsized text keeps its full data, so finding the label is proof the
    // chip still renders one — the state the overflow destroyed.
    expect(find.text(machine), findsOneWidget);
    expect(find.text('iter-compiler'), findsOneWidget);
    expect(_fieldShowing('Revoke1'), findsOneWidget);

    // Folded at "from": project and machine share the first row, branch and
    // toggle the second. Every chip keeps one height: a chip that sheds its
    // label must not shed the label's line box with it.
    final toggle = find.byKey(const Key('new-session-worktree-chip'));
    double centre(Finder f) => tester.getCenter(f).dy;
    expect(centre(find.byType(ProjectChip)), centre(find.byType(EnvironmentChip)));
    expect(centre(toggle), centre(find.byType(BranchChip)));
    expect(
      centre(find.byType(BranchChip)),
      greaterThan(centre(find.byType(ProjectChip))),
    );
    for (final chip in [
      find.byType(ProjectChip),
      find.byType(BranchChip),
      find.byType(EnvironmentChip),
      toggle,
    ]) {
      expect(
        tester.getSize(chip).height,
        tester.getSize(find.byType(EnvironmentChip)).height,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the where line reads project on machine from branch, then the '
      'worktree toggle', (tester) async {
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(target: _project, worktreeSupported: true),
      ),
    );
    await tester.pumpAndSettle();

    final xs = <double>[
      for (final f in <Finder>[
        find.byType(ProjectChip),
        find.text('on'),
        find.byType(EnvironmentChip),
        find.text('from'),
        find.byType(BranchChip),
        find.byKey(const Key('new-session-worktree-chip')),
      ])
        tester.getTopLeft(f).dx,
    ];
    expect(xs, orderedEquals([...xs]..sort()));
    expect(xs.toSet().length, xs.length);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the toolbar runs attach, agent, mode, settings, hint, then '
      'Start', (tester) async {
    // The hint slot is desktop-only; Android is flutter_test's default.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project, worktreeSupported: true),
        ),
      );
      await tester.pumpAndSettle();

      final xs = <double>[
        for (final key in const [
          'new-session-attach-button',
          'new-session-agent-selector',
          'new-session-mode-chip',
          'new-session-gear-button',
          'new-session-trailing-slot',
          'new-session-send-button',
        ])
          tester.getTopLeft(find.byKey(Key(key))).dx,
      ];
      for (var i = 1; i < xs.length; i++) {
        expect(xs[i], greaterThan(xs[i - 1]), reason: 'toolbar item $i');
      }
    } finally {
      // Cleared in the body: the binding checks foundation debug variables
      // before any tearDown runs.
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final (width, labelled) in const [(2400.0, true), (700.0, false)]) {
    testWidgets('Attach files is ${labelled ? 'labelled' : 'a glyph'} at '
        '$width wide on desktop', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await tester.pumpWidget(
          _host(
            overrides: _baseOverrides(
              target: _project,
              worktreeSupported: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final attach = find.byKey(const Key('new-session-attach-button'));
        expect(attach, findsOneWidget);
        expect(
          find.descendant(of: attach, matching: find.text('Attach files')),
          labelled ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
      } finally {
        // Cleared in the body: the binding checks foundation debug variables
        // before any tearDown runs.
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('the branch advisory sits below the where line rule and above '
      'the prompt', (tester) async {
    await tester.pumpWidget(
      _host(
        overrides: [
          ..._baseOverrides(target: _project, worktreeSupported: true),
          newSessionBranchRemoteStatusProvider.overrideWith(
            (ref, key) async => const BranchRemoteStatus(
              branch: 'main',
              state: BranchRemoteState.behind,
              remote: 'origin',
              remoteBranch: 'main',
              behind: 3,
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final advisory = tester.getRect(find.byType(BranchRemoteAdvisory));
    expect(advisory.height, greaterThan(0));
    final whereBottom = tester.getBottomLeft(find.byType(BranchChip)).dy;
    expect(advisory.top, greaterThanOrEqualTo(whereBottom));
    expect(advisory.bottom, lessThanOrEqualTo(tester.getTopLeft(_promptField).dy));
  });

  testWidgets('at 360 wide on touch the where line folds at "from" and '
      'fits the screen', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    try {
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project, worktreeSupported: true),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.ancestor(
          of: find.byType(ProjectChip),
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      double x(Finder f) => tester.getTopLeft(f).dx;
      double y(Finder f) => tester.getTopLeft(f).dy;
      final toggle = find.byKey(const Key('new-session-worktree-chip'));
      expect(x(find.text('on')), greaterThan(x(find.byType(ProjectChip))));
      expect(x(find.byType(EnvironmentChip)), greaterThan(x(find.text('on'))));
      expect(
        y(find.text('from')),
        greaterThan(tester.getBottomLeft(find.byType(ProjectChip)).dy - 1),
      );
      expect(x(find.byType(BranchChip)), greaterThan(x(find.text('from'))));
      expect(x(toggle), greaterThan(x(find.byType(BranchChip))));
      expect(y(toggle), closeTo(y(find.byType(BranchChip)), 1));
      for (final f in [find.byType(EnvironmentChip), toggle]) {
        expect(tester.getTopRight(f).dx, lessThanOrEqualTo(360));
      }
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('on touch, switching project leaves the prompt unfocused', (
    tester,
  ) async {
    const other = PickerProject(
      id: 'p-other',
      name: 'other',
      detail: '/home/me/other',
      isLocal: true,
    );
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(
          target: _project,
          sources: const [
            PickerSource(
              id: 'local',
              label: 'Local',
              isLocal: true,
              projects: [_project, other],
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );

    container.read(selectedTargetProjectProvider.notifier).set(other);
    await tester.pumpAndSettle();

    final node = tester
        .widget<CarbonTextInput>(_promptField)
        .focusNode!;
    expect(isMobilePlatform, isTrue);
    expect(node.hasFocus, isFalse);
  });

  testWidgets('terminal-only agent pins mode to TERMINAL, Chat cell dead', (
    tester,
  ) async {
    // Empty (non-null) wire chatCapable set excludes every agent, so the
    // resolved support is false regardless of the static fallback list.
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(target: _project, chatCapable: const {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(_selectedMode(tester), 'terminal');

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    // Tapping the disabled Chat row must not change the mode, and must not
    // close the menu. (On the default Android test platform the tap surfaces
    // the reason as a toast — pump past its duration so its dismiss timer
    // isn't pending at test end.)
    await _openModeMenu(tester);
    await tester.tap(find.text(_chatRowLabel()));
    await tester.pumpAndSettle();

    expect(container.read(newSessionModeProvider), 'terminal');
    // Still open: a disabled row ignores the tap.
    expect(find.text(_chatRowLabel()), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(_selectedMode(tester), 'terminal');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Esc bubbles to an ancestor binding instead of being swallowed by the '
    'empty prompt field',
    (tester) async {
      var escaped = false;
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project),
          wrap: (composer) => CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  escaped = true,
            },
            child: Focus(autofocus: true, child: composer),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('new-session-prompt-field')));
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(escaped, isTrue);
    },
  );

  testWidgets('Session settings edits session name via newSessionNameProvider', (
    tester,
  ) async {
    await tester.pumpWidget(_host(overrides: _baseOverrides(target: _project)));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('new-session-gear-button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('new-session-gear-name')),
      'my session',
    );
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    expect(container.read(newSessionNameProvider), 'my session');
  });

  testWidgets('YOLO is capability-gated and requires risk confirmation', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        overrides: [
          ..._baseOverrides(target: _project),
          newSessionAgentProvider.overrideWith(
            () => ValueController(const KnownAgent('codex')),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-session-gear-button')));
    await tester.pumpAndSettle();

    final toggle = find.byKey(const Key('new-session-gear-yolo'));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      find.text(
        'This agent will bypass approval prompts and disable sandboxing for this session.',
      ),
      findsOneWidget,
    );
    // Asked inside the settings modal, and nothing is on until answered.
    expect(find.byType(CarbonModal), findsOneWidget);
    expect(tester.widget<CarbonToggle>(toggle).value, isFalse);
    expect(container.read(newSessionApprovalPolicyProvider), isNot('bypass'));

    // Escape answers the question and leaves the settings open, with focus
    // back on the toggle.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(CarbonInlineConfirm), findsNothing);
    expect(find.byType(CarbonModal), findsOneWidget);
    expect(tester.widget<CarbonToggle>(toggle).value, isFalse);
    expect(tester.widget<CarbonToggle>(toggle).focusNode!.hasFocus, isTrue);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.widget<CarbonToggle>(toggle).focusNode!.hasFocus, isTrue);
    expect(container.read(newSessionApprovalPolicyProvider), isNot('bypass'));

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enable YOLO'));
    await tester.pumpAndSettle();
    expect(container.read(newSessionApprovalPolicyProvider), 'bypass');
    expect(tester.widget<CarbonToggle>(toggle).value, isTrue);
    expect(find.byType(CarbonInlineConfirm), findsNothing);
  });

  testWidgets('custom commands cannot enable YOLO', (tester) async {
    await tester.pumpWidget(
      _host(
        overrides: [
          ..._baseOverrides(target: _project),
          newSessionAgentProvider.overrideWith(
            () => ValueController(const CustomAgent()),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new-session-gear-button')));
    await tester.pumpAndSettle();

    expect(find.text('Not supported for this agent and mode'), findsOneWidget);
    final toggle = tester.widget<CarbonToggle>(
      find.byKey(const Key('new-session-gear-yolo')),
    );
    expect(toggle.onChanged, isNull);
  });

  // A Carbon menu belongs to its trigger, so setup replacing the composer
  // closes it rather than leaving a menu whose pick lands on a dead widget.
  testWidgets('agent menu closes cleanly when setup replaces its selector', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        overrides: [
          ..._baseOverrides(target: _project),
          newSessionDetectedToolsProvider.overrideWith(
            (ref) => ref.watch(_toolsDriver),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    final before = container.read(newSessionAgentProvider);
    await tester.tap(find.byKey(const Key('new-session-agent-selector')));
    await tester.pumpAndSettle();
    expect(find.text('Custom'), findsOneWidget);

    container
        .read(_toolsDriver.notifier)
        .set(AsyncError(StateError('advert unavailable'), StackTrace.current));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('new-session-agent-selector')), findsNothing);
    expect(find.byKey(const Key('new-session-agent-setup')), findsOneWidget);
    expect(find.text('Custom'), findsNothing);
    expect(container.read(newSessionAgentProvider), before);
    expect(container.read(newSessionAgentTouchedProvider), isFalse);
    expect(_promptField, findsNothing);
  });

  testWidgets('mode menu closes cleanly when setup replaces its selector', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        overrides: [
          ..._baseOverrides(target: _project, chatCapable: {'claude-code'}),
          newSessionDetectedToolsProvider.overrideWith(
            (ref) => ref.watch(_toolsDriver),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    final before = container.read(newSessionModeProvider);
    await _openModeMenu(tester);
    expect(find.text(_chatRowLabel()), findsOneWidget);
    container
        .read(_toolsDriver.notifier)
        .set(AsyncError(StateError('advert unavailable'), StackTrace.current));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('new-session-mode-chip')), findsNothing);
    expect(find.text(_chatRowLabel()), findsNothing);
    expect(container.read(newSessionModeProvider), before);
  });

  testWidgets('agent selector picks an agent and sets the touched flag', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        overrides: _baseOverrides(
          target: _project,
          detection: Future.value(_installed),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('new-session-agent-selector')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Codex'));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    expect(container.read(newSessionAgentProvider), const KnownAgent('codex'));
    expect(container.read(newSessionAgentTouchedProvider), isTrue);
  });

  testWidgets(
    'checking replaces the composer until an installed agent answers',
    (tester) async {
      final detection = await _mountPending(tester);
      expect(find.text('Checking coding agents'), findsOneWidget);
      expect(_promptField, findsNothing);
      expect(find.text('Codex'), findsNothing);
      expect(find.text('Cursor'), findsNothing);
      expect(find.text('Custom'), findsNothing);

      detection.complete(_installed);
      await tester.pumpAndSettle();
      expect(find.text('Checking coding agents'), findsNothing);
      expect(_promptField, findsOneWidget);
      await tester.tap(find.byKey(const Key('new-session-agent-selector')));
      await tester.pumpAndSettle();
      expect(find.text('Cursor'), findsNothing);
      expect(find.text('Copilot'), findsNothing);

    await tester.tap(find.text('Codex'));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );
    expect(container.read(newSessionAgentProvider), const KnownAgent('codex'));
  });

  testWidgets('a failed lookup says so instead of checking forever', (
    tester,
  ) async {
    final detection = await _mountPending(tester);
    detection.completeError(StateError('host did not start'));
    await tester.pumpAndSettle();

    expect(
      find.text('Couldn’t check agents on this computer.'),
      findsOneWidget,
    );
    expect(find.text('Checking coding agents'), findsNothing);
    expect(find.textContaining('No coding agent found'), findsNothing);
    expect(_promptField, findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Cursor'), findsNothing);
    expect(find.text('Use a custom command'), findsOneWidget);
  });

  testWidgets('manual mode toggle survives a chat-capability re-emission', (
    tester,
  ) async {
    // Desktop layout: flutter_test otherwise defaults to Android, which
    // short-circuits some desktop UI paths.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(
      _host(
        overrides: [
          machineDirectoryProvider.overrideWithValue(const []),
          pickerSourcesProvider.overrideWithValue(const [_localSource]),
          detectedToolsForProvider.overrideWith(
            (ref, target) async => const {'claude-code': 'Claude Code'},
          ),
          newSessionChatCapableToolsProvider.overrideWith(
            (ref) async => ref.watch(_chatCapDriver),
          ),
          selectedTargetProjectProvider.overrideWith(
            () => ValueController(_project),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionComposer)),
    );

    // Terminal is the default even for chat-capable claude-code.
    expect(container.read(newSessionModeProvider), 'terminal');
    expect(_selectedMode(tester), 'terminal');

    // User explicitly switches to Chat.
    await _pickMode(tester, 'chat');
    expect(container.read(newSessionModeProvider), 'chat');

    // An unrelated control-plane push re-emits chat-capability (fresh Set,
    // reference-distinct). The manual Chat choice must survive.
    container.read(_chatCapDriver.notifier).set({'claude-code'});
    await tester.pumpAndSettle();

    expect(container.read(newSessionModeProvider), 'chat');
    expect(_selectedMode(tester), 'chat');

    // Reset inside the body: the framework's foundation-var invariant check
    // runs before addTearDown, so the safety-net tearDown alone isn't enough.
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'remount after an off-screen chat-capability re-emission does not crash '
    'the build (autoDispose regression)',
    (tester) async {
      // Repro of the "UncontrolledProviderScope cannot be marked as needing to
      // build ... currently building NewSessionComposer" crash: while the
      // composer is unmounted, a control-plane push re-emits
      // newSessionChatCapableToolsProvider. If that provider (and its sync
      // dependent newSessionSupportsChatProvider) outlive the composer, the
      // next mount's `ref.listen` flushes the stale provider mid-build and
      // synchronously reschedules the still-live dependent via setState on the
      // scope — illegal during build. autoDispose disposes both with the
      // composer, so each mount starts clean. Guards against dropping it.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            machineDirectoryProvider.overrideWithValue(const []),
          pickerSourcesProvider.overrideWithValue(const [_localSource]),
            detectedToolsForProvider.overrideWith(
              (ref, target) async => const {'claude-code': 'Claude Code'},
            ),
            newSessionChatCapableToolsProvider.overrideWith(
              (ref) async => ref.watch(_chatCapDriver),
            ),
            selectedTargetProjectProvider.overrideWith(
              () => ValueController(_project),
            ),
          ],
          child: MaterialApp(
            theme: buildAbTheme(),
            builder: appToastHostBuilder,
            home: Scaffold(
              body: AbCarbonScope(
                child: Align(
                alignment: Alignment.bottomCenter,
                child: Consumer(
                  builder: (context, ref, _) => ref.watch(_composerVisible)
                      ? NewSessionComposer(
                          onOpenFolder: () {},
                          submit:
                              (
                                _, {
                                allowActiveSessions = false,
                              }) async {},
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(Consumer)),
      );
      // Sanity: the dependent is alive and resolved.
      expect(container.read(newSessionModeProvider), 'terminal');

      // Composer leaves the tree.
      container.read(_composerVisible.notifier).set(false);
      await tester.pumpAndSettle();
      expect(find.byType(NewSessionComposer), findsNothing);

      // Off-screen control-plane push re-emits a reference-distinct Set, then
      // the composer re-mounts in the same turn — so the provider is still
      // dirty when the new build's `ref.listen` flushes it.
      container.read(_chatCapDriver.notifier).set({'claude-code'});
      container.read(_composerVisible.notifier).set(true);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(NewSessionComposer), findsOneWidget);

      debugDefaultTargetPlatformOverride = null;
    },
  );

  // Ported from the deleted test/widgets/new_session_mode_toggle_test.dart
  // (SessionConfig's mode toggle), retargeted onto the composer's mode
  // dropdown. No wire chatCapable data (chatCapable: null, the _baseOverrides
  // default) → the persisted agent catalog governs, which is what's under
  // test here: every agent starts on Terminal, and a chat-capable one can be
  // switched to Chat while the rest keep a dead Chat row.
  group('mode control: catalog fallback (no wire chatCapable data)', () {
    testWidgets('codex agent: defaults to Terminal, Chat selectable', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(),
            newSessionAgentProvider.overrideWith(
              () => ValueController(const KnownAgent('codex')),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      expect(container.read(newSessionModeProvider), 'terminal');
      expect(_selectedMode(tester), 'terminal');

      await _pickMode(tester, 'chat');
      expect(container.read(newSessionModeProvider), 'chat');
      expect(_selectedMode(tester), 'chat');
    });

    testWidgets('claudeCode agent: defaults to Terminal, Chat selectable', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(),
            newSessionAgentProvider.overrideWith(
              () => ValueController(kDefaultSessionAgent),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      expect(container.read(newSessionModeProvider), 'terminal');
      expect(_selectedMode(tester), 'terminal');

      await _pickMode(tester, 'chat');
      expect(container.read(newSessionModeProvider), 'chat');
      expect(_selectedMode(tester), 'chat');
    });

    testWidgets(
      'cursorAgent: Chat row disabled, mode forced Terminal, taps ignored',
      (tester) async {
        await tester.pumpWidget(
          _host(
            overrides: [
              ..._baseOverrides(
                detection: Future.value({'cursor-agent': 'Cursor'}),
              ),
              newSessionAgentProvider.overrideWith(
                () => ValueController(const KnownAgent('cursor-agent')),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(NewSessionComposer)),
        );
        expect(container.read(newSessionModeProvider), 'terminal');
        expect(_selectedMode(tester), 'terminal');

        await _openModeMenu(tester);
        // The reason heads the menu, so a missing option and an unsupported
        // one never look alike.
        expect(find.text("Cursor doesn't support chat sessions"), findsOneWidget);
        await tester.tap(find.text(_chatRowLabel()));
        await tester.pumpAndSettle();

        expect(container.read(newSessionModeProvider), 'terminal');
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(_selectedMode(tester), 'terminal');
        // Drain the disabled-tap toast's dismiss timer (Android default
        // test platform takes the mobile feedback path).
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'an agent nothing has described reads as unknown, not unsupported',
      (tester) async {
        // Neither the target machine nor the catalog has said. The cell is dead
        // either way, but the reason must not blame the agent for a capability
        // nobody asserted — the app no longer ships a table that could answer.
        await tester.pumpWidget(
          _host(
            overrides: [
              ..._baseOverrides(
                catalog: const {},
                detection: Future.value({'kilo': 'Kilo'}),
              ),
              newSessionAgentProvider.overrideWith(
                () => ValueController(const KnownAgent('kilo')),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(NewSessionComposer)),
        );
        expect(container.read(newSessionSupportsChatProvider), isNull);
        expect(container.read(newSessionModeProvider), 'terminal');
        expect(_selectedMode(tester), 'terminal');
      },
    );
  });

  group('Chat alpha marker', () {
    // App Review rejected the iOS build for pre-release wording.
    for (final (platform, shown) in [
      (TargetPlatform.iOS, false),
      (TargetPlatform.android, true),
    ]) {
      testWidgets('${shown ? 'shown' : 'hidden'} on ${platform.name}', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          await tester.pumpWidget(
            _host(
              overrides: [
                ..._baseOverrides(),
                newSessionAgentProvider.overrideWith(
                  () => ValueController(const KnownAgent('codex')),
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();
          final alpha = shown ? findsOneWidget : findsNothing;

          await _pickMode(tester, 'chat');
          expect(_selectedMode(tester), 'chat');
          expect(find.text('Alpha'), alpha);

          await _openModeMenu(tester);
          expect(find.text('Chat (alpha)'), alpha);
          expect(find.text('Chat'), findsWidgets);
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });

  group('isolation chip', () {
    // The key addresses the isolation toggle, not the word printed on it.
    Finder chip() => find.byKey(const Key('new-session-worktree-chip'));

    testWidgets('toggles isolation and re-labels the branch chip', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project, worktreeSupported: true),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      expect(container.read(newSessionIsolatedProvider), isFalse);
      expect(_fieldShowing('main'), findsOneWidget);

      await tester.tap(chip());
      await tester.pumpAndSettle();

      expect(container.read(newSessionIsolatedProvider), isTrue);
      // The neighbouring chip is the feedback: the branch becomes a base.
      expect(_fieldShowing('main'), findsOneWidget);
      expect(find.bySemanticsLabel('Base branch: main'), findsOneWidget);

      await tester.tap(chip());
      await tester.pumpAndSettle();

      expect(container.read(newSessionIsolatedProvider), isFalse);
    });

    testWidgets('a bridge without worktree support renders a dead chip', (
      tester,
    ) async {
      // worktreeSupported defaults to false — the capability is per-host, so
      // the chip must stay inert rather than promise an isolation the bridge
      // will refuse.
      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();

      await tester.tap(chip());
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      expect(container.read(newSessionIsolatedProvider), isFalse);
    });

    testWidgets('stays beside the branch when the branch is long', (
      tester,
    ) async {
      // A managed session's generated branch, prefixed with "Base: " once
      // isolation is on, is long enough to push the toggle off its row. The
      // branch must absorb the squeeze instead, so the toggle stays next to
      // the branch it isolates.
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(
            target: _project,
            worktreeSupported: true,
            currentBranch: 'antgrid/some-very-long-generated-session-e529cdaf',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(chip());
      await tester.pumpAndSettle();

      // Same vertical centre as the branch = same run. (An overflow would
      // already have failed the test on its own.)
      expect(
        tester.getCenter(chip()).dy,
        tester.getCenter(find.byType(BranchChip)).dy,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('is absent until a project is chosen', (tester) async {
      await tester.pumpWidget(_host(overrides: _baseOverrides()));
      await tester.pumpAndSettle();

      expect(chip(), findsNothing);
    });
  });

  group('Branch switch confirmation dialog', () {
    testWidgets(
      'shows the switch-branch confirmation on ActiveSessionsBranchSwitchException and retries when confirmed',
      (tester) async {
        var submitCalls = <bool>[];
        await tester.pumpWidget(
          _host(
            overrides: [
              ..._baseOverrides(target: _project),
              newSessionBranchSelectionProvider.overrideWith(
                () => ValueController(
                  const NewSessionBranchSelection(
                    targetId: 'p-my-repo',
                    branch: 'dev',
                  ),
                ),
              ),
            ],
            submit:
                (
                  ref, {
                  allowActiveSessions = false,
                }) async {
                  submitCalls.add(allowActiveSessions);
                  if (!allowActiveSessions) {
                    throw ActiveSessionsBranchSwitchException(
                      targetId: _project.id,
                      branch: 'dev',
                    );
                  }
                },
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('new-session-prompt-field')),
          'start session',
        );
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(submitCalls, [false]);
        expect(find.text('Switch branch and start'), findsOneWidget);

        await tester.tap(find.text('Switch and start'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(submitCalls, [false, true]);
      },
    );

    testWidgets('surfaces an error when the confirmed retry fails', (
      tester,
    ) async {
      var submitCalls = <bool>[];
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(target: _project),
            newSessionBranchSelectionProvider.overrideWith(
              () => ValueController(
                const NewSessionBranchSelection(
                  targetId: 'p-my-repo',
                  branch: 'dev',
                ),
              ),
            ),
          ],
          submit:
              (ref, {allowActiveSessions = false}) async {
                submitCalls.add(allowActiveSessions);
                if (!allowActiveSessions) {
                  throw ActiveSessionsBranchSwitchException(
                    targetId: _project.id,
                    branch: 'dev',
                  );
                }
                throw StateError('checkout failed');
              },
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('new-session-prompt-field')),
        'start session',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Switch and start'));
      await tester.pump();

      expect(submitCalls, [false, true]);
      expect(
        find.text(
          'Couldn’t start the session. Check the selected agent and try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('StateError'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(seconds: 8));
      await tester.pump(const Duration(milliseconds: 300));
    });
  });

  group('git checkout refusals', () {
    testWidgets(
      'DIRTY_WORKTREE shows the bridge message, not a raw exception dump',
      (tester) async {
        await tester.pumpWidget(
          _host(
            overrides: [
              ..._baseOverrides(target: _project),
              newSessionBranchSelectionProvider.overrideWith(
                () => ValueController(
                  const NewSessionBranchSelection(
                    targetId: 'p-my-repo',
                    branch: 'dev',
                  ),
                ),
              ),
            ],
            submit:
                (
                  ref, {
                  allowActiveSessions = false,
                }) async {
                  throw HostControlException(
                    'DIRTY_WORKTREE',
                    'Switching to "dev" would overwrite uncommitted changes in: '
                        'a.txt. Commit, stash, or discard them first.',
                  );
                },
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('new-session-prompt-field')),
          'start session',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.text(
            'Switching to "dev" would overwrite uncommitted changes in: '
            'a.txt. Commit, stash, or discard them first.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('HostControlException'), findsNothing);
        expect(find.textContaining('Failed to start session'), findsNothing);

        await tester.pump(const Duration(seconds: 8));
        await tester.pump(const Duration(milliseconds: 300));
      },
    );
  });

  group('create-time isolation refusals', () {
    /// Submits, then settles far enough for the refusal's toast to render.
    Future<void> submitPrompt(WidgetTester tester) async {
      await tester.enterText(
        find.byKey(const Key('new-session-prompt-field')),
        'start session',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    /// Drains the 8s toast so its dismiss timer can't outlive the test.
    Future<void> drainToast(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 8));
      await tester.pump(const Duration(milliseconds: 300));
    }

    Widget refusingHost(SessionOperationException refusal) => _host(
      overrides: _baseOverrides(target: _project),
      submit:
          (ref, {allowActiveSessions = false}) async =>
              throw refusal,
    );

    testWidgets('a mapped code replaces the bridge wording', (tester) async {
      await tester.pumpWidget(
        refusingHost(
          const SessionOperationException(
            'UNKNOWN_BASE_BRANCH',
            'unknown base branch: nope',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await submitPrompt(tester);

      expect(
        find.text(friendlyErrorCopy('UNKNOWN_BASE_BRANCH')!),
        findsOneWidget,
      );
      // The generic arm would have printed the exception itself — which is what
      // made friendlyErrorCopy's isolation arms unreachable from this path.
      expect(find.textContaining('Failed to start session'), findsNothing);
      expect(find.textContaining('unknown base branch'), findsNothing);

      await drainToast(tester);
    });

    testWidgets('an unmapped code keeps the bridge message', (tester) async {
      await tester.pumpWidget(
        refusingHost(
          const SessionOperationException(
            'WORKTREE_CREATE_FAILED',
            'fatal: invalid reference: nope',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await submitPrompt(tester);

      expect(find.text('fatal: invalid reference: nope'), findsOneWidget);

      await drainToast(tester);
    });

    testWidgets('a refusal carrying neither falls back', (tester) async {
      await tester.pumpWidget(
        refusingHost(const SessionOperationException(null, null)),
      );
      await tester.pumpAndSettle();
      await submitPrompt(tester);

      expect(find.text('Could not start the session.'), findsOneWidget);

      await drainToast(tester);
    });

    testWidgets('the composer stays put with the prompt intact', (
      tester,
    ) async {
      // A refused create/start must not navigate: the whole point of reporting
      // it here is that the user can fix the target and press Enter again.
      await tester.pumpWidget(
        refusingHost(
          const SessionOperationException('WORKTREE_UNSUPPORTED', 'nope'),
        ),
      );
      await tester.pumpAndSettle();
      await submitPrompt(tester);

      expect(find.byType(NewSessionComposer), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      );
      expect(container.read(newSessionPromptProvider), 'start session');
      expect(
        find.text(friendlyErrorCopy('WORKTREE_UNSUPPORTED')!),
        findsOneWidget,
      );

      await drainToast(tester);
    });

    testWidgets('an unexpected launch failure uses generic actionable copy', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project),
          submit:
              (ref, {allowActiveSessions = false}) async {
                throw const FormatException('provider executable exploded');
              },
        ),
      );
      await tester.pumpAndSettle();
      await submitPrompt(tester);

      expect(
        find.text(
          'Couldn’t start the session. Check the selected agent and try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('FormatException'), findsNothing);
      expect(find.textContaining('provider executable exploded'), findsNothing);

      await drainToast(tester);
    });

    testWidgets('a launch failure after disposal does not read widget ref', (
      tester,
    ) async {
      final pendingStart = Completer<void>();
      var started = false;
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project),
          submit: (ref, {allowActiveSessions = false}) {
            started = true;
            return pendingStart.future;
          },
        ),
      );
      await tester.pumpAndSettle();
      await submitPrompt(tester);
      expect(started, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      pendingStart.completeError(StateError('start failed after disposal'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('Carbon surface', () {
    testWidgets('nothing under the scope is an Ab widget, with every surface '
        'open', (tester) async {
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(
              target: _project,
              detection: Future.value(_installed),
              worktreeSupported: true,
            ),
            newSessionAgentProvider.overrideWith(
              () => ValueController(const KnownAgent('codex')),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(abWidgetsInScope(tester), isEmpty);

      await _openModeMenu(tester);
      expect(find.text(_chatRowLabel()), findsOneWidget);
      expect(abWidgetsInScope(tester), isEmpty);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('new-session-agent-selector')));
      await tester.pumpAndSettle();
      expect(find.text('Custom'), findsOneWidget);
      expect(abWidgetsInScope(tester), isEmpty);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      // The modals are routes, outside the composer's scope: walk each.
      await tester.tap(find.byKey(const Key('new-session-gear-button')));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonModal), findsOneWidget);
      expect(abWidgetsInScope(tester, scope: find.byType(CarbonModal)), isEmpty);

      await tester.tap(find.byKey(const Key('new-session-gear-yolo')));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonModal), findsOneWidget);
      expect(find.byType(CarbonInlineConfirm), findsOneWidget);
      expect(abWidgetsInScope(tester, scope: find.byType(CarbonModal)), isEmpty);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonModal), findsNothing);
    });

    testWidgets('controls keep 44pt targets on iOS', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await tester.pumpWidget(
          _host(
            overrides: _baseOverrides(
              target: _project,
              worktreeSupported: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final target in <Finder>[
          find.byType(EnvironmentChip),
          find.byType(ProjectChip),
          find.byKey(const Key('new-session-worktree-chip')),
          find.byKey(const Key('new-session-prompt-field')),
          find.byKey(const Key('new-session-mode-chip')),
          find.byKey(const Key('new-session-gear-button')),
          find.byKey(const Key('new-session-agent-selector')),
          find.byKey(const Key('new-session-send-button')),
        ]) {
          expect(
            tester.getSize(target).height,
            greaterThanOrEqualTo(44),
            reason: '$target',
          );
        }
        for (final key in ['new-session-gear-button', 'new-session-send-button']) {
          expect(
            tester.getSize(find.byKey(Key(key))).width,
            greaterThanOrEqualTo(44),
            reason: key,
          );
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // A popup closes on the press of a tap outside it and lets the tap
    // through, so without a guard the tap meant to dismiss a picker also
    // started the session with the picker's value unchanged.
    for (final (name, open, openProof) in <(String, Finder, String)>[
      ('agent menu', find.byKey(const Key('new-session-agent-selector')), 'Custom'),
      ('mode menu', find.byKey(const Key('new-session-mode-chip')), 'Chat (alpha)'),
      ('branch list', find.byType(BranchChip), 'dev'),
    ]) {
      testWidgets('a tap on Send that closes the $name does not also start', (
        tester,
      ) async {
        var submitCount = 0;
        await tester.pumpWidget(
          _host(
            overrides: _baseOverrides(
              target: _project,
              detection: Future.value(_installed),
            ),
            submit: (ref, {allowActiveSessions = false}) async {
              submitCount++;
            },
          ),
        );
        await tester.pumpAndSettle();
        final send = find.byKey(const Key('new-session-send-button'));

        await tester.tap(open);
        await tester.pumpAndSettle();
        expect(find.text(openProof), findsOneWidget);

        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(find.text(openProof), findsNothing);
        expect(submitCount, 0);

        // With nothing left to dismiss, the same tap starts.
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(submitCount, 1);
      });
    }
  });

  group('an unanswered create', () {
    // The draft's create id is kept across Sends, so the bridge answers a
    // resend from the first attempt; Retry is that resend.
    testWidgets('offers Retry, which sends the same draft again', (
      tester,
    ) async {
      var submits = 0;
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(
            target: _project,
            detection: Future.value(_installed),
          ),
          submit: (ref, {allowActiveSessions = false}) async {
            submits++;
            if (submits == 1) {
              ref
                  .read(newSessionStartProgressProvider.notifier)
                  .abort(
                    NewSessionStartAbortReason.replyTimedOut,
                    createUnanswered: true,
                  );
            }
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('new-session-send-button')));
      await tester.pump();
      await tester.pump();

      expect(
        find.text(
          "The machine didn't answer in time. If the desktop app restarted, "
          "check that project's sessions before retrying.",
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(submits, 2);
      await tester.pumpAndSettle(const Duration(seconds: 9));
    });

    testWidgets('an unanswered start still says to check for the session', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(
            target: _project,
            detection: Future.value(_installed),
          ),
          submit: (ref, {allowActiveSessions = false}) async {
            ref
                .read(newSessionStartProgressProvider.notifier)
                .abort(NewSessionStartAbortReason.replyTimedOut);
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('new-session-send-button')));
      await tester.pump();
      await tester.pump();

      expect(
        find.text(
          "The machine didn't answer in time. Check that project's sessions "
          'before starting another one.',
        ),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 9));
    });

    testWidgets('a create that never left says so, with no Retry', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(
            target: _project,
            detection: Future.value(_installed),
          ),
          submit: (ref, {allowActiveSessions = false}) async {
            ref
                .read(newSessionStartProgressProvider.notifier)
                .abort(
                  NewSessionStartAbortReason.notSent,
                  detail: "Not sent — studio isn't connected.",
                );
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('new-session-send-button')));
      await tester.pump();
      await tester.pump();

      expect(find.text("Not sent — studio isn't connected."), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 9));
    });
  });

  group('start lock', () {
    void begin(
      ProviderContainer container, {
      NewSessionStartPhase phase = NewSessionStartPhase.activating,
      String? branch,
    }) {
      container
          .read(newSessionStartProgressProvider.notifier)
          .begin(
            phase: phase,
            targetId: _project.id,
            targetName: _project.name,
            deviceName: 'mac-studio',
            agentLabel: 'Claude Code',
            isolated: false,
            title: 'fix the bug',
            branch: branch,
          );
    }

    void advance(ProviderContainer container, NewSessionStartPhase phase) =>
        container.read(newSessionStartProgressProvider.notifier).advance(phase);

    ProviderContainer containerOf(WidgetTester tester) =>
        ProviderScope.containerOf(
          tester.element(find.byType(NewSessionComposer)),
        );

    /// Never `pumpAndSettle` while a start is armed: the status line and the
    /// busy send button both run a repeating `CarbonSpinner`.
    Future<void> settle(WidgetTester tester) =>
        tester.pump(const Duration(milliseconds: 400));

    String statusText(WidgetTester tester) => tester
        .widget<Text>(
          find.descendant(
            of: find.byKey(const Key('new-session-status-line')),
            matching: find.byType(Text),
          ),
        )
        .data!;

    Finder sendButton() => find.byKey(const Key('new-session-send-button'));
    Finder stopButton() => find.byKey(const Key('new-session-stop-button'));

    testWidgets('empty detection never replaces an in-progress start', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(target: _project),
            newSessionDetectedToolsProvider.overrideWith(
              (ref) => ref.watch(_toolsDriver),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final container = containerOf(tester);
      begin(container);
      container.read(_toolsDriver.notifier).set(const AsyncData({}));
      await settle(tester);
      expect(_promptField, findsOneWidget);
      expect(stopButton(), findsOneWidget);
      expect(find.text('Set up an agent to start coding'), findsNothing);
      container.read(newSessionStartProgressProvider.notifier).end();
      await tester.pumpAndSettle();
      expect(find.text('Set up an agent to start coding'), findsOneWidget);
    });

    testWidgets('every control in the form refuses taps', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      // Test fonts run about twice real width, so at the default view the
      // locked agent trigger's slot beside the status line falls under its
      // floor and the trigger drops out, leaving nothing to tap.
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project, worktreeSupported: true),
        ),
      );
      await tester.pumpAndSettle();

      final container = containerOf(tester);
      begin(container);
      await settle(tester);

      // Real taps, because a control that only LOOKS dead still opens its
      // panel — which is the state the form shipped in.
      Future<void> tapDead(Finder target) async {
        await tester.tap(target, warnIfMissed: false);
        await settle(tester);
      }

      await tapDead(find.byType(EnvironmentChip));
      expect(find.text('Machines'), findsNothing);

      await tapDead(find.byType(ProjectChip));
      expect(find.text('Open folder…'), findsNothing);

      await tapDead(find.byType(BranchChip));
      // 'dev' appears only in the branch list; the field shows 'main'.
      expect(find.text('dev'), findsNothing);

      await tapDead(find.byKey(const Key('new-session-worktree-chip')));
      expect(container.read(newSessionIsolatedProvider), isFalse);

      await tapDead(find.byKey(const Key('new-session-mode-chip')));
      expect(find.text('Chat (alpha)'), findsNothing);
      expect(container.read(newSessionModeProvider), 'terminal');

      await tapDead(find.byKey(const Key('new-session-gear-button')));
      expect(find.byType(CarbonModal), findsNothing);

      await tapDead(find.byKey(const Key('new-session-agent-selector')));
      expect(find.text('Codex'), findsNothing);
      expect(container.read(newSessionAgentProvider), kDefaultSessionAgent);

      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('the prompt is frozen and Enter cannot resubmit', (
      tester,
    ) async {
      // Desktop, or this asserts nothing: on a mobile platform the start's own
      // listener drops prompt focus, so the Enter below never reaches
      // `_onPromptKeyEvent` and passes with the in-flight guard deleted.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      var submitCount = 0;
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(target: _project),
          submit:
              (ref, {allowActiveSessions = false}) async {
                submitCount++;
              },
        ),
      );
      await tester.pumpAndSettle();

      final container = containerOf(tester);
      await tester.enterText(
        find.byKey(const Key('new-session-prompt-field')),
        'fix the bug',
      );
      await tester.pump();

      begin(container);
      await settle(tester);

      final field = tester.widget<CarbonTextInput>(
        find.byKey(const Key('new-session-prompt-field')),
      );
      // Frozen, not disabled: the prompt already on the wire is the thing the
      // user is waiting on, so it stays legible and undimmed.
      expect(field.readOnly, isTrue);
      expect(field.enabled, isTrue);
      // Read off the rendered editable, because the field DERIVES this from
      // readOnly rather than taking it — a caret blinking in a frozen prompt
      // invites the edit the lock exists to refuse.
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(const Key('new-session-prompt-field')),
                matching: find.byType(EditableText),
              ),
            )
            .showCursor,
        isFalse,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);

      expect(submitCount, 0);
      expect(container.read(newSessionPromptProvider), 'fix the bug');

      // Shift+Enter writes the controller directly, so read-only alone would
      // still let it edit a prompt that is already being started with.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(tester);

      expect(container.read(newSessionPromptProvider), 'fix the bug');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('the labelled send key keeps one width across a start', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();

      final container = containerOf(tester);
      expect(tester.widget<CarbonButton>(sendButton()).label, 'Start');
      // The slot, not the key: Stop is drawn narrower than Start, but the slot
      // reserves the wider of the two so nothing else on the row moves.
      Finder slot() =>
          find.ancestor(of: sendButton(), matching: find.byType(Stack)).first;
      final idle = tester.getSize(slot()).width;

      begin(container);
      await settle(tester);
      expect(stopButton(), findsOneWidget);
      final stop = tester.widget<CarbonButton>(sendButton());
      expect(stop.label, 'Stop');
      expect(stop.semanticLabel, 'Stop starting session');
      expect(tester.getSize(slot()).width, idle);

      advance(container, NewSessionStartPhase.creating);
      await settle(tester);
      expect(tester.widget<CarbonButton>(sendButton()).label, 'Start');
      expect(tester.getSize(slot()).width, idle);
    });

    testWidgets('send becomes Stop, then a plain busy button past the '
        'cancel boundary', (tester) async {
      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();

      final container = containerOf(tester);
      expect(stopButton(), findsNothing);
      expect(tester.widget<CarbonButton>(sendButton()).busy, isFalse);

      begin(container);
      await settle(tester);

      expect(stopButton(), findsOneWidget);
      await tester.tap(sendButton());
      await settle(tester);

      expect(container.read(newSessionStartCancelRequestedProvider), isTrue);
      expect(statusText(tester), 'Cancelling…');

      // Past `creating` the bridge already holds a session, so abandoning the
      // start would orphan it: the affordance goes away rather than lying.
      advance(container, NewSessionStartPhase.creating);
      await settle(tester);

      expect(stopButton(), findsNothing);
      // Busy keeps a live callback so the key keeps its fill; the button
      // itself swallows the press.
      final busyKey = tester.widget<CarbonButton>(sendButton());
      expect(busyKey.busy, isTrue);
      expect(busyKey.onPressed, isNotNull);
      expect(
        container
            .read(newSessionStartProgressProvider.notifier)
            .requestCancel(),
        isFalse,
      );

      container.read(newSessionStartProgressProvider.notifier).end();
      await tester.pumpAndSettle();

      expect(stopButton(), findsNothing);
      expect(find.byKey(const Key('new-session-status-line')), findsNothing);
      expect(tester.widget<CarbonButton>(sendButton()).busy, isFalse);
    });

    testWidgets('the status line names the stage the start has reached', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();

      final container = containerOf(tester);
      begin(
        container,
        phase: NewSessionStartPhase.switchingBranch,
        branch: 'dev',
      );
      await settle(tester);

      expect(find.byKey(const Key('new-session-status-line')), findsOneWidget);
      expect(statusText(tester), 'Switching to dev…');

      const expected = {
        NewSessionStartPhase.activating: 'Waking mac-studio…',
        NewSessionStartPhase.connecting: 'Starting project…',
        NewSessionStartPhase.preparing: 'Preparing workspace…',
        NewSessionStartPhase.creating: 'Creating session…',
        NewSessionStartPhase.launching: 'Launching Claude Code…',
      };
      for (final entry in expected.entries) {
        advance(container, entry.key);
        await settle(tester);
        expect(statusText(tester), entry.value);
      }

      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('the status line is shown on mobile too', (tester) async {
      // The Enter hint is desktop-only, but a cold remote start is a 30s wait
      // and a phone is where it is most often watched.
      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();

      expect(isMobilePlatform, isTrue);
      expect(find.byKey(const Key('new-session-status-line')), findsNothing);

      final container = containerOf(tester);
      begin(container, phase: NewSessionStartPhase.connecting);
      await settle(tester);

      expect(find.byKey(const Key('new-session-status-line')), findsOneWidget);
      expect(statusText(tester), 'Starting project…');
      expect(stopButton(), findsOneWidget);
    });

    /// Mounts the composer with the prompt focused and hands back its node.
    Future<FocusNode> focusedPrompt(WidgetTester tester) async {
      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('new-session-prompt-field')));
      await tester.pumpAndSettle();
      final node = tester
          .widget<CarbonTextInput>(
            find.byKey(const Key('new-session-prompt-field')),
          )
          .focusNode!;
      expect(node.hasFocus, isTrue);
      return node;
    }

    testWidgets('a touch start drops the prompt focus', (tester) async {
      // Flipping the prompt to readOnly closes the platform input connection on
      // a touch platform, so the soft keyboard collapses on Send and — with
      // focus still on the field — springs back the instant the start ends,
      // over a form the user was not typing in and over the toast saying
      // why. Dropping focus makes that close deliberate and one-way.
      expect(isMobilePlatform, isTrue);
      final node = await focusedPrompt(tester);

      begin(containerOf(tester));
      await settle(tester);

      expect(node.hasFocus, isFalse);
    });

    testWidgets('a desktop start keeps it', (tester) async {
      // No soft keyboard to collapse, and Enter-to-start is how a retry after
      // an abort is typed — taking focus away would cost a click every time.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final node = await focusedPrompt(tester);

      begin(containerOf(tester));
      await settle(tester);

      expect(node.hasFocus, isTrue);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on a 360 touch phone the phase line keeps a readable width', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();

      begin(containerOf(tester), phase: NewSessionStartPhase.connecting);
      await settle(tester);

      expect(
        tester.getSize(find.byKey(const Key('new-session-status-line'))).width,
        greaterThanOrEqualTo(100),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('an ended start never fades the Enter hint out in its place', (
      tester,
    ) async {
      // Desktop-roomy is the one shape where the slot survives a start ending
      // (a phone, or a narrow pane, drops it wholesale). With the prompt
      // unfocused the slot turns invisible on the same frame as the phase line
      // is replaced by the Enter hint, so unless the two children animate
      // separately the fade-out plays on the hint — text that was never on
      // screen, dissolving out of a slot the user was reading a stage name in.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // The slot's own fade is the outermost Opacity under its key.
      double slotOpacity() => tester
          .widget<Opacity>(
            find
                .descendant(
                  of: find.byKey(const Key('new-session-trailing-slot')),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity;

      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();
      expect(slotOpacity(), 0);

      final container = containerOf(tester);
      begin(container);
      await tester.pump();
      await settle(tester);
      expect(find.byKey(const Key('new-session-status-line')), findsOneWidget);
      expect(slotOpacity(), 1);

      container.read(newSessionStartProgressProvider.notifier).end();
      await tester.pump();

      // The frame the swap lands on, and every frame a fade would have run
      // through: the hint is already gone, not on its way out.
      expect(find.byKey(const Key('new-session-status-line')), findsNothing);
      expect(slotOpacity(), 0);
      await tester.pump(const Duration(milliseconds: 60));
      expect(slotOpacity(), 0);

      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a remount mid-start hands back a form that is still locked', (
      tester,
    ) async {
      // The lock lives in a provider, not in this State: the New Session screen
      // builds a different tree either side of the compact breakpoint, so a
      // resize mid-start disposes the composer — and a widget-local flag came
      // back cleared while the start it was guarding ran on.
      await tester.pumpWidget(
        ProviderScope(
          overrides: _baseOverrides(target: _project, worktreeSupported: true),
          child: MaterialApp(
            theme: buildAbTheme(),
            builder: appToastHostBuilder,
            home: Scaffold(
              body: AbCarbonScope(
                child: Align(
                alignment: Alignment.bottomCenter,
                child: Consumer(
                  builder: (context, ref, _) => ref.watch(_composerVisible)
                      ? NewSessionComposer(
                          onOpenFolder: () {},
                          submit:
                              (
                                _, {
                                allowActiveSessions = false,
                              }) async {},
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = containerOf(tester);
      final before = tester.state<State>(find.byType(NewSessionComposer));

      begin(container);
      await settle(tester);
      expect(stopButton(), findsOneWidget);

      container.read(_composerVisible.notifier).set(false);
      await settle(tester);
      expect(find.byType(NewSessionComposer), findsNothing);

      container.read(_composerVisible.notifier).set(true);
      await settle(tester);

      // A genuine remount, not a rebuild: the old State was disposed.
      final after = tester.state<State>(find.byType(NewSessionComposer));
      expect(identical(before, after), isFalse);

      expect(stopButton(), findsOneWidget);
      expect(statusText(tester), 'Waking mac-studio…');
      expect(
        tester
            .widget<CarbonTextInput>(
              find.byKey(const Key('new-session-prompt-field')),
            )
            .readOnly,
        isTrue,
      );

      await tester.tap(
        find.byKey(const Key('new-session-worktree-chip')),
        warnIfMissed: false,
      );
      await settle(tester);
      expect(container.read(newSessionIsolatedProvider), isFalse);

      advance(container, NewSessionStartPhase.creating);
      await settle(tester);

      expect(tester.widget<CarbonButton>(sendButton()).busy, isTrue);
    });
  });

  group('launch pad controls', () {
    Finder send() => find.byKey(const Key('new-session-send-button'));

    Future<void> pumpAt(
      WidgetTester tester,
      Size size, {
      NewSessionAgent agent = const KnownAgent('claude-code'),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          overrides: [
            ..._baseOverrides(target: _project),
            newSessionAgentProvider.overrideWith(() => ValueController(agent)),
          ],
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a roomy row labels the send key Start', (tester) async {
      await pumpAt(tester, const Size(1400, 900));

      final button = tester.widget<CarbonButton>(send());
      expect(button.label, 'Start');
      expect(button.icon, isNotNull);
      expect(button.kind, CarbonButtonKind.primary);
      expect(
        find.descendant(of: send(), matching: find.text('Start')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel('Start session'),
        findsAtLeastNWidgets(1),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a narrow row keeps the send key icon-only', (tester) async {
      await pumpAt(tester, const Size(411, 900));

      final button = tester.widget<CarbonButton>(send());
      expect(button.label, isNull);
      expect(button.semanticLabel, 'Start session');
      expect(tester.takeException(), isNull);
    });

    testWidgets('the row never overflows from 280 up', (tester) async {
      for (final width in <double>[280, 360, 459, 460, 539, 540, 541, 640, 900]) {
        await pumpAt(tester, Size(width, 900));
        expect(tester.takeException(), isNull, reason: 'width $width');
      }
    });

    testWidgets('picker triggers read as values, not links', (tester) async {
      await pumpAt(tester, const Size(1400, 900));

      for (final key in const [
        'new-session-mode-chip',
        'new-session-agent-selector',
      ]) {
        final menu = tester.widget<CarbonMenuButton>(
          find.descendant(
            of: find.byKey(Key(key)),
            matching: find.byType(CarbonMenuButton),
          ),
        );
        expect(menu.neutral, isTrue, reason: key);
        expect(menu.kind, CarbonButtonKind.ghost, reason: key);
      }
    });

    testWidgets('the agent trigger leads with the agent brand mark', (
      tester,
    ) async {
      await pumpAt(tester, const Size(1400, 900));

      expect(
        find.descendant(
          of: find.byKey(const Key('new-session-agent-selector')),
          matching: find.byType(AbAgentMark),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a custom command has no brand mark', (tester) async {
      await pumpAt(tester, const Size(1400, 900), agent: const CustomAgent());

      expect(
        find.descendant(
          of: find.byKey(const Key('new-session-agent-selector')),
          matching: find.byType(AbAgentMark),
        ),
        findsNothing,
      );
    });
  });

  group('hover and focus fixes', () {
    void beginStart(ProviderContainer container) => container
        .read(newSessionStartProgressProvider.notifier)
        .begin(
          phase: NewSessionStartPhase.activating,
          targetId: _project.id,
          targetName: _project.name,
          deviceName: 'mac-studio',
          agentLabel: 'Claude Code',
          isolated: false,
          title: 'fix the bug',
        );

    ProviderContainer containerOf(WidgetTester tester) =>
        ProviderScope.containerOf(
          tester.element(find.byType(NewSessionComposer)),
        );

    Future<void> pumpAt(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(overrides: _baseOverrides(target: _project)),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('the Own worktree disabled reason is in its semantics hint', (
      tester,
    ) async {
      await pumpAt(tester, const Size(1400, 900));

      final hinted = find.descendant(
        of: find.byKey(const Key('new-session-worktree-chip')),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              (w.properties.hint?.startsWith('This machine can') ?? false),
        ),
      );
      expect(hinted, findsOneWidget);
    });

    testWidgets('the agent brand mark dims while a start locks the trigger', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await pumpAt(tester, const Size(1400, 900));
        final mark = find.descendant(
          of: find.byKey(const Key('new-session-agent-selector')),
          matching: find.byType(AbAgentMark),
        );
        final colors = CarbonTheme.of(tester.element(mark)).colors;
        expect(tester.widget<AbAgentMark>(mark).color, colors.iconSecondary);

        beginStart(containerOf(tester));
        await tester.pump(const Duration(milliseconds: 400));

        expect(tester.widget<AbAgentMark>(mark).color, colors.iconDisabled);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('focus stays on the key when Start turns into Stop', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await pumpAt(tester, const Size(1400, 900));
        final send = find.byKey(const Key('new-session-send-button'));
        FocusNode keyNode() => Focus.of(
          tester.element(
            find.descendant(of: send, matching: find.byType(CarbonIcon)).first,
          ),
        );

        keyNode().requestFocus();
        await tester.pump();
        expect(keyNode().hasPrimaryFocus, isTrue);

        beginStart(containerOf(tester));
        await tester.pump(const Duration(milliseconds: 400));

        expect(
          find.byKey(const Key('new-session-stop-button')),
          findsOneWidget,
        );
        expect(keyNode().hasPrimaryFocus, isTrue);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    for (final width in <double>[360, 411]) {
      testWidgets('icon-only Attach leaves no dead gap before the agent '
          'trigger at $width wide', (tester) async {
        await pumpAt(tester, Size(width, 900));

        final attachRight = tester
            .getTopRight(find.byKey(const Key('new-session-attach-button')))
            .dx;
        final agentLeft = tester
            .getTopLeft(find.byKey(const Key('new-session-agent-selector')))
            .dx;
        // The glyph-only Attach must not hold back a labelled button's share
        // of the row from the agent trigger.
        expect(
          tester.getSize(find.byKey(const Key('new-session-agent-selector'))).width,
          greaterThanOrEqualTo(width - 230),
        );
        expect(
          agentLeft - attachRight,
          lessThanOrEqualTo(CarbonSpacing.spacing03 + 1),
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('where line with real Plex metrics', () {
    // Test fonts run about twice real width, so only real Plex metrics say
    // whether a label fits. The loaded face persists for the rest of the file,
    // so this group stays last.
    const project = PickerProject(
      id: 'p-long',
      name: 'antgrid-public',
      detail: '/home/me/antgrid-public',
      isLocal: true,
    );
    const machine = 'DESKTOP-0LT318M';
    var plexLoaded = false;

    Future<void> mount(
      WidgetTester tester,
      double width, {
      PickerProject? target = project,
    }) async {
      if (!plexLoaded) {
        await tester.runAsync(() async {
          final loader = FontLoader(
            'packages/${CarbonTypography.package}/${CarbonTypography.sansFamily}',
          )..addFont(
              rootBundle.load(
                'packages/${CarbonTypography.package}/assets/fonts/IBMPlexSans-Regular.ttf',
              ),
            );
          await loader.load();
        });
        plexLoaded = true;
      }
      await tester.pumpWidget(
        _host(
          overrides: _baseOverrides(
            target: target,
            worktreeSupported: true,
            sources: const [
              PickerSource(
                id: 'local',
                label: machine,
                isLocal: true,
                projects: [project],
              ),
            ],
            // The where line names the local machine from the directory.
            directory: const [
              MachineInfo(
                id: kLocalMachineKey,
                name: machine,
                isLocal: true,
                online: true,
              ),
            ],
          ),
          wrap: (composer) => SizedBox(width: width, child: composer),
        ),
      );
      await tester.pumpAndSettle();
    }

    // Desktop density: flutter test runs as Android, which is touch.
    Future<void> onDesktop(Future<void> Function() body) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    bool truncated(WidgetTester tester, String label) => tester
        .renderObject<RenderParagraph>(find.text(label))
        .didExceedMaxLines;

    testWidgets('at the launch pad width every name is whole and the toggle '
        'keeps its word', (tester) async {
      await onDesktop(() async {
        await mount(tester, 768);
        expect(truncated(tester, 'antgrid-public'), isFalse);
        expect(truncated(tester, machine), isFalse);
        expect(truncated(tester, 'main'), isFalse);
        expect(find.text('Own worktree'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('from')).dy,
          closeTo(tester.getTopLeft(find.text('on')).dy, 1),
        );
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('where only the machine is short of room it alone truncates', (
      tester,
    ) async {
      await onDesktop(() async {
        await mount(tester, 616);
        expect(truncated(tester, machine), isTrue);
        expect(truncated(tester, 'antgrid-public'), isFalse);
        expect(truncated(tester, 'main'), isFalse);
        expect(find.text('Own worktree'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('a narrower composer folds at "from"', (tester) async {
      await onDesktop(() async {
        await mount(tester, 520);
        expect(
          tester.getTopLeft(find.text('from')).dy,
          greaterThan(tester.getBottomLeft(find.byType(ProjectChip)).dy - 1),
        );
        expect(
          tester.getTopLeft(find.text('on')).dy,
          lessThan(tester.getTopLeft(find.text('from')).dy),
        );
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('a very narrow composer folds and every trigger keeps its '
        'label', (tester) async {
      await onDesktop(() async {
        await mount(tester, 320);
        for (final chip in [ProjectChip, EnvironmentChip, BranchChip]) {
          expect(
            find.descendant(
              of: find.byType(chip),
              matching: find.byType(CarbonButton),
            ),
            findsOneWidget,
          );
        }
        expect(find.text('antgrid-public'), findsOneWidget);
        expect(find.text(machine), findsOneWidget);
        expect(find.text('main'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('from')).dy,
          greaterThan(tester.getTopLeft(find.text('on')).dy),
        );
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('with no project chosen the line fits at every width', (
      tester,
    ) async {
      await onDesktop(() async {
        for (final width in [768.0, 400.0, 320.0]) {
          await mount(tester, width, target: null);
          expect(tester.takeException(), isNull, reason: 'width $width');
        }
      });
    });

    testWidgets('a chosen project the picker no longer lists keeps a visible '
        'branch and fits at every width', (tester) async {
      await onDesktop(() async {
        const stale = PickerProject(
          id: 'gone',
          name: 'gone',
          detail: '/home/me/gone',
          isLocal: true,
        );
        for (final width in [768.0, 520.0, 320.0]) {
          await mount(tester, width, target: stale);
          expect(tester.takeException(), isNull, reason: 'width $width');
          expect(
            tester.getSize(find.byType(BranchChip)).width,
            greaterThan(0),
            reason: 'width $width',
          );
        }
      });
    });
  });

  group('compact (phone) composer', () {
    const machine = 'DESKTOP-0LT318M';
    const source = PickerSource(
      id: 'local',
      label: machine,
      isLocal: true,
      projects: [_project],
    );
    const directory = [
      MachineInfo(
        id: kLocalMachineKey,
        name: machine,
        isLocal: true,
        online: true,
      ),
    ];
    final summary = find.byKey(const Key('new-session-where-summary'));

    Future<void> mount(
      WidgetTester tester, {
      double width = 360,
      PickerProject? target = _project,
      StartNewSessionCallback? submit,
    }) async {
      await tester.pumpWidget(
        _host(
          compact: true,
          submit: submit,
          overrides: _baseOverrides(
            target: target,
            worktreeSupported: true,
            sources: const [source],
            directory: directory,
          ),
          wrap: (composer) => SizedBox(width: width, child: composer),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('the branch advisory heads the composer, and a tap on it '
        'opens the prompt', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await tester.pumpWidget(
          _host(
            compact: true,
            overrides: [
              ..._baseOverrides(
                target: _project,
                worktreeSupported: true,
                sources: const [source],
                directory: directory,
              ),
              newSessionBranchRemoteStatusProvider.overrideWith(
                (ref, key) async => const BranchRemoteStatus(
                  branch: 'main',
                  state: BranchRemoteState.behind,
                  remote: 'origin',
                  remoteBranch: 'main',
                  behind: 1,
                ),
              ),
            ],
            wrap: (composer) => SizedBox(width: 360, child: composer),
          ),
        );
        await tester.pumpAndSettle();

        final advisory = find.byType(BranchRemoteAdvisory);
        expect(tester.getSize(advisory).height, greaterThan(0));
        expect(
          tester.getBottomLeft(advisory).dy,
          lessThanOrEqualTo(tester.getTopLeft(_promptField).dy),
        );
        expect(
          tester.getBottomLeft(_promptField).dy,
          lessThanOrEqualTo(tester.getTopLeft(summary).dy),
        );

        final editable = find.descendant(
          of: _promptField,
          matching: find.byType(EditableText),
        );
        expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isFalse);
        await tester.tap(find.textContaining('behind origin/main'));
        await tester.pump();
        expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('keeps the pickers out of the frame and states them in the '
        'summary', (tester) async {
      await mount(tester);
      expect(find.byType(ProjectChip), findsNothing);
      expect(find.byType(EnvironmentChip), findsNothing);
      expect(find.byType(BranchChip), findsNothing);
      // One line naming what tells sessions apart; the machine, worktree and
      // mode stay in the sheet and the semantics label.
      final line = tester.widget<Text>(
        find.descendant(
          of: summary,
          matching: find.textContaining('my-repo · main · '),
        ),
      );
      expect(line.maxLines, 1);
      expect(line.data, isNot(contains(machine)));
      expect(line.data, isNot(contains('Terminal')));
      expect(line.data, isNot(contains('Own worktree')));
      expect(
        tester.widget<ComposerSummaryButton>(summary).label,
        allOf(contains('my-repo on $machine'), contains('Terminal')),
      );
    });

    testWidgets('puts the prompt above the summary row, which is a full '
        'touch target', (tester) async {
      await mount(tester);
      expect(
        tester.getBottomLeft(_promptField).dy,
        lessThanOrEqualTo(tester.getTopLeft(summary).dy),
      );
      expect(
        tester.getSize(summary).height,
        greaterThanOrEqualTo(CarbonTheme.of(tester.element(summary)).minTarget),
      );
      expect(
        find.byKey(const Key('new-session-attach-button')),
        findsOneWidget,
      );
    });

    testWidgets('leads with attach, then the summary, with Start at the far '
        'edge, as the chat composer lays them out', (tester) async {
      await mount(tester);
      final attach = find.byKey(const Key('new-session-attach-button'));
      final send = find.byKey(const Key('new-session-send-button'));
      expect(
        tester.getTopRight(attach).dx,
        lessThanOrEqualTo(tester.getTopLeft(summary).dx),
      );
      expect(
        tester.getTopRight(summary).dx,
        lessThan(tester.getTopLeft(send).dx),
      );
      // Start sits at the far edge, not wherever the summary happens to end.
      final frameRight = tester
          .getTopRight(find.byType(CarbonComposerFrame))
          .dx;
      expect(frameRight - tester.getTopRight(send).dx, lessThan(16));
    });

    testWidgets('opens a sheet holding every choice and reaches Session '
        'settings from it', (tester) async {
      await mount(tester);
      await tester.tap(summary);
      await tester.pumpAndSettle();
      expect(find.text('New session'), findsOneWidget);
      for (final label in [
        'Project',
        'Machine',
        'Branch',
        'Own worktree',
        'Agent',
        'Mode',
      ]) {
        expect(
          find.descendant(
            of: find.byType(CarbonModal),
            matching: find.text(label),
          ),
          findsOneWidget,
          reason: label,
        );
      }
      expect(find.byType(ProjectChip), findsOneWidget);
      expect(find.byType(EnvironmentChip), findsOneWidget);
      expect(find.byType(BranchChip), findsOneWidget);
      expect(
        find.byKey(const Key('new-session-agent-selector')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('new-session-mode-chip')), findsOneWidget);
      final minTarget = CarbonTheme.of(
        tester.element(find.byType(ProjectChip)),
      ).minTarget;
      expect(
        tester.getSize(find.byType(ProjectChip)).height,
        greaterThanOrEqualTo(minTarget),
      );

      await tester.tap(find.byKey(const Key('new-session-sheet-settings')));
      await tester.pumpAndSettle();
      expect(find.text('New session'), findsNothing);
      expect(find.byKey(const Key('new-session-gear-name')), findsOneWidget);
    });

    testWidgets('the sheet shows every row label whole at larger text sizes', (
      tester,
    ) async {
      for (final scale in [1.0, 1.5]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await mount(tester);
        await tester.tap(summary);
        await tester.pumpAndSettle();
        for (final label in [
          'Project',
          'Machine',
          'Branch',
          'Own worktree',
          'Agent',
          'Mode',
        ]) {
          expect(
            tester.renderObject<RenderParagraph>(find.text(label)).didExceedMaxLines,
            isFalse,
            reason: '$label at $scale',
          );
        }
        expect(tester.takeException(), isNull, reason: 'scale $scale');
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('names no project until one is chosen and offers no branch '
        'row', (tester) async {
      await mount(tester, target: null);
      expect(
        find.descendant(
          of: summary,
          matching: find.textContaining('Select project…'),
        ),
        findsOneWidget,
      );
      await tester.tap(summary);
      await tester.pumpAndSettle();
      expect(find.byType(ProjectChip), findsOneWidget);
      expect(find.byType(BranchChip), findsNothing);
      expect(find.text('Branch'), findsNothing);
      expect(find.text('Own worktree'), findsNothing);
    });

    testWidgets('never overflows at phone widths', (tester) async {
      for (final width in [280.0, 320.0, 360.0, 411.0]) {
        await mount(tester, width: width);
        expect(tester.takeException(), isNull, reason: 'width $width');
        // A new override list needs a new scope, not an in-place update.
        await tester.pumpWidget(const SizedBox.shrink());
        await mount(tester, width: width, target: null);
        expect(tester.takeException(), isNull, reason: 'width $width');
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('starts from the send key', (tester) async {
      var started = 0;
      await mount(
        tester,
        submit: (_, {allowActiveSessions = false}) async => started++,
      );
      expect(_sendOnPressed(tester), isNotNull);
      await tester.tap(find.byKey(const Key('new-session-send-button')));
      await tester.pump();
      expect(started, 1);
    });
  });

  group('chat model pickers', () {
    const caps = AgentCapabilities(
      sessionId: '',
      models: [
        AgentCapabilityModel(
          id: 'opus',
          name: 'Opus',
          efforts: ['low', 'high'],
          defaultEffort: 'high',
        ),
        AgentCapabilityModel(id: 'haiku', name: 'Haiku'),
      ],
      currentModelId: 'opus',
    );
    final model = find.byKey(const ValueKey('composer-setting-Model'));
    final effort = find.byKey(const ValueKey('composer-setting-Effort'));
    List<Override> overrides() => [
      ..._baseOverrides(target: _project),
      newSessionModelCapabilitiesProvider.overrideWithValue(caps),
      newSessionCatalogKeyProvider.overrideWithValue('local__claude-code'),
    ];

    testWidgets('sit after the mode in chat, and are absent in terminal', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await tester.pumpWidget(_host(overrides: overrides()));
        await tester.pumpAndSettle();
        expect(model, findsNothing);

        await _pickMode(tester, 'chat');
        expect(model, findsOneWidget);
        expect(effort, findsOneWidget);
        final xs = [
          for (final f in [
            find.byKey(const Key('new-session-mode-chip')),
            model,
            effort,
            find.byKey(const Key('new-session-gear-button')),
          ])
            tester.getTopLeft(f).dx,
        ];
        for (var i = 1; i < xs.length; i++) {
          expect(xs[i], greaterThan(xs[i - 1]), reason: 'toolbar item $i');
        }
        expect(
          find.descendant(of: effort, matching: find.text('High')),
          findsOneWidget,
        );

        await tester.tap(model);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Haiku').last);
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(NewSessionComposer)),
        );
        expect(container.read(newSessionModelDraftProvider)?.modelId, 'haiku');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('the phone sheet carries a row for each', (tester) async {
      await tester.pumpWidget(
        _host(
          compact: true,
          overrides: overrides(),
          wrap: (composer) => SizedBox(width: 360, child: composer),
        ),
      );
      await tester.pumpAndSettle();
      ProviderScope.containerOf(
        tester.element(find.byType(NewSessionComposer)),
      ).read(newSessionModeProvider.notifier).set('chat');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('new-session-where-summary')));
      await tester.pumpAndSettle();
      expect(find.text('Model'), findsOneWidget);
      expect(find.text('Effort'), findsOneWidget);
      expect(model, findsOneWidget);
    });
  });
}
