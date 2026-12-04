// The terminal's keyboard chords, pinned per platform. Two things are easy to
// break here and invisible when they are: Ghostty's Dart shim silently encodes
// NOTHING for Alt+<printable>, and an over-eager paste interception swallows the
// chord an agent CLI binds for itself (Claude Code's paste-image is ctrl+v
// everywhere except Windows/WSL, where it is alt+v).
import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/client_id.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/terminal_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import '../helpers/fake_agent_transport.dart';
import 'package:antgrid/widgets/clipboard_image.dart';
import 'package:antgrid/widgets/terminal_view_wrapper.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show UploadStreamResult;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostty_vte_flutter/ghostty_vte_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/toast_host.dart';

const int _esc = 0x1B;
const int _ctrlV = 0x16;

Future<TerminalService> _makeService(
  void Function(Future<void> Function()) registerTearDown, {
  ProjectSessionMode mode = ProjectSessionMode.local,
  void Function(FakeAgentTransport transport)? onTransport,
}) async {
  final transport = FakeAgentTransport();
  onTransport?.call(transport);
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: transport,
    mode: mode,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  // Through the checkout bundle, not a bare `TerminalService.fromSession`: the
  // wrapper resolves its uploader from this terminal's own checkout, so an
  // image paste only has somewhere to go once that bundle exists.
  final bundle = session.servicesForCheckout('main');
  registerTearDown(() async {
    await bundle.dispose();
    await session.close();
  });
  return bundle.terminalService;
}

Widget _wrap(
  Widget child, {
  required SharedPreferencesWithCache prefs,
  required ProjectSession session,
}) => ProviderScope(
  overrides: [
    projectSessionProvider(session.projectId).overrideWith((ref) => session),
    clientIdProvider.overrideWith((ref) async => 'this-install'),
    agentTerminalProvider.overrideWith((ref) => null),
    appSettingsServiceProvider.overrideWith(
      () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
    ),
  ],
  child: MaterialApp(
    builder: appToastHostBuilder,
    theme: ThemeData.dark().copyWith(
      extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
    ),
    home: Scaffold(body: child),
  ),
);

/// `testWidgets` with the platform override restored in a `finally`.
///
/// Resetting it on the body's last line instead leaks the override into every
/// later test the moment one expectation fails, and `addTearDown` is too late:
/// flutter_test asserts the foundation debug vars are unset while the body's
/// stack is still unwinding, before any tear-down runs.
void _platformTestWidgets(
  String description,
  TargetPlatform platform,
  WidgetTesterCallback body,
) {
  testWidgets(description, (tester) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Pumps a focused terminal and returns the byte sink its engine writes to —
  /// the same external transport the real `TerminalService` attaches, so both
  /// the wrapper's interceptions and the engine's own encoding land in it.
  Future<List<int>> pumpTerminal(
    WidgetTester tester,
    String tabId, {
    String? clipboardText,
    String tabType = 'service',
    ProjectSessionMode mode = ProjectSessionMode.local,
    Future<ClipboardImage?> Function()? readImage,
    Future<List<Uri>> Function()? readFiles,
    ValueNotifier<TerminalTab?>? shownTab,
    void Function(FakeAgentTransport transport)? onTransport,
  }) async {
    final written = <int>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? <String, dynamic>{'text': clipboardText ?? ''}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    useInMemoryPrefs(const {});
    final prefs = await openAppSettingsPrefs();
    final service = await _makeService(
      addTearDown,
      mode: mode,
      onTransport: onTransport,
    );
    if (mode == ProjectSessionMode.relay) {
      final transport = service.session.transport as FakeAgentTransport;
      service.setDisplayInterest('input-fixture', tabId);
      transport.emit('agent:status', {
        'projectId': 'p',
        'terminals': [
          {'terminalId': tabId, 'name': tabId, 'running': true},
        ],
      });
      await tester.pump();
      final request = transport.sent.lastWhere(
        (m) => m['type'] == 'terminal:subscribe',
      );
      transport.emit('terminal:subscribed', {
        'terminalId': tabId,
        'runId': 'run',
        'attachmentId': 'attachment',
        'requestId': request['requestId'],
        'version': 2,
      });
      await tester.pump();
      transport.emit('terminal:frame', {
        'terminalId': tabId,
        'runId': 'run',
        'attachmentId': 'attachment',
        'version': 2,
        'sequence': 1,
        'revision': 1,
        'cols': 80,
        'rows': 24,
        'ansi': '',
        'syncTimedOut': false,
        'history': {
          'epoch': 1,
          'firstRowId': 0,
          'nextRowId': 0,
          'status': 'recording',
        },
      });
      await tester.pump();
    }
    final tab = TerminalTab(
      terminalId: tabId,
      name: tabId,
      sessionState: TerminalSessionState.running,
      type: tabType,
      cols: 80,
      rows: 24,
      driverClientId: null,
    );
    tab.ghostty.attachExternalTransport(
      writeBytes: (bytes) {
        written.addAll(bytes);
        return true;
      },
    );

    Widget pane(TerminalTab current) => TerminalViewWrapper(
      tab: current,
      terminalService: service,
      readImage: readImage ?? () async => null,
      readFiles: readFiles ?? () async => [],
    );
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 600,
          height: 400,
          child: shownTab == null
              ? pane(tab)
              : ValueListenableBuilder<TerminalTab?>(
                  valueListenable: shownTab,
                  builder: (_, current, _) => pane(current ?? tab),
                ),
        ),
        prefs: prefs,
        session: service.session,
      ),
    );
    await tester.pumpAndSettle();
    return written;
  }

  Future<void> chord(
    WidgetTester tester,
    List<LogicalKeyboardKey> modifiers,
    LogicalKeyboardKey key, {
    String? character,
  }) async {
    for (final m in modifiers) {
      await tester.sendKeyDownEvent(m);
    }
    await tester.sendKeyDownEvent(key, character: character);
    await tester.sendKeyUpEvent(key);
    for (final m in modifiers.reversed) {
      await tester.sendKeyUpEvent(m);
    }
    await tester.pumpAndSettle();
  }

  _platformTestWidgets(
    'Windows: Alt+V reaches the PTY as an ESC-prefixed chord',
    TargetPlatform.windows,
    (tester) async {
      final written = await pumpTerminal(tester, 't-alt-v');
      await chord(
        tester,
        [LogicalKeyboardKey.altLeft],
        LogicalKeyboardKey.keyV,
        character: 'v',
      );

      expect(written, [_esc, 0x76]);
    },
  );

  _platformTestWidgets(
    'Windows: AltGr (Ctrl+Alt) is not hijacked as a meta chord',
    TargetPlatform.windows,
    (tester) async {
      final written = await pumpTerminal(tester, 't-altgr');
      await chord(
        tester,
        [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altLeft],
        LogicalKeyboardKey.keyV,
        character: 'v',
      );

      expect(written, isNot(contains(_esc)));
    },
  );

  _platformTestWidgets(
    'macOS: Option+V is left alone so it can still compose',
    TargetPlatform.macOS,
    (tester) async {
      final written = await pumpTerminal(tester, 't-option-v');
      await chord(
        tester,
        [LogicalKeyboardKey.altLeft],
        LogicalKeyboardKey.keyV,
        character: '√',
      );

      expect(written, isNot(contains(_esc)));
    },
  );

  _platformTestWidgets(
    'Linux: bare Ctrl+V reaches the PTY as ^V, not a text paste',
    TargetPlatform.linux,
    (tester) async {
      final written = await pumpTerminal(tester, 't-linux-ctrl-v');
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyV);

      expect(written, [_ctrlV]);
    },
  );

  _platformTestWidgets(
    'Linux: Ctrl+Shift+V pastes the clipboard',
    TargetPlatform.linux,
    (tester) async {
      final written = await pumpTerminal(
        tester,
        't-linux-paste',
        clipboardText: 'hi',
      );
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.shiftLeft,
      ], LogicalKeyboardKey.keyV);

      expect(String.fromCharCodes(written), 'hi');
    },
  );

  _platformTestWidgets(
    'Windows: Ctrl+V still pastes the clipboard, and sends no ^V',
    TargetPlatform.windows,
    (tester) async {
      final written = await pumpTerminal(
        tester,
        't-win-paste',
        clipboardText: 'hi',
      );
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyV);

      expect(String.fromCharCodes(written), 'hi');
      expect(written, isNot(contains(_ctrlV)));
    },
  );
  _platformTestWidgets(
    'Ctrl+C with a running agent is swallowed, never a SIGINT',
    TargetPlatform.windows,
    (tester) async {
      final written = await pumpTerminal(tester, 't-agent-c', tabType: 'agent');
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyC);

      expect(written, isEmpty);
    },
  );

  for (final mode in ProjectSessionMode.values) {
    _platformTestWidgets(
      'Windows: $mode multiline clipboard paste follows the guest paste mode',
      TargetPlatform.windows,
      (tester) async {
        final lines = List.generate(
          40,
          (i) =>
              'Line $i: preserve this entire paragraph, including Unicode €.',
        );
        final clipboard = '${lines.join('\r\n')}\r\n';
        final body = lines.join('\r');
        expect(utf8.encode(body).length, greaterThan(1024));
        final written = await pumpTerminal(
          tester,
          't-paste-$mode',
          mode: mode,
          clipboardText: clipboard,
        );
        final engine = tester
            .widget<GhosttyTerminalView>(find.byType(GhosttyTerminalView))
            .controller;
        engine.appendOutputBytes(utf8.encode('\x1b[?2004h'));
        await chord(tester, [
          LogicalKeyboardKey.controlLeft,
        ], LogicalKeyboardKey.keyV);
        expect(utf8.decode(written), '\x1b[200~$body\x1b[201~');

        written.clear();
        engine.appendOutputBytes(utf8.encode('\x1b[?2004l'));
        await chord(tester, [
          LogicalKeyboardKey.controlLeft,
        ], LogicalKeyboardKey.keyV);
        expect(utf8.decode(written), body);
      },
    );
  }

  _platformTestWidgets(
    'Windows: clipboard text cannot close bracketed paste early',
    TargetPlatform.windows,
    (tester) async {
      final written = await pumpTerminal(
        tester,
        't-paste-delimiter',
        clipboardText: 'before\x1b[201~\r\nafter',
      );
      final engine = tester
          .widget<GhosttyTerminalView>(find.byType(GhosttyTerminalView))
          .controller;
      engine.appendOutputBytes(utf8.encode('\x1b[?2004h'));
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyV);
      expect(utf8.decode(written), '\x1b[200~before[201~\rafter\x1b[201~');
    },
  );

  _platformTestWidgets(
    'Ctrl+C in a plain shell still reaches the PTY as ^C',
    TargetPlatform.windows,
    (tester) async {
      final written = await pumpTerminal(tester, 't-shell-c');
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyC);

      expect(written, [0x03]);
    },
  );

  _platformTestWidgets(
    'iOS: Cmd+V pastes — an iPad keyboard has no Ctrl+V paste',
    TargetPlatform.iOS,
    (tester) async {
      final written = await pumpTerminal(
        tester,
        't-ios-paste',
        clipboardText: 'hi',
      );
      await chord(tester, [
        LogicalKeyboardKey.metaLeft,
      ], LogicalKeyboardKey.keyV);

      expect(String.fromCharCodes(written), 'hi');
    },
  );

  _platformTestWidgets(
    'iOS: Option+V composes rather than sending an ESC chord',
    TargetPlatform.iOS,
    (tester) async {
      final written = await pumpTerminal(tester, 't-ios-option-v');
      await chord(
        tester,
        [LogicalKeyboardKey.altLeft],
        LogicalKeyboardKey.keyV,
        character: '√',
      );

      expect(written, isNot(contains(_esc)));
    },
  );

  ClipboardImage anImage() => ClipboardImage(
    fileName: 'pasted.png',
    mimeType: 'image/png',
    bytes: Uint8List.fromList(const [1, 2, 3]),
  );

  _platformTestWidgets(
    'relay: an image on the clipboard is uploaded and its host path typed',
    TargetPlatform.windows,
    (tester) async {
      late FakeAgentTransport transport;
      final written = await pumpTerminal(
        tester,
        't-relay-image',
        clipboardText: 'hi',
        mode: ProjectSessionMode.relay,
        readImage: () async => anImage(),
        onTransport: (t) => transport = t,
      );
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyV);

      // Readiness awaits stream cancellation, which completes outside the
      // widget binding's fake async zone.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(transport.uploadCalls, hasLength(1));
      final upload = transport.uploadCalls.single;
      expect(upload.fileName, 'pasted.png');
      expect(upload.bytes, hasLength(3));

      upload.progress(3, 3);
      await tester.pump();
      upload.complete(
        const UploadStreamResult(
          ok: true,
          uploadId: 'u1',
          path: r'C:\proj\.antgrid\uploads\u1-pasted.png',
        ),
      );
      await tester.pump();

      final input = transport.sent.firstWhere(
        (m) => m['type'] == 'terminal:input',
      );
      expect(input['data'], r'"C:\proj\.antgrid\uploads\u1-pasted.png" ');
      // The image displaced the text paste entirely, and the chord was still
      // consumed — no `hi`, and no ^V.
      expect(written, isEmpty);
      await tester.pump(const Duration(milliseconds: 1300));
    },
  );

  Future<void> flushUntil(WidgetTester tester, bool Function() ready) async {
    final clock = Stopwatch()..start();
    while (!ready() && clock.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(ready(), isTrue, reason: 'asynchronous file upload did not settle');
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.macOS]) {
    _platformTestWidgets(
      '$platform: text paste works while a remote attachment is uploading',
      platform,
      (tester) async {
        var containsImage = true;
        late FakeAgentTransport transport;
        final written = await pumpTerminal(
          tester,
          'upload-and-text',
          mode: ProjectSessionMode.relay,
          clipboardText: 'describe this image',
          readImage: () async => containsImage ? anImage() : null,
          onTransport: (t) => transport = t,
        );
        final modifier = platform == TargetPlatform.macOS
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await chord(tester, [modifier], LogicalKeyboardKey.keyV);
        await flushUntil(tester, () => transport.uploadCalls.isNotEmpty);
        expect(written, isEmpty);

        containsImage = false;
        await chord(tester, [modifier], LogicalKeyboardKey.keyV);
        expect(utf8.decode(written), 'describe this image');
        expect(
          find.text('Too many uploads in progress — try again in a moment'),
          findsNothing,
        );
        expect(transport.uploadCalls, hasLength(1));
        expect(
          transport.sent.where((m) => m['type'] == 'terminal:input'),
          isEmpty,
        );

        containsImage = true;
        await chord(tester, [modifier], LogicalKeyboardKey.keyV);
        expect(transport.uploadCalls, hasLength(1));
        expect(
          find.text('Too many uploads in progress — try again in a moment'),
          findsOneWidget,
        );
        expect(utf8.decode(written), 'describe this image');

        transport.uploadCalls.single.complete(
          const UploadStreamResult(
            ok: true,
            uploadId: 'image',
            path: '/remote/pasted.png',
          ),
        );
        await tester.pump();
        expect(
          transport.sent
              .where((m) => m['type'] == 'terminal:input')
              .single['data'],
          '"/remote/pasted.png" ',
        );
        await tester.pump(const Duration(milliseconds: 1300));
      },
    );

    _platformTestWidgets(
      '$platform: copied files upload once in order to the original terminal',
      platform,
      (tester) async {
        final directory = Directory.systemTemp.createTempSync('paste-keys-');
        addTearDown(() => directory.deleteSync(recursive: true));
        final image = File('${directory.path}/copied image.jpg')
          ..writeAsBytesSync([255, 216, 42]);
        final text = File('${directory.path}/notes.txt')
          ..writeAsBytesSync([65, 66]);
        final files = Completer<List<Uri>>();
        final shownTab = ValueNotifier<TerminalTab?>(null);
        addTearDown(shownTab.dispose);
        var reads = 0;
        var imageReads = 0;
        late FakeAgentTransport transport;
        final written = await pumpTerminal(
          tester,
          'original',
          mode: ProjectSessionMode.relay,
          clipboardText: image.path,
          readFiles: () {
            reads++;
            return files.future;
          },
          readImage: () async {
            imageReads++;
            return anImage();
          },
          shownTab: shownTab,
          onTransport: (t) => transport = t,
        );
        final modifier = platform == TargetPlatform.macOS
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await chord(tester, [modifier], LogicalKeyboardKey.keyV);
        await chord(tester, [modifier], LogicalKeyboardKey.keyV);
        expect(
          reads,
          2,
          reason: 'each paste detects whether the clipboard is an attachment',
        );
        files.complete([image.uri, text.uri]);
        await flushUntil(tester, () => transport.uploadCalls.length == 1);
        expect(transport.uploadCalls.single.bytes, [255, 216, 42]);
        expect(transport.uploadCalls.single.fileName, 'copied image.jpg');

        final other = TerminalTab(
          terminalId: 'other',
          name: 'other',
          type: 'service',
        );
        addTearDown(other.ghostty.dispose);
        shownTab.value = other;
        await tester.pump();
        transport.uploadCalls.first.complete(
          const UploadStreamResult(
            ok: true,
            uploadId: 'first',
            path: '/remote/copied image.jpg',
          ),
        );
        await flushUntil(tester, () => transport.uploadCalls.length == 2);
        expect(transport.uploadCalls.last.bytes, [65, 66]);
        expect(transport.uploadCalls.last.fileName, 'notes.txt');
        transport.uploadCalls.last.complete(
          const UploadStreamResult(
            ok: true,
            uploadId: 'second',
            path: '/remote/notes.txt',
          ),
        );
        await flushUntil(
          tester,
          () =>
              transport.sent
                  .where((m) => m['type'] == 'terminal:input')
                  .length ==
              2,
        );
        final inputs = transport.sent.where(
          (m) => m['type'] == 'terminal:input',
        );
        expect(inputs.map((m) => m['terminalId']), ['original', 'original']);
        expect(inputs.map((m) => m['data']), [
          '"/remote/copied image.jpg" ',
          '"/remote/notes.txt" ',
        ]);
        expect(transport.uploadCalls.map((u) => u.checkoutId), [
          'main',
          'main',
        ]);
        expect(imageReads, 0);
        expect(written, isEmpty);
        await tester.pump(const Duration(milliseconds: 1300));
      },
    );
  }

  _platformTestWidgets(
    'relay: a text-only clipboard still pastes text',
    TargetPlatform.windows,
    (tester) async {
      final written = await pumpTerminal(
        tester,
        't-relay-text',
        clipboardText: 'hi',
        mode: ProjectSessionMode.relay,
        readImage: () async => null,
      );
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyV);

      expect(String.fromCharCodes(written), 'hi');
      expect(written, isNot(contains(_ctrlV)));
    },
  );

  _platformTestWidgets(
    'relay: a failed file probe consumes paste and allows a later retry',
    TargetPlatform.windows,
    (tester) async {
      var reads = 0;
      final written = await pumpTerminal(
        tester,
        'failed-file-read',
        mode: ProjectSessionMode.relay,
        clipboardText: 'text fallback',
        readFiles: () async {
          if (reads++ == 0) throw StateError('clipboard owner disappeared');
          return [];
        },
      );
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyV);
      expect(written, isEmpty);
      expect(
        find.text('Could not read files from the clipboard'),
        findsOneWidget,
      );
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyV);
      expect(utf8.decode(written), 'text fallback');
    },
  );

  _platformTestWidgets(
    'local: an image on the clipboard is left to the agent CLI',
    TargetPlatform.windows,
    (tester) async {
      // The local agent reads the host clipboard itself and gets a native
      // attachment; intercepting would hand it a path instead.
      var probed = false;
      late FakeAgentTransport transport;
      final written = await pumpTerminal(
        tester,
        't-local-image',
        clipboardText: 'hi',
        readFiles: () async =>
            throw StateError('local paste must not probe files'),
        readImage: () async {
          probed = true;
          return anImage();
        },
        onTransport: (t) => transport = t,
      );
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyV);

      expect(probed, isFalse);
      expect(String.fromCharCodes(written), 'hi');
      expect(transport.uploadCalls, isEmpty);
    },
  );

  _platformTestWidgets(
    'Linux: a composed AltGr glyph is not ESC-prefixed',
    TargetPlatform.linux,
    (tester) async {
      // X11 reports AltGr as a bare right-Alt (no Ctrl), so the Ctrl guard
      // cannot see it — the non-ASCII result is what marks it as composed.
      final written = await pumpTerminal(tester, 't-linux-altgr');
      await chord(
        tester,
        [LogicalKeyboardKey.altRight],
        LogicalKeyboardKey.keyE,
        character: '€',
      );

      expect(written, isNot(contains(_esc)));
    },
  );

  _platformTestWidgets(
    'Windows: an injected Ctrl+V still pastes when the embedder '
    'de-synchronizes Ctrl mid-chord',
    TargetPlatform.windows,
    (tester) async {
      // Windows clipboard history (Win+V) pastes by injecting Ctrl+V with no
      // scancode, which sets VK_CONTROL but not VK_LCONTROL. Flutter's Windows
      // embedder re-syncs the SIDED modifiers on every key event, decides the
      // Ctrl it just delivered is not down, and synthesizes an up for it BEFORE
      // the V — then a down again after it. Measured on Flutter 3.44 /
      // Windows 11; without the wrapper's own view of the chord this pasted
      // nothing and typed a bare `v` into the agent.
      final written = await pumpTerminal(
        tester,
        't-injected-paste',
        clipboardText: 'pasted',
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      _synthesizedControl(ui.KeyEventType.up);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV, character: 'v');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      _synthesizedControl(ui.KeyEventType.down);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(String.fromCharCodes(written), 'pasted');
    },
  );

  _platformTestWidgets(
    'Windows: after an injected paste, a later bare C is not swallowed as '
    'Ctrl+C and a later bare V does not re-paste',
    TargetPlatform.windows,
    (tester) async {
      // Regression test: the injected chord above sets
      // `_realModifierState[control] = true` to let its own paste through,
      // but nothing cleared it afterward — no real Ctrl key-up ever comes for
      // a key that was never physically pressed. Ctrl then read as
      // permanently held for the rest of the focus session: every later bare
      // C misread as Ctrl+C (swallowed as the agent-SIGINT shield, never
      // reaching the PTY) and every later bare V kept re-pasting instead of
      // typing.
      //
      // The embedder's resync runs on EVERY key event, not just the injected
      // one — so `_synthesizedControl` brackets each subsequent bare key too,
      // mirroring what a real machine does: a corrective up right before the
      // key (GetKeyState finally catching HardwareKeyboard up on the Ctrl
      // that was never really held) and a corrective down right after (the
      // same resync overshooting again the moment the key's own down/up pair
      // lands, exactly as it did around the injected V below). Without that
      // second bracket this test would pass even unfixed: a plain, un-synced
      // bare keydown leaves `HardwareKeyboard.isControlPressed` at whatever
      // the injected chord last set it to (true, from the down-after-V step)
      // and reads the chord AS Ctrl+held from THAT alone — never exercising
      // the mirror this fix is actually about. No trailing real Ctrl key-up
      // anywhere in this test, deliberately: on the real bug this is
      // reproducing, one never comes.
      final written = await pumpTerminal(
        tester,
        't-injected-paste-then-bare-keys',
        tabType: 'agent',
        clipboardText: 'pasted',
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      _synthesizedControl(ui.KeyEventType.up);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV, character: 'v');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      _synthesizedControl(ui.KeyEventType.down);
      await tester.pumpAndSettle();
      expect(String.fromCharCodes(written), 'pasted');

      written.clear();
      _synthesizedControl(ui.KeyEventType.up);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC, character: 'c');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
      _synthesizedControl(ui.KeyEventType.down);
      await tester.pumpAndSettle();
      expect(written, [
        0x63,
      ], reason: 'a bare c must reach the PTY, not be swallowed as Ctrl+C');

      written.clear();
      _synthesizedControl(ui.KeyEventType.up);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV, character: 'v');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      _synthesizedControl(ui.KeyEventType.down);
      await tester.pumpAndSettle();
      expect(written, [
        0x76,
      ], reason: 'a bare v must type, not re-paste the clipboard');
    },
  );

  _platformTestWidgets(
    'Windows: a numpad key with NumLock off reaches the PTY',
    TargetPlatform.windows,
    (tester) async {
      // No character metadata is exactly what NumLock-off looks like, and
      // Ghostty's shim resolves a numpad key to neither a key enum nor
      // printable text — so before this the whole numpad wrote nothing at all.
      final written = await pumpTerminal(tester, 't-numpad-navigation');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.numpad4);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.numpad4);
      await tester.pumpAndSettle();

      // Left arrow, DECCKM off.
      expect(written, [_esc, 0x5B, 0x44]);
    },
  );

  _platformTestWidgets(
    'Windows: a Ctrl the wrapper never saw pressed still counts as held',
    TargetPlatform.windows,
    (tester) async {
      // The mirror is three-valued for this case: Ctrl-clicking into the
      // terminal while already holding Ctrl leaves it with no real event for
      // that key, so it must defer to `HardwareKeyboard` rather than call the
      // chord released and eat the paste.
      final written = await pumpTerminal(
        tester,
        't-ctrl-before-focus',
        clipboardText: 'deferred',
      );

      // A synthesized down is how the framework reports a modifier it caught up
      // on rather than saw pressed, so it updates `HardwareKeyboard` while the
      // mirror deliberately learns nothing from it.
      _synthesizedControl(ui.KeyEventType.down);
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV, character: 'v');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      _synthesizedControl(ui.KeyEventType.up);
      await tester.pumpAndSettle();

      expect(String.fromCharCodes(written), 'deferred');
    },
  );
}

/// Dispatches the synthesized Ctrl event Flutter's Windows embedder emits when
/// it re-synchronizes modifier state. `KeyEventSimulator` only produces real
/// events, and the whole point of the case under test is that these are not.
///
/// `keyEventManager` is the only door a synthesized event can come through —
/// its replacement (`HardwareKeyboard.addHandler`) receives events rather than
/// injecting them, and updating `HardwareKeyboard` alone would never reach the
/// focus-manager handler under test.
// ignore: deprecated_member_use
void _synthesizedControl(ui.KeyEventType type) {
  // ignore: deprecated_member_use
  ServicesBinding.instance.keyEventManager.handleKeyData(
    ui.KeyData(
      timeStamp: Duration.zero,
      type: type,
      physical: PhysicalKeyboardKey.controlLeft.usbHidUsage,
      logical: LogicalKeyboardKey.controlLeft.keyId,
      character: null,
      synthesized: true,
    ),
  );
}
