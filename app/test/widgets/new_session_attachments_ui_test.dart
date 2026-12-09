import 'dart:typed_data';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/git_branch.dart';
import 'package:antgrid/providers/agent_catalog.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/new_session_attachments.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/new_session_start.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/upload_service.dart';
import 'package:antgrid/util/windows_paste_fix.dart';
import 'package:antgrid/widgets/attach_progress.dart';
import 'package:antgrid/widgets/new_session/attachment_chips.dart';
import 'package:antgrid/widgets/new_session/composer_drop_zone.dart';
import 'package:antgrid/widgets/new_session/new_session_composer.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:antgrid/widgets/pending_file.dart';

import '../helpers/toast_host.dart';

const _project = PickerProject(
  id: 'p-my-repo',
  name: 'my-repo',
  detail: '/home/me/my-repo',
  isLocal: true,
);

const _other = PickerProject(
  id: 'p-other',
  name: 'other',
  detail: '/home/me/other',
  isLocal: true,
);

const _source = PickerSource(
  id: 'local',
  label: 'Local',
  isLocal: true,
  projects: [_project, _other],
);

class _Catalog extends AgentCatalogNotifier {
  @override
  Map<String, AgentDescriptor> build() => const {
    'claude-code': AgentDescriptor(
      tool: 'claude-code',
      label: 'Claude Code',
      chatCapable: false,
      judgeCapable: false,
      handlerTerminal: false,
      handlerChat: false,
      terminalApprovalPolicies: ['default'],
      chatApprovalPolicies: ['default'],
    ),
  };
}

List<Override> _overrides({bool demo = false}) => [
  pickerSourcesProvider.overrideWithValue(const [_source]),
  machineDirectoryProvider.overrideWithValue(const []),
  workbenchSurfaceProvider.overrideWith(
    () => ValueController(WorkbenchSurface.newSession),
  ),
  localDetectedToolsProvider.overrideWith(
    (_) async => {'claude-code': 'Claude Code'},
  ),
  detectedToolsForProvider.overrideWith(
    (ref, target) => Future.value({'claude-code': 'Claude Code'}),
  ),
  newSessionChatCapableToolsProvider.overrideWith((ref) async => null),
  agentCatalogProvider.overrideWith(_Catalog.new),
  newSessionBranchCatalogProvider.overrideWith(
    (ref) async => const GitBranchCatalog(
      isRepository: true,
      current: 'main',
      branches: ['main'],
      worktreeSessionsSupported: false,
    ),
  ),
  selectedTargetProjectProvider.overrideWith(() => ValueController(_project)),
  if (demo) demoModeProvider.overrideWith(() => ValueController(true)),
];

Widget _host({
  required List<Override> overrides,
  Future<List<PendingFile>> Function()? pickFiles,
  Future<List<PendingFile>> Function()? readClipboardFiles,
}) => ProviderScope(
  overrides: overrides,
  child: MaterialApp(
    theme: buildAbTheme(),
    builder: appToastHostBuilder,
    home: PopScope(
      canPop: false,
      child: Scaffold(
        body: AbCarbonScope(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: NewSessionComposer(
              onOpenFolder: () {},
              submit: (_, {allowActiveSessions = false}) async {},
              pickFiles: pickFiles,
              readClipboardFiles: readClipboardFiles,
            ),
          ),
        ),
      ),
    ),
  ),
);

PendingFile _file(String name, {int size = 1024, bool bytes = true}) =>
    PendingFile(
      name: name,
      size: size,
      bytes: bytes ? Uint8List(size) : null,
    );

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(NewSessionComposer)));

final _attach = find.byKey(const Key('new-session-attach-button'));
final _prompt = find.byKey(const Key('new-session-prompt-field'));

VoidCallback? _sendOnPressed(WidgetTester tester) => tester
    .widget<CarbonButton>(find.byKey(const Key('new-session-send-button')))
    .onPressed;

Finder _removeButtons(String chipId) => find.descendant(
  of: find.byKey(ValueKey('attachment-chip-$chipId')),
  matching: find.byType(CarbonButton),
);

void main() {
  testWidgets('Attach files adds the picked files as chips', (tester) async {
    await tester.pumpWidget(
      _host(
        overrides: _overrides(),
        pickFiles: () async => [_file('a.txt'), _file('b.txt')],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_attach);
    await tester.pumpAndSettle();

    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('b.txt'), findsOneWidget);
    expect(find.text('1 KB'), findsNWidgets(2));
  });

  testWidgets('the demo offers no Attach', (tester) async {
    await tester.pumpWidget(_host(overrides: _overrides(demo: true)));
    await tester.pumpAndSettle();

    expect(_attach, findsNothing);
  });

  testWidgets('a too-large file shows its message and blocks Start until it '
      'is removed', (tester) async {
    await tester.pumpWidget(
      _host(
        overrides: _overrides(),
        pickFiles: () async => [
          _file(
            'big.bin',
            size: UploadService.kMaxUploadBytes + 1,
            bytes: false,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(_sendOnPressed(tester), isNotNull);

    await tester.tap(_attach);
    await tester.pumpAndSettle();

    expect(
      find.text(
        'big.bin is 21 MB. Files can be up to 20 MB; remove it to start.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(kAttachmentErrorOutlineKey), findsOneWidget);
    expect(_sendOnPressed(tester), isNull);

    await tester.tap(_removeButtons('att-0'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('new-session-attachment-error')), findsNothing);
    expect(_sendOnPressed(tester), isNotNull);
  });

  testWidgets('an eleventh file shows the cap message', (tester) async {
    // Ten chips are taller than the default surface.
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        overrides: _overrides(),
        pickFiles: () async => [for (var i = 0; i < 11; i++) _file('f$i.txt')],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_attach);
    await tester.pumpAndSettle();

    expect(find.text(kAttachmentCapMessage), findsOneWidget);
    expect(_container(tester).read(newSessionAttachmentsProvider).length, 10);
  });

  testWidgets('the drop zone names the project and the machine and is desktop '
      'only', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(_host(overrides: _overrides()));
      await tester.pumpAndSettle();

      final zone = tester.widget<ComposerDropZone>(
        find.byType(ComposerDropZone),
      );
      expect(zone.enabled, isTrue);
      expect(
        zone.hint,
        'Copied to my-repo on This machine when the session starts',
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }

    await tester.pumpWidget(_host(overrides: _overrides()));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ComposerDropZone>(find.byType(ComposerDropZone)).enabled,
      isFalse,
    );
  });

  testWidgets('copying reads its progress, offers Stop and locks the chips', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        overrides: _overrides(),
        pickFiles: () async => [_file('a.txt'), _file('b.txt')],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_attach);
    await tester.pumpAndSettle();
    expect(_removeButtons('att-0'), findsOneWidget);

    final container = _container(tester);
    container
        .read(newSessionStartProgressProvider.notifier)
        .begin(
          phase: NewSessionStartPhase.copying,
          targetId: 'p-my-repo',
          targetName: 'my-repo',
          deviceName: '',
          agentLabel: 'Claude Code',
          isolated: false,
          title: '',
        );
    container.read(newSessionStartProgressProvider.notifier).setCopyProgress(
      1,
      2,
    );
    container
        .read(newSessionCopyProgressProvider.notifier)
        .set(
          'att-0',
          const AttachProgress.tick(fileName: 'a.txt', sent: 5, total: 10),
        );
    await tester.pump();

    expect(find.text('Copying files, 1 of 2'), findsOneWidget);
    expect(find.byKey(const Key('new-session-stop-button')), findsOneWidget);
    expect(find.byKey(kAttachmentProgressRuleKey), findsOneWidget);
    expect(_removeButtons('att-0'), findsNothing);
    expect(_removeButtons('att-1'), findsNothing);
  });

  testWidgets('changing the project keeps the chips', (tester) async {
    await tester.pumpWidget(
      _host(
        overrides: _overrides(),
        pickFiles: () async => [_file('a.txt')],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_attach);
    await tester.pumpAndSettle();

    _container(tester).read(selectedTargetProjectProvider.notifier).set(_other);
    await tester.pumpAndSettle();

    expect(find.text('a.txt'), findsOneWidget);
  });

  // One test for both pastes: WindowsPasteFix.install() latches a static flag
  // while flutter_test builds a fresh FocusManager per test, so a second
  // installing test in this file would run with no handler at all.
  testWidgets('Windows Ctrl+V attaches clipboard files and otherwise pastes '
      'text once', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    // Cleared at the end of the body: the binding checks foundation debug
    // variables before any tearDown runs.
    var textReads = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.getData') {
          textReads++;
          return {'text': 'hello'};
        }
        if (call.method == 'Clipboard.hasStrings') return {'value': true};
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    WindowsPasteFix.install();
    final clipboards = [
      [
        PendingFile(
          name: 'Pasted image.png',
          size: 3,
          bytes: Uint8List(3),
          mimeType: 'image/png',
        ),
      ],
      <PendingFile>[],
    ];
    await tester.pumpWidget(
      _host(
        overrides: _overrides(),
        readClipboardFiles: () async => clipboards.removeAt(0),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_prompt);
    await tester.pumpAndSettle();

    Future<void> ctrlV() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    String text() =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;

    await ctrlV();
    expect(find.text('Pasted image.png'), findsOneWidget);
    expect(text(), isEmpty);
    expect(textReads, 0);

    await ctrlV();
    expect(text(), 'hello');
    expect(textReads, 1);
    expect(find.text('Pasted image.png'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('Ctrl+V still pastes text without reading files where attach '
        'is off (${platform.name} ${platform == TargetPlatform.windows ? "demo" : "touch"})', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') return {'text': 'hello'};
          if (call.method == 'Clipboard.hasStrings') return {'value': true};
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      var fileReads = 0;
      await tester.pumpWidget(
        _host(
          overrides: _overrides(demo: platform == TargetPlatform.windows),
          readClipboardFiles: () async {
            fileReads++;
            return <PendingFile>[];
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_prompt);
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'hello',
      );
      expect(fileReads, 0);
      expect(
        tester.widget<ComposerDropZone>(find.byType(ComposerDropZone)).enabled,
        isFalse,
      );
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
