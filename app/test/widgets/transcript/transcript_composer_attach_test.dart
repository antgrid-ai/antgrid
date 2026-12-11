// The chat composer's attach trigger: a Photos / Files menu on touch platforms,
// a plain Files button on desktop. The picker itself is replaced by
// debugPickUploadFileOverride, so nothing here opens a native dialog.
import 'dart:async';
import 'dart:typed_data';

import 'package:antgrid/project/project_session.dart';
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

const _sessionId = 'sess-1';

const _touch = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
const _desktop = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.macOS});

final _attachButton = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Attach file',
);

Future<void> _pumpComposer(WidgetTester tester) async {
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
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: const Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
      ),
    ),
  );
  await tester.pump();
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
      // The chip reads "shot.png · uploading…" while the fake upload pends.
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
}
