// The shared attach pipeline and its desktop entry point. What breaks silently
// here: the quoted-path insert (an unquoted path splits at the first space in
// the project directory), the app-side size cap (without it a 2 GB drop starts
// a 20 MB round trip that can only end in TOO_LARGE), and the fact that a
// failure must insert NOTHING — a half-typed path into a live agent prompt is
// worse than no attach at all.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/client_id.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/terminal_compose_drafts.dart';
import 'package:antgrid/providers/upload_target.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/terminal_service.dart';
import 'package:antgrid/services/upload_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/toast_host.dart';
import '../util/edited_image_fixtures.dart';
import 'package:antgrid/widgets/attach_progress.dart';
import 'package:antgrid/widgets/markup/image_markup_editor.dart';
import 'package:antgrid/widgets/terminal_attachment_uploader.dart';
import 'package:antgrid/widgets/terminal_drop_target.dart';
import 'package:antgrid/widgets/terminal_pending_image_card.dart';
import 'package:antgrid/widgets/terminal_quick_actions_bar.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show UploadFailure, UploadStreamResult;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:antgrid/widgets/terminal_upload_button.dart';
import 'package:antgrid/widgets/terminal_upload_strip.dart';
import 'package:antgrid/widgets/terminal_view_wrapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostty_vte_flutter/ghostty_vte_flutter.dart'
    show GhosttyTerminalView;

import '../helpers/prefs_test_mock.dart';

const _stagedPath = r'C:\proj\.antgrid\uploads\ab12cd34-a.png';

Future<String> _stagesOk({
  required String fileName,
  required Uint8List bytes,
  String? mimeType,
  void Function(int sent, int total)? onProgress,
}) async => _stagedPath;

/// An uploader wired to fakes, plus the sinks it reports through.
class _Harness {
  _Harness({UploadRunner? runner}) : runner = runner ?? _stagesOk;

  final UploadRunner runner;
  final List<String> inserted = [];
  final List<String> errors = [];
  bool serviceGone = false;
  final TerminalAttachBoard board = TerminalAttachBoard();

  /// What a view of the terminal shows; held as a mounted view holds it.
  late final ValueNotifier<AttachProgress?> progress = board.acquire('t');

  late final TerminalAttachmentUploader uploader = TerminalAttachmentUploader(
    board: board,
    boardKey: () => 't',
    resolveUpload: () => serviceGone ? null : runner,
    insert: inserted.add,
    onError: errors.add,
  );
}

/// The terminal the waiting-image tests drive, with a live PTY on the relay
/// session so a typed path really reaches the transport.
class _Rig {
  _Rig({
    required this.transport,
    required this.container,
    required this.shown,
    required this.tab,
  });

  final FakeAgentTransport transport;
  final ProviderContainer container;

  /// Unmounting the wrapper and mounting it again is what a reconnect does.
  final ValueNotifier<bool> shown;
  final ValueNotifier<TerminalTab> tab;

  TerminalAttachBoard get board => container.read(terminalAttachBoardProvider);

  Iterable<Map<String, dynamic>> get typed =>
      transport.sent.where((m) => m['type'] == 'terminal:input');
}

final _boardKey = TerminalComposeDrafts.keyFor(
  projectId: 'p',
  checkoutId: 'main',
  terminalId: 't',
);

const _pendingCopy =
    'Insert or discard the image waiting above the terminal first';

PendingTerminalImage _waitingImage(
  UploadTarget target, {
  String name = 'a.png',
  Uint8List? bytes,
}) {
  final data = bytes ?? Uint8List.fromList(const [1, 2, 3]);
  return PendingTerminalImage(
    original: data,
    originalName: name,
    bytes: data,
    fileName: name,
    sourceSize: const Size(8, 6),
    target: target,
    terminalId: 'term',
  );
}

void main() {
  group('TerminalAttachmentUploader', () {
    test('picker can finish after the terminal view is disposed', () async {
      final h = _Harness();
      final picked = Completer<void>();
      final operation = h.uploader.keepAliveDuring(() async {
        await picked.future;
        await h.uploader.attach(bytes: Uint8List(4), fileName: 'a.png');
      });
      h.uploader.dispose();
      picked.complete();
      await operation;
      expect(h.inserted, ['"$_stagedPath" ']);
      expect(h.errors, isEmpty);
      await h.uploader.attach(bytes: Uint8List(4), fileName: 'b.png');
      expect(h.inserted, hasLength(1));
    });

    test('inserts the quoted path with a trailing space on success', () async {
      final h = _Harness();
      addTearDown(h.uploader.dispose);

      await h.uploader.attach(bytes: Uint8List(4), fileName: 'a.png');

      expect(h.inserted, ['"$_stagedPath" ']);
      expect(h.errors, isEmpty);
    });

    test('rejects an oversize payload before any upload starts', () async {
      var calls = 0;
      final h = _Harness(
        runner:
            ({required fileName, required bytes, mimeType, onProgress}) async {
              calls++;
              return '/x';
            },
      );
      addTearDown(h.uploader.dispose);

      await h.uploader.attach(
        bytes: Uint8List(UploadService.kMaxUploadBytes + 1),
        fileName: 'huge.png',
      );

      expect(calls, 0);
      expect(h.inserted, isEmpty);
      expect(h.errors.single, contains('20 MB'));
      expect(h.progress.value, isNull);
    });

    test('a failed upload reports and inserts nothing', () async {
      final h = _Harness(
        runner:
            ({required fileName, required bytes, mimeType, onProgress}) async =>
                throw const UploadException('OFFLINE', ''),
      );
      addTearDown(h.uploader.dispose);

      await h.uploader.attach(bytes: Uint8List(2), fileName: 'a.png');

      expect(h.inserted, isEmpty);
      expect(h.errors.single, contains('a.png'));
      // No dead bar left over the terminal output — the snackbar says it.
      expect(h.progress.value, isNull);
    });

    test('reports OFFLINE when the checkout has no upload service', () async {
      final h = _Harness();
      addTearDown(h.uploader.dispose);
      h.serviceGone = true;

      await h.uploader.attach(bytes: Uint8List(2), fileName: 'a.png');

      expect(h.inserted, isEmpty);
      expect(h.errors.single, contains('Not connected'));
    });

    test('a second attach while one is in flight is refused as BUSY', () async {
      final gate = Completer<String>();
      final h = _Harness(
        runner: ({required fileName, required bytes, mimeType, onProgress}) =>
            gate.future,
      );
      addTearDown(h.uploader.dispose);

      final first = h.uploader.attach(bytes: Uint8List(1), fileName: 'a.png');
      await h.uploader.attach(bytes: Uint8List(1), fileName: 'b.png');
      expect(h.errors.single, contains('Too many uploads'));

      gate.complete('/staged/a.png');
      await first;
      expect(h.inserted, ['"/staged/a.png" ']);
    });

    test(
      'a view rebuilt mid-upload shows the upload its predecessor started',
      () async {
        final gate = Completer<String>();
        final inserted = <String>[];
        final board = TerminalAttachBoard();
        final first = TerminalAttachmentUploader(
          board: board,
          resolveUpload: () =>
              ({required fileName, required bytes, mimeType, onProgress}) =>
                  gate.future,
          insert: inserted.add,
          onError: (_) {},
          boardKey: () => 'p/main/a',
        );
        final firstView = board.acquire('p/main/a');

        final run = first.attach(bytes: Uint8List(1), fileName: 'a.png');
        expect(firstView.value?.phase, AttachPhase.staging);

        // The reconnect tears the first view down and builds a second.
        first.dispose();
        board.release('p/main/a');
        final secondView = board.acquire('p/main/a');
        expect(secondView.value?.phase, AttachPhase.staging);

        // The new view's own uploader must not start a second upload over it.
        final refused = <String>[];
        await TerminalAttachmentUploader(
          board: board,
          resolveUpload: () => _stagesOk,
          insert: (_) {},
          onError: refused.add,
          boardKey: () => 'p/main/a',
        ).attach(bytes: Uint8List(1), fileName: 'b.png');
        expect(refused, hasLength(1));

        gate.complete('/staged/a.png');
        await run;
        expect(inserted, ['"/staged/a.png" ']);
        expect(secondView.value?.phase, AttachPhase.done);

        await Future<void>.delayed(
          TerminalAttachmentUploader.kDoneHold +
              const Duration(milliseconds: 50),
        );
        expect(secondView.value, isNull);
      },
    );

    test('progress runs staging → sending → done and then clears', () async {
      final gate = Completer<String>();
      void Function(int, int)? tick;
      final h = _Harness(
        runner: ({required fileName, required bytes, mimeType, onProgress}) {
          tick = onProgress;
          return gate.future;
        },
      );
      addTearDown(h.uploader.dispose);

      final run = h.uploader.attach(bytes: Uint8List(1), fileName: 'a.png');
      expect(h.progress.value?.phase, AttachPhase.staging);
      // Indeterminate: a round trip has no size to report against.
      expect(h.progress.value?.fraction, isNull);

      tick!(1, 4);
      expect(h.progress.value?.phase, AttachPhase.sending);
      expect(h.progress.value?.fraction, 0.25);

      gate.complete('/staged/a.png');
      await run;
      expect(h.progress.value?.phase, AttachPhase.done);

      await Future<void>.delayed(
        TerminalAttachmentUploader.kDoneHold + const Duration(milliseconds: 50),
      );
      expect(h.progress.value, isNull);
    });
  });

  group('desktop attach affordance', () {
    Future<TerminalService> makeService(ProjectSessionMode mode) async {
      final transport = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: 'p',
        transport: transport,
        mode: mode,
        cachedSessionsStore: cache,
        onClose: () async => await transport.dispose(),
      );
      final service = TerminalService.fromSession(session);
      addTearDown(() async {
        await service.dispose();
        await session.close();
      });
      return service;
    }

    Future<void> pumpWrapper(
      WidgetTester tester,
      ProjectSessionMode mode,
    ) async {
      useInMemoryPrefs(const {});
      final prefs = await openAppSettingsPrefs();
      final service = await makeService(mode);
      final tab = TerminalTab(
        terminalId: 't',
        name: 't',
        sessionState: TerminalSessionState.running,
        type: 'agent',
        cols: 80,
        rows: 24,
        driverClientId: null,
      );
      tab.ghostty.attachExternalTransport(writeBytes: (_) => true);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clientIdProvider.overrideWith((ref) async => 'this-install'),
            agentTerminalProvider.overrideWith((ref) => null),
            appSettingsServiceProvider.overrideWith(
              () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData.dark().copyWith(
              extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
            ),
            home: Scaffold(
              body: SizedBox(
                width: 600,
                height: 400,
                child: TerminalViewWrapper(tab: tab, terminalService: service),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('absent for a LOCAL session — the agent reads the same disk', (
      tester,
    ) async {
      await pumpWrapper(tester, ProjectSessionMode.local);
      expect(find.byType(TerminalAttachOverlayButton), findsNothing);
      expect(find.byType(TerminalUploadStrip), findsNothing);
    });

    testWidgets('present for a RELAY session — the files are on the wrong '
        'machine', (tester) async {
      await pumpWrapper(tester, ProjectSessionMode.relay);
      expect(find.byType(TerminalAttachOverlayButton), findsOneWidget);
      // The strip is progress only; nothing is in flight yet.
      expect(find.byType(TerminalUploadStrip), findsNothing);
    });

    // `performTerminalDrop` is a free function, so its own tests would pass
    // just as well against a tree that never mounts the drop target at all.
    // These pin the wiring itself: without them the gesture can be deleted
    // green. Both modes, because a drop displaces no native behaviour.
    testWidgets('the drop target is mounted for a LOCAL session', (
      tester,
    ) async {
      await pumpWrapper(tester, ProjectSessionMode.local);
      expect(find.byType(TerminalDropTarget), findsOneWidget);
    });

    testWidgets('the drop target is mounted for a RELAY session', (
      tester,
    ) async {
      await pumpWrapper(tester, ProjectSessionMode.relay);
      expect(find.byType(TerminalDropTarget), findsOneWidget);
    });

    // The menu's choice has to survive the wrapper's own `_pickAndUpload`
    // plumbing: a wrapper that drops the argument would open the Files picker
    // for a Photos tap while every widget-level test stays green.
    for (final entry in {
      'Photos': AttachSource.photos,
      'Files': AttachSource.files,
    }.entries) {
      testWidgets(
        'the touch bar hands "${entry.key}" through to the picker',
        (tester) async {
          debugHasPhysicalKeyboardOverride = false;
          final sources = <AttachSource>[];
          debugPickUploadFileOverride = (source) async {
            sources.add(source);
            return null;
          };
          addTearDown(() {
            debugHasPhysicalKeyboardOverride = null;
            debugPickUploadFileOverride = null;
          });

          await pumpWrapper(tester, ProjectSessionMode.relay);

          await tester.tap(
            find.descendant(
              of: find.byType(TerminalQuickActionsBar),
              matching: find.byType(CarbonOverflowMenu),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(entry.key));
          await tester.pumpAndSettle();

          expect(sources, [entry.value]);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }
  });

  group('image waiting on the board', () {
    late UploadTarget target;

    setUp(() {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      target = UploadTarget(container, 'p', 'main');
    });

    test('refuses every other attach until the user decides', () async {
      final h = _Harness();
      addTearDown(h.uploader.dispose);
      h.board.stage('t', _waitingImage(target));

      await h.uploader.attach(bytes: Uint8List(4), fileName: 'b.png');
      await h.uploader.exclusive(() async => fail('ran under a waiting image'));

      expect(h.errors, [_pendingCopy, _pendingCopy]);
      expect(h.inserted, isEmpty);
    });

    test('holds the key itself, so no view has to', () {
      final board = TerminalAttachBoard();
      board.stage('t', _waitingImage(target));
      board.acquire('t');
      board.release('t');
      expect(board.pendingOf('t'), isNotNull);

      board.clearPending('t');
      expect(board.pendingOf('t'), isNull);
      expect(board.shownElsewhere('t', ownHolds: 0), isFalse);
    });

    test('a closed terminal takes no image back', () {
      final board = TerminalAttachBoard();
      board.stage('t', _waitingImage(target));

      board.close('t');
      // An Insert that was still uploading when the tab closed re-stages on
      // failure; the closed terminal must not keep it.
      board.stage('t', _waitingImage(target));

      expect(board.pendingOf('t'), isNull);
      expect(board.shownElsewhere('t', ownHolds: 0), isFalse);
    });

    test('takePending reserves the terminal in the same step', () async {
      final h = _Harness();
      addTearDown(h.uploader.dispose);
      final image = _waitingImage(target);
      h.board.stage('t', image);

      expect(h.board.takePending('t', Object()), same(image));
      expect(h.board.pendingOf('t'), isNull);

      // Refused as busy, not as pending: the image no longer waits, and the
      // terminal is spoken for by its Insert.
      await h.uploader.attach(bytes: Uint8List(1), fileName: 'b.png');
      expect(h.errors.single, contains('Too many uploads'));
    });

    test('takePending leaves the image waiting while an upload runs', () async {
      final gate = Completer<String>();
      final h = _Harness(
        runner: ({required fileName, required bytes, mimeType, onProgress}) =>
            gate.future,
      );
      addTearDown(h.uploader.dispose);
      final running = h.uploader.attach(bytes: Uint8List(1), fileName: 'a.png');
      h.board.stage('t', _waitingImage(target));

      expect(h.board.takePending('t', Object()), isNull);
      expect(h.board.pendingOf('t'), isNotNull);

      gate.complete('/staged/a.png');
      await running;
      expect(h.board.takePending('t', Object()), isNotNull);
    });

    test('Insert types the path and clears the card', () async {
      final h = _Harness();
      addTearDown(h.uploader.dispose);
      h.board.stage('t', _waitingImage(target));

      await h.uploader.insertPending();

      expect(h.inserted, ['"$_stagedPath" ']);
      expect(h.errors, isEmpty);
      expect(h.board.pendingOf('t'), isNull);
    });

    test('a failed Insert brings the image back with its edits', () async {
      final h = _Harness(
        runner:
            ({required fileName, required bytes, mimeType, onProgress}) async =>
                throw const UploadException('OFFLINE', ''),
      );
      addTearDown(h.uploader.dispose);
      final edited = Uint8List.fromList(const [9, 9]);
      h.board.stage(
        't',
        _waitingImage(target).withEdit(
          ImageEditResult(
            bytes: edited,
            fileName: 'a.png',
            mimeType: 'image/png',
            state: const ImageEditState(cropSrcPx: Rect.fromLTWH(0, 0, 4, 4)),
          ),
        ),
      );

      await h.uploader.insertPending();

      final back = h.board.pendingOf('t')!;
      expect(back.bytes, edited);
      expect(back.state.cropSrcPx, const Rect.fromLTWH(0, 0, 4, 4));
      expect(back.error, contains('Not connected'));
      // The card says it; a second message on top would only repeat it.
      expect(h.errors, isEmpty);
      expect(h.inserted, isEmpty);
    });

    test('an Insert whose path could not be typed does not come back', () async {
      final h = _Harness();
      final errors = <String>[];
      final uploader = TerminalAttachmentUploader(
        board: h.board,
        boardKey: () => 't',
        resolveUpload: () => _stagesOk,
        insert: (_) => throw const UploadException('NOT_TYPED', '/staged'),
        onError: errors.add,
      );
      addTearDown(uploader.dispose);
      h.board.stage('t', _waitingImage(target));

      await uploader.insertPending();

      // Re-inserting would stage the file a second time.
      expect(h.board.pendingOf('t'), isNull);
      expect(errors.single, contains('could not take its path'));
    });

    test('clearAllPending drops every waiting image', () {
      final board = TerminalAttachBoard();
      board.stage('a', _waitingImage(target));
      board.stage('b', _waitingImage(target));

      board.clearAllPending();

      expect(board.pendingOf('a'), isNull);
      expect(board.pendingOf('b'), isNull);
    });
  });

  group('pending image card (phones and tablets)', () {
    late Uint8List png;
    late Uint8List editedPng;
    var picks = 0;

    tearDown(() {
      debugHasPhysicalKeyboardOverride = null;
      debugPickUploadFileOverride = null;
      debugShowImageMarkupEditorOverride = null;
    });

    Future<_Rig> pumpRig(
      WidgetTester tester, {
      Size screen = const Size(390, 844),
      double textScale = 1,
      bool agentSurface = false,
      bool desktop = false,
      PickedUpload? pick,
    }) async {
      png = (await tester.runAsync(() => solidPng(8, 6, const Color(0xFF3366CC))))!;
      editedPng = (await tester.runAsync(
        () => solidPng(4, 4, const Color(0xFFCC3333)),
      ))!;
      picks = 0;
      debugPickUploadFileOverride = (source) async {
        picks++;
        return pick ?? PickedUpload(name: 'shot.png', bytes: png);
      };
      debugHasPhysicalKeyboardOverride = desktop;
      tester.view.physicalSize = screen;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      useInMemoryPrefs(const {});
      final prefs = await openAppSettingsPrefs();
      final transport = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: 'p',
        transport: transport,
        mode: ProjectSessionMode.relay,
        cachedSessionsStore: cache,
        onClose: () async => await transport.dispose(),
      );
      final bundle = session.servicesForCheckout('main');
      addTearDown(() async {
        await bundle.dispose();
        await session.close();
      });
      final service = bundle.terminalService;
      service.setDisplayInterest('fixture', 't');
      transport.emit('agent:status', {
        'projectId': 'p',
        'terminals': [
          {'terminalId': 't', 'name': 't', 'running': true},
        ],
      });
      await tester.pump();
      final request = transport.sent.lastWhere(
        (m) => m['type'] == 'terminal:subscribe',
      );
      transport.emit('terminal:subscribed', {
        'terminalId': 't',
        'runId': 'run',
        'attachmentId': 'attachment',
        'requestId': request['requestId'],
        'version': 2,
      });
      await tester.pump();
      transport.emit('terminal:frame', {
        'terminalId': 't',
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

      final tab = TerminalTab(
        terminalId: 't',
        name: 't',
        sessionState: TerminalSessionState.running,
        type: 'agent',
        cols: 80,
        rows: 24,
        driverClientId: null,
      );
      tab.ghostty.attachExternalTransport(writeBytes: (_) => true);
      final shown = ValueNotifier<bool>(true);
      final shownTab = ValueNotifier<TerminalTab>(tab);
      addTearDown(shown.dispose);
      addTearDown(shownTab.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            projectSessionProvider(session.projectId).overrideWith(
              (ref) => session,
            ),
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
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: shown,
                builder: (context, visible, _) => !visible
                    ? const SizedBox.shrink()
                    : ValueListenableBuilder<TerminalTab>(
                        valueListenable: shownTab,
                        builder: (context, current, _) => TerminalViewWrapper(
                          tab: current,
                          terminalService: service,
                          isAgentSurface: agentSurface,
                          readImage: () async => null,
                          readFiles: () async => const [],
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return _Rig(
        transport: transport,
        container: ProviderScope.containerOf(
          tester.element(find.byType(TerminalViewWrapper)),
        ),
        shown: shown,
        tab: shownTab,
      );
    }

    /// Probing and the upload's readiness wait run real asynchronous work that
    /// the test binding's fake clock never advances.
    Future<void> settleUntil(WidgetTester tester, bool Function() ready) async {
      final clock = Stopwatch()..start();
      while (!ready() && clock.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(ready(), isTrue, reason: 'asynchronous work did not settle');
    }

    Future<void> pickFromPhotos(WidgetTester tester) async {
      await tester.tap(
        find.descendant(
          of: find.byType(TerminalQuickActionsBar),
          matching: find.byType(CarbonOverflowMenu),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Photos'));
      await tester.pump();
    }

    Future<void> stageImage(WidgetTester tester, _Rig rig) async {
      await pickFromPhotos(tester);
      await settleUntil(tester, () => rig.board.pendingOf(_boardKey) != null);
      await tester.pumpAndSettle();
    }

    Finder cardButton(String label) => find.descendant(
      of: find.byType(TerminalPendingImageCard),
      matching: find.widgetWithText(CarbonButton, label),
    );

    ShowImageMarkupEditor editorReturning(
      ImageEditResult result, {
      void Function(Uint8List original, ImageEditState initial)? onOpen,
    }) =>
        (
          BuildContext context, {
          required Uint8List original,
          required String fileName,
          String? mimeType,
          required Size sourceSize,
          ImageEditState initial = const ImageEditState(),
        }) async {
          onOpen?.call(original, initial);
          return result;
        };

    testWidgets(
      'a Photos pick of an image waits on a card and types nothing',
      (tester) async {
        final rig = await pumpRig(tester);
        final grid = find.byType(GhosttyTerminalView);
        expect(grid, findsWidgets);
        final gridBefore = tester.getSize(grid.first);

        await stageImage(tester, rig);

        expect(find.byType(TerminalPendingImageCard), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(TerminalPendingImageCard),
            matching: find.text('shot.png'),
          ),
          findsOneWidget,
        );
        expect(rig.transport.uploadCalls, isEmpty);
        expect(rig.typed, isEmpty);
        // The card floats over the pane, so the PTY keeps its grid.
        expect(tester.getSize(grid.first), gridBefore);
        // The attach menu is disabled before any picker could open.
        expect(
          tester
              .widget<CarbonOverflowMenu>(
                find.descendant(
                  of: find.byType(TerminalQuickActionsBar),
                  matching: find.byType(CarbonOverflowMenu),
                ),
              )
              .enabled,
          isFalse,
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'Insert uploads, types "<path> " and is not refused as busy',
      (tester) async {
        final rig = await pumpRig(tester);
        await stageImage(tester, rig);

        await tester.tap(cardButton('Insert'));
        await settleUntil(tester, () => rig.transport.uploadCalls.isNotEmpty);
        final upload = rig.transport.uploadCalls.single;
        expect(upload.fileName, 'shot.png');
        expect(upload.bytes, png);
        upload.complete(
          const UploadStreamResult(
            ok: true,
            uploadId: 'u1',
            path: '/remote/u1-shot.png',
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(rig.typed.single['data'], '"/remote/u1-shot.png" ');
        expect(find.byType(TerminalPendingImageCard), findsNothing);
        expect(
          find.text('Too many uploads in progress — try again in a moment'),
          findsNothing,
        );
        expect(find.text(_pendingCopy), findsNothing);
        await tester.pump(const Duration(milliseconds: 1300));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'Insert after the view is rebuilt uploads to the captured target',
      (tester) async {
        final rig = await pumpRig(tester);
        await stageImage(tester, rig);

        rig.shown.value = false;
        await tester.pump();
        expect(find.byType(TerminalPendingImageCard), findsNothing);
        expect(rig.board.pendingOf(_boardKey), isNotNull);
        rig.shown.value = true;
        await tester.pumpAndSettle();
        expect(find.byType(TerminalPendingImageCard), findsOneWidget);

        await tester.tap(cardButton('Insert'));
        await settleUntil(tester, () => rig.transport.uploadCalls.isNotEmpty);
        final upload = rig.transport.uploadCalls.single;
        expect(upload.projectId, 'p');
        expect(upload.checkoutId, 'main');
        upload.complete(
          const UploadStreamResult(ok: true, uploadId: 'u1', path: '/r/s.png'),
        );
        await tester.pump();
        await tester.pump();

        expect(rig.typed.single['data'], '"/r/s.png" ');
        await tester.pump(const Duration(milliseconds: 1300));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'Discard uploads nothing and removes the card',
      (tester) async {
        final rig = await pumpRig(tester);
        await stageImage(tester, rig);

        await tester.tap(cardButton('Discard'));
        await tester.pump();

        expect(find.byType(TerminalPendingImageCard), findsNothing);
        expect(rig.board.pendingOf(_boardKey), isNull);
        expect(rig.transport.uploadCalls, isEmpty);
        expect(rig.typed, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'a second attach gesture while one waits is refused before the picker',
      (tester) async {
        final rig = await pumpRig(tester, agentSurface: true);
        await stageImage(tester, rig);
        expect(picks, 1);

        final attach = rig.container
            .read(terminalClipboardActionsProvider)!
            .attach()!;
        attach();
        await tester.pump();
        await tester.pump();

        expect(picks, 1);
        expect(find.text(_pendingCopy), findsOneWidget);
        expect(rig.board.pendingOf(_boardKey), isNotNull);
        expect(rig.transport.uploadCalls, isEmpty);
        await tester.pump(const Duration(seconds: 10));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'an OFFLINE failure on Insert brings the card back with the edit',
      (tester) async {
        final rig = await pumpRig(tester);
        debugShowImageMarkupEditorOverride = editorReturning(
          ImageEditResult(
            bytes: editedPng,
            fileName: 'edited.png',
            mimeType: 'image/png',
            state: const ImageEditState(cropSrcPx: Rect.fromLTWH(0, 0, 4, 4)),
          ),
        );
        await stageImage(tester, rig);
        await tester.tap(cardButton('Edit'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(TerminalPendingImageCard),
            matching: find.text('edited.png'),
          ),
          findsOneWidget,
        );

        await tester.tap(cardButton('Insert'));
        await settleUntil(tester, () => rig.transport.uploadCalls.isNotEmpty);
        final upload = rig.transport.uploadCalls.single;
        expect(upload.fileName, 'edited.png');
        expect(upload.bytes, editedPng);
        upload.fail(const UploadFailure('TRANSPORT_CLOSED'));
        await tester.pump();
        await tester.pump();

        expect(find.byType(TerminalPendingImageCard), findsOneWidget);
        expect(
          find.textContaining('Not connected to the agent'),
          findsOneWidget,
        );
        final back = rig.board.pendingOf(_boardKey)!;
        expect(back.bytes, editedPng);
        expect(back.fileName, 'edited.png');
        expect(back.state.cropSrcPx, const Rect.fromLTWH(0, 0, 4, 4));
        expect(rig.typed, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'a second Edit opens the original with the stored state',
      (tester) async {
        final rig = await pumpRig(tester);
        final opened = <({Uint8List original, ImageEditState initial})>[];
        debugShowImageMarkupEditorOverride = editorReturning(
          ImageEditResult(
            bytes: editedPng,
            fileName: 'edited.png',
            mimeType: 'image/png',
            state: const ImageEditState(cropSrcPx: Rect.fromLTWH(0, 0, 4, 4)),
          ),
          onOpen: (original, initial) =>
              opened.add((original: original, initial: initial)),
        );
        await stageImage(tester, rig);

        await tester.tap(cardButton('Edit'));
        await tester.pumpAndSettle();
        await tester.tap(cardButton('Edit'));
        await tester.pumpAndSettle();

        expect(opened, hasLength(2));
        expect(opened.last.original, png);
        expect(
          opened.last.initial.cropSrcPx,
          const Rect.fromLTWH(0, 0, 4, 4),
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'cancelling the editor keeps the image as it was',
      (tester) async {
        final rig = await pumpRig(tester);
        debugShowImageMarkupEditorOverride =
            (
              context, {
              required original,
              required fileName,
              mimeType,
              required sourceSize,
              initial = const ImageEditState(),
            }) async => null;
        await stageImage(tester, rig);

        await tester.tap(cardButton('Edit'));
        await tester.pumpAndSettle();

        expect(rig.board.pendingOf(_boardKey)!.bytes, png);
        expect(rig.board.pendingOf(_boardKey)!.fileName, 'shot.png');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'the terminal exiting releases the waiting image',
      (tester) async {
        final rig = await pumpRig(tester);
        await stageImage(tester, rig);

        rig.tab.value = rig.tab.value.copyWith(
          sessionState: TerminalSessionState.exited,
        );
        await tester.pump();
        await tester.pump();

        expect(rig.board.pendingOf(_boardKey), isNull);
        expect(find.byType(TerminalPendingImageCard), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'a non-image pick attaches at once with no card',
      (tester) async {
        final rig = await pumpRig(
          tester,
          pick: PickedUpload(
            name: 'notes.txt',
            bytes: Uint8List.fromList(utf8.encode('plain text')),
          ),
        );

        await pickFromPhotos(tester);
        await settleUntil(tester, () => rig.transport.uploadCalls.isNotEmpty);

        expect(find.byType(TerminalPendingImageCard), findsNothing);
        expect(rig.board.pendingOf(_boardKey), isNull);
        rig.transport.uploadCalls.single.complete(
          const UploadStreamResult(ok: true, uploadId: 'u1', path: '/r/n.txt'),
        );
        await tester.pump();
        await tester.pump();
        expect(rig.typed.single['data'], '"/r/n.txt" ');
        await tester.pump(const Duration(milliseconds: 1300));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'on desktop a pick attaches at once with no card',
      (tester) async {
        final rig = await pumpRig(tester, desktop: true);

        await tester.tap(
          find.descendant(
            of: find.byType(TerminalAttachOverlayButton),
            matching: find.byType(CarbonButton),
          ),
        );
        await settleUntil(tester, () => rig.transport.uploadCalls.isNotEmpty);

        expect(find.byType(TerminalPendingImageCard), findsNothing);
        expect(rig.board.pendingOf(_boardKey), isNull);
        expect(rig.transport.uploadCalls.single.fileName, 'shot.png');
        rig.transport.uploadCalls.single.complete(
          const UploadStreamResult(ok: true, uploadId: 'u1', path: '/r/s.png'),
        );
        await tester.pump();
        await tester.pump();
        expect(rig.typed.single['data'], '"/r/s.png" ');
        await tester.pump(const Duration(milliseconds: 1300));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'every card button is a 44pt target on screen at 320x568 and 2x text',
      (tester) async {
        const screen = Size(320, 568);
        final rig = await pumpRig(tester, screen: screen, textScale: 2);
        await stageImage(tester, rig);

        for (final label in ['Insert', 'Edit', 'Discard']) {
          final rect = tester.getRect(cardButton(label));
          expect(rect.width, greaterThanOrEqualTo(44), reason: label);
          expect(rect.height, greaterThanOrEqualTo(44), reason: label);
          expect(
            Offset.zero & screen,
            _contains(rect),
            reason: '$label is inside the screen',
          );
        }
        expect(
          Offset.zero & screen,
          _contains(tester.getRect(find.byType(TerminalPendingImageCard))),
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  });
}

/// Passes when the matched value is a rect lying fully inside the expected one.
Matcher _contains(Rect inner) => predicate<Rect>(
  (outer) =>
      outer.left <= inner.left &&
      outer.top <= inner.top &&
      outer.right >= inner.right &&
      outer.bottom >= inner.bottom,
  'contains $inner',
);
