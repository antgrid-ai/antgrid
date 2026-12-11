// The chat composer's attach trigger: a Photos / Files menu on touch platforms,
// a plain Files button on desktop. The picker itself is replaced by
// debugPickUploadFileOverride, so nothing here opens a native dialog.
import 'dart:async';
import 'dart:typed_data';

import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/providers/chat_composer_drafts.dart';
import 'package:antgrid/services/clipboard_image_reader.dart';
import 'package:antgrid/widgets/composer/carbon_prompt_parts.dart';
import 'package:antgrid/widgets/markup/image_markup_editor.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show UploadFailure, UploadStreamResult;
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/services/upload_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/terminal_upload_button.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_agent_transport.dart';
import '../../helpers/prefs_test_mock.dart';
import '../../helpers/toast_host.dart';
import '../../util/edited_image_fixtures.dart';

const _sessionId = 'sess-1';

const _touch = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
const _desktop = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.macOS});

final _attachButton = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Attach file',
);

final _editButton = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Edit image',
);

final _retryButton = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Retry upload',
);

final _sendKey = find.byWidgetPredicate(
  (w) => w is CarbonComposerSendKey && w.semanticLabel == 'Send message',
);

bool _canSend(WidgetTester tester) =>
    tester.widget<CarbonComposerSendKey>(_sendKey).onPressed != null;

/// Real time, not pumped time: the image probe and thumbnail decode run on
/// engine threads, and their continuations only run once a pump flushes the
/// microtasks the fake clock holds back.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
  }
}

Future<Uint8List> _png(WidgetTester tester, {int size = 4}) async =>
    (await tester.runAsync(
      () => solidPng(size, size, const Color(0xFF336699)),
    ))!;

Future<void> _pickImage(
  WidgetTester tester,
  String name,
  Uint8List bytes,
) async {
  debugPickUploadFileOverride = (_) async =>
      PickedUpload(name: name, bytes: bytes);
  await tester.tap(_attachButton);
  await tester.pump();
  await _settle(tester);
}

List<Map<String, dynamic>> _prompts(_Rig rig) => [
  for (final m in rig.transport.sent)
    if (m['type'] == 'agent:prompt') m,
];

const _uploaded = UploadStreamResult(ok: true, path: '/up/shot.png');

typedef _EditorCall = ({
  Uint8List original,
  String fileName,
  ImageEditState initial,
});

typedef _Rig = ({FakeAgentTransport transport, ProviderContainer container});

Future<_Rig> _pumpComposer(WidgetTester tester) async {
  final rig = await _makeRig();
  await _pumpView(tester, rig.container);
  return rig;
}

/// A new [key] is a keyed remount: the incoming composer is built before the
/// outgoing one is disposed, as when a reconnect rebuilds the session's view.
Future<void> _pumpView(
  WidgetTester tester,
  ProviderContainer container, {
  Key? key,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AgentTranscriptView(key: key, sessionId: _sessionId),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<_Rig> _makeRig() async {
  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: transport,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  final container = ProviderContainer(
    overrides: [
      agentSessionStateProvider.overrideWith(
        (ref, sessionId) => Stream.value(const AgentSessionState()),
      ),
      // The picker only runs once an upload target resolves, so the focused
      // project and its session must exist.
      selectedRegistrationIdProvider.overrideWithValue('p'),
      projectSessionProvider.overrideWith((ref, id) async => session),
      agentSessionServiceProvider.overrideWithValue(
        AgentSessionService.fromSession(session),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(projectSessionProvider('p').future);
  return (transport: transport, container: container);
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(_attachButton);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    useInMemoryPrefs();
    addTearDown(() => debugPickUploadFileOverride = null);
    addTearDown(() => debugShowImageMarkupEditorOverride = null);
  });

  testWidgets(
    'on a touch platform the attach key offers Photos and Files, and Photos '
    'picks from the photo library',
    (tester) async {
      final sources = <AttachSource>[];
      debugPickUploadFileOverride = (source) async {
        sources.add(source);
        return PickedUpload(name: 'shot.png', bytes: Uint8List(8));
      };
      await _pumpComposer(tester);

      await _openMenu(tester);
      expect(find.text('Photos'), findsOneWidget);
      expect(find.text('Files'), findsOneWidget);
      expect(sources, isEmpty);

      await tester.tap(find.text('Photos'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(sources, [AttachSource.photos]);
      // The bytes are not an image, so the chip is attached at once; the
      // probe that decides between holding and uploading has not resolved.
      expect(find.textContaining('shot.png'), findsWidgets);

      await tester.pumpWidget(const SizedBox());
    },
    variant: _touch,
  );

  testWidgets(
    'an oversized pick shows the size-limit toast and attaches nothing',
    (tester) async {
      debugPickUploadFileOverride = (_) async =>
          throw const UploadException('TOO_LARGE', 'big.png');
      await _pumpComposer(tester);

      await _openMenu(tester);
      await tester.tap(find.text('Photos'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text(
          uploadErrorText(const UploadException('TOO_LARGE', ''), 'big.png'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('big.png ·'), findsNothing);

      await tester.pump(const Duration(seconds: 10));
      await tester.pumpWidget(const SizedBox());
    },
    variant: _touch,
  );

  bool menuEnabled(WidgetTester tester) => tester
      .widget<CarbonOverflowMenu>(
        find.byWidgetPredicate(
          (w) => w is CarbonOverflowMenu && w.semanticLabel == 'Attach file',
        ),
      )
      .enabled;

  testWidgets(
    'while a photo pick is still saving, the attach key is disabled and opens '
    'no second menu',
    (tester) async {
      final pending = Completer<PickedUpload?>();
      debugPickUploadFileOverride = (_) => pending.future;
      await _pumpComposer(tester);

      await _openMenu(tester);
      await tester.tap(find.text('Photos'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(menuEnabled(tester), isFalse);
      await tester.tap(_attachButton, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Photos'), findsNothing);

      pending.complete(PickedUpload(name: 'late.png', bytes: Uint8List(8)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(menuEnabled(tester), isTrue);
      expect(find.textContaining('late.png'), findsWidgets);

      await tester.pumpWidget(const SizedBox());
    },
    variant: _touch,
  );

  testWidgets(
    'a picker that throws reports it and re-enables the attach key',
    (tester) async {
      debugPickUploadFileOverride = (_) async => throw Exception('boom');
      await _pumpComposer(tester);

      await _openMenu(tester);
      await tester.tap(find.text('Photos'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Could not open the file picker'), findsOneWidget);
      expect(menuEnabled(tester), isTrue);

      await tester.pump(const Duration(seconds: 10));
      await tester.pumpWidget(const SizedBox());
    },
    variant: _touch,
  );

  testWidgets(
    'on desktop the attach key opens the Files picker directly, with no menu',
    (tester) async {
      final sources = <AttachSource>[];
      debugPickUploadFileOverride = (source) async {
        sources.add(source);
        return null;
      };
      await _pumpComposer(tester);

      await tester.tap(_attachButton);
      await tester.pump();

      expect(sources, [AttachSource.files]);
      expect(find.text('Photos'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    },
    variant: _desktop,
  );

  group('held images', () {
    testWidgets('an image pick becomes a held chip and uploads nothing', (
      tester,
    ) async {
      final rig = await _pumpComposer(tester);

      await _pickImage(tester, 'shot.png', await _png(tester));

      expect(find.text('shot.png'), findsOneWidget);
      expect(_editButton, findsOneWidget);
      expect(rig.transport.uploadCalls, isEmpty);
      expect(_canSend(tester), isTrue);

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('bytes that are not an editable image upload at once', (
      tester,
    ) async {
      final rig = await _pumpComposer(tester);

      await _pickImage(tester, 'x.pdf', Uint8List(8));

      expect(rig.transport.uploadCalls, hasLength(1));
      expect(rig.transport.uploadCalls.single.fileName, 'x.pdf');
      expect(_editButton, findsNothing);

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('an upload that finishes after a keyed remount shows as done '
        'on the composer now on screen', (tester) async {
      final rig = await _pumpComposer(tester);

      await _pickImage(tester, 'x.pdf', Uint8List(8));
      expect(rig.transport.uploadCalls, hasLength(1));
      expect(_canSend(tester), isFalse);

      await _pumpView(tester, rig.container, key: const ValueKey('remount'));
      rig.transport.uploadCalls.single.complete(
        const UploadStreamResult(ok: true, path: '/up/x.pdf'),
      );
      await _settle(tester);

      expect(find.text('x.pdf'), findsOneWidget);
      expect(_canSend(tester), isTrue);

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('paste then an immediate Enter sends nothing; the next send '
        'carries the image', (tester) async {
      final rig = await _pumpComposer(tester);
      final png = await _png(tester);
      final composer = tester.widget<RichComposer>(find.byType(RichComposer));

      composer.onImagePasted!(
        PastedImage(
          fileName: 'pasted-image.png',
          bytes: png,
          mimeType: 'image/png',
        ),
      );
      // Enter in the same frame as the paste: the probe cannot have resolved,
      // so only the chip added synchronously can make the send wait.
      composer.onSend();
      await tester.pump();
      expect(find.text('pasted-image.png'), findsOneWidget);
      expect(_prompts(rig), isEmpty);
      expect(rig.transport.uploadCalls, isEmpty);

      await _settle(tester);
      expect(_editButton, findsOneWidget);
      expect(_prompts(rig), isEmpty);

      composer.onSend();
      await _settle(tester);
      expect(rig.transport.uploadCalls, hasLength(1));
      rig.transport.uploadCalls.single.complete(
        const UploadStreamResult(ok: true, path: '/up/pasted-image.png'),
      );
      await _settle(tester);

      final prompts = _prompts(rig);
      expect(prompts, hasLength(1));
      expect(prompts.single['text'], 'Attached file: /up/pasted-image.png');

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('send uploads the held image, then sends the prompt with its '
        'path', (tester) async {
      final rig = await _pumpComposer(tester);
      final png = await _png(tester);
      rig.container
          .read(chatComposerDraftsProvider)
          .forSession(_sessionId)
          .appendText('look at this');
      await _pickImage(tester, 'shot.png', png);

      tester.widget<CarbonComposerSendKey>(_sendKey).onPressed!();
      await _settle(tester);

      expect(rig.transport.uploadCalls, hasLength(1));
      expect(rig.transport.uploadCalls.single.fileName, 'shot.png');
      expect(rig.transport.uploadCalls.single.bytes, png);
      expect(_prompts(rig), isEmpty, reason: 'nothing sends before the upload');

      rig.transport.uploadCalls.single.complete(_uploaded);
      await _settle(tester);

      final prompts = _prompts(rig);
      expect(prompts, hasLength(1));
      final text = prompts.single['text'] as String;
      expect(text, contains('look at this'));
      expect(text, endsWith('Attached file: /up/shot.png'));
      expect(find.text('shot.png'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('a failed upload sends nothing, keeps the draft and the chip, '
        'and Retry only uploads', (tester) async {
      final rig = await _pumpComposer(tester);
      final controller = rig.container
          .read(chatComposerDraftsProvider)
          .forSession(_sessionId)
        ..appendText('look at this');
      await _pickImage(tester, 'shot.png', await _png(tester));

      tester.widget<CarbonComposerSendKey>(_sendKey).onPressed!();
      await _settle(tester);
      rig.transport.uploadCalls.single.fail(const UploadFailure('TIMEOUT'));
      await _settle(tester);

      expect(_prompts(rig), isEmpty);
      expect(controller.isEmpty, isFalse);
      expect(find.textContaining('failed'), findsOneWidget);
      expect(_retryButton, findsOneWidget);
      expect(
        tester.widget<CarbonButton>(_editButton).onPressed,
        isNotNull,
        reason: 'a failed image can still be edited',
      );

      await tester.tap(_retryButton);
      await _settle(tester);
      expect(rig.transport.uploadCalls, hasLength(2));
      rig.transport.uploadCalls.last.complete(_uploaded);
      await _settle(tester);

      expect(_prompts(rig), isEmpty, reason: 'Retry does not send');
      expect(controller.isEmpty, isFalse);

      tester.widget<CarbonComposerSendKey>(_sendKey).onPressed!();
      await _settle(tester);
      expect(_prompts(rig), hasLength(1));
      expect(
        rig.transport.uploadCalls,
        hasLength(2),
        reason: 'the retried image is not uploaded a third time',
      );

      await tester.pump(const Duration(seconds: 10));
      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('a second send while the upload runs is ignored', (
      tester,
    ) async {
      final rig = await _pumpComposer(tester);
      final composer = tester.widget<RichComposer>(find.byType(RichComposer));
      await _pickImage(tester, 'shot.png', await _png(tester));

      composer.onSend();
      await _settle(tester);
      expect(_canSend(tester), isFalse);
      composer.onSend();
      await _settle(tester);

      expect(rig.transport.uploadCalls, hasLength(1));
      rig.transport.uploadCalls.single.complete(_uploaded);
      await _settle(tester);
      expect(_prompts(rig), hasLength(1));

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('Edit replaces the chip with the edited PNG and uploads it', (
      tester,
    ) async {
      final rig = await _pumpComposer(tester);
      final png = await _png(tester);
      final edited = await _png(tester, size: 2);
      const crop = Rect.fromLTWH(0, 0, 2, 2);
      final calls = <_EditorCall>[];
      ImageEditResult? answer = ImageEditResult(
        bytes: edited,
        fileName: 'photo.png',
        mimeType: 'image/png',
        state: const ImageEditState(cropSrcPx: crop),
      );
      debugShowImageMarkupEditorOverride =
          (
            context, {
            required original,
            required fileName,
            mimeType,
            required sourceSize,
            initial = const ImageEditState(),
          }) async {
            calls.add((
              original: original,
              fileName: fileName,
              initial: initial,
            ));
            return answer;
          };
      await _pickImage(tester, 'photo.jpg', png);

      // Tapping the chip itself opens the editor, as the button does.
      await tester.tap(find.text('photo.jpg'));
      await _settle(tester);

      expect(calls, hasLength(1));
      expect(identical(calls.single.original, png), isTrue);
      expect(find.text('photo.png'), findsOneWidget);
      expect(find.text('photo.jpg'), findsNothing);

      // A second Edit starts from the original with the stored edits, and a
      // cancelled one changes nothing.
      answer = null;
      await tester.tap(_editButton);
      await _settle(tester);
      expect(calls, hasLength(2));
      expect(identical(calls.last.original, png), isTrue);
      expect(calls.last.fileName, 'photo.jpg');
      expect(calls.last.initial.cropSrcPx, crop);
      expect(find.text('photo.png'), findsOneWidget);

      tester.widget<CarbonComposerSendKey>(_sendKey).onPressed!();
      await _settle(tester);
      final upload = rig.transport.uploadCalls.single;
      expect(upload.fileName, 'photo.png');
      expect(upload.mimeType, 'image/png');
      expect(upload.bytes, edited);

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('cancelling the editor keeps the original', (tester) async {
      final rig = await _pumpComposer(tester);
      final png = await _png(tester);
      var opened = 0;
      debugShowImageMarkupEditorOverride =
          (
            context, {
            required original,
            required fileName,
            mimeType,
            required sourceSize,
            initial = const ImageEditState(),
          }) async {
            opened++;
            return null;
          };
      await _pickImage(tester, 'photo.jpg', png);

      await tester.tap(_editButton);
      await _settle(tester);

      expect(opened, 1);
      expect(find.text('photo.jpg'), findsOneWidget);
      tester.widget<CarbonComposerSendKey>(_sendKey).onPressed!();
      await _settle(tester);
      expect(rig.transport.uploadCalls.single.bytes, png);
      expect(rig.transport.uploadCalls.single.fileName, 'photo.jpg');

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('a remounted composer keeps the held chip and its edits', (
      tester,
    ) async {
      final rig = await _pumpComposer(tester);
      final png = await _png(tester);
      const crop = Rect.fromLTWH(0, 0, 2, 2);
      ImageEditState? seen;
      var returnResult = true;
      debugShowImageMarkupEditorOverride =
          (
            context, {
            required original,
            required fileName,
            mimeType,
            required sourceSize,
            initial = const ImageEditState(),
          }) async {
            seen = initial;
            if (!returnResult) return null;
            return ImageEditResult(
              bytes: original,
              fileName: 'photo.png',
              mimeType: 'image/png',
              state: const ImageEditState(cropSrcPx: crop),
            );
          };
      await _pickImage(tester, 'photo.jpg', png);
      await tester.tap(_editButton);
      await _settle(tester);

      await tester.pumpWidget(const SizedBox());
      await _pumpView(tester, rig.container);
      await _settle(tester);

      expect(find.text('photo.png'), findsOneWidget);
      expect(rig.transport.uploadCalls, isEmpty);
      returnResult = false;
      await tester.tap(_editButton);
      await _settle(tester);
      expect(seen?.cropSrcPx, crop);

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);

    testWidgets('past the held-bytes cap the next image uploads at once', (
      tester,
    ) async {
      final rig = await _pumpComposer(tester);
      final png = await _png(tester);
      // Bytes after a PNG's end marker are ignored by the decoder, which
      // makes a decodable image of any size.
      Uint8List big() {
        final bytes = Uint8List(19 * 1024 * 1024);
        bytes.setRange(0, png.length, png);
        return bytes;
      }

      for (var i = 1; i <= 3; i++) {
        await _pickImage(tester, 'big$i.png', big());
      }
      expect(_editButton, findsNWidgets(3));
      expect(rig.transport.uploadCalls, isEmpty);

      await _pickImage(tester, 'big4.png', big());

      expect(rig.transport.uploadCalls, hasLength(1));
      expect(rig.transport.uploadCalls.single.fileName, 'big4.png');
      expect(_editButton, findsNWidgets(3));

      await tester.pumpWidget(const SizedBox());
    }, variant: _desktop);
  });
}
