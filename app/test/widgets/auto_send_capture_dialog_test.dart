import 'dart:async';

import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/providers/session_mode.dart';
import 'package:antgrid/services/upload_service.dart';
import 'package:antgrid/widgets/auto_send_capture_dialog.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/toast_host.dart';

final _bytes = Uint8List.fromList([1, 2, 3, 4]);

/// What a stand-in for the send path was asked to do.
class _Sender {
  _Sender(this._behaviour);

  final Future<bool> Function(
    void Function(int sent, int total)? onProgress,
    UploadCancelToken? token,
  )
  _behaviour;
  int calls = 0;
  UploadCancelToken? token;

  Future<bool> call({
    required BuildContext context,
    required ProviderContainer container,
    required String text,
    Uint8List? imageBytes,
    String? fileName,
    void Function(int sent, int total)? onProgress,
    UploadCancelToken? cancelToken,
  }) {
    calls++;
    token = cancelToken;
    return _behaviour(onProgress, cancelToken);
  }
}

Future<void> _open(
  WidgetTester tester,
  _Sender sender, {
  required String mode,
}) async {
  late BuildContext caller;
  late ProviderContainer container;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [activeSessionModeProvider.overrideWithValue(mode)],
      child: MaterialApp(
        theme: buildAbTheme(),
        // The indeterminate bar sweeps forever; reduced motion rests it.
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: appToastHostBuilder(context, child),
        ),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) {
              caller = context;
              container = ref.container;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    ),
  );
  unawaited(
    showAutoSendCapture(
      context: caller,
      container: container,
      text: 'look',
      imageBytes: _bytes,
      fileName: 'shot.png',
      send: sender.call,
    ),
  );
  await tester.pump();
  await tester.pump();
}

const _grace = Duration(seconds: 1);

void main() {
  testWidgets('Cancel inside the grace window aborts without sending', (
    tester,
  ) async {
    final sender = _Sender((_, _) async => true);
    await _open(tester, sender, mode: 'terminal');
    expect(find.text('Preparing to send…'), findsOneWidget);
    expect(find.bySemanticsLabel('Close'), findsNothing);

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CarbonModal), findsNothing);

    await tester.pump(_grace * 2);
    expect(sender.calls, 0);
  });

  testWidgets('a terminal upload reports progress, then Close dismisses', (
    tester,
  ) async {
    final done = Completer<bool>();
    void Function(int, int)? progress;
    final sender = _Sender((onProgress, _) {
      progress = onProgress;
      return done.future;
    });
    await _open(tester, sender, mode: 'terminal');
    await tester.pump(_grace);
    expect(sender.calls, 1);
    expect(find.text('Sending to agent…'), findsOneWidget);

    progress!(50, 100);
    await tester.pump();
    expect(find.text('Sending to agent · 50%'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);

    done.complete(true);
    await tester.pump();
    await tester.pump();
    expect(find.text('Sent to agent'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CarbonModal), findsNothing);
    // Let the done hold's timer run out after the early close.
    await tester.pump(const Duration(seconds: 2));
  });

  for (final dismiss in ['Escape', 'Back']) {
    testWidgets('$dismiss during an upload cancels it', (tester) async {
      // A real upload takes a moment to unwind after the cancel; holding the
      // send open shows the dialog waits for it instead of closing on the key.
      final settle = Completer<void>();
      final sender = _Sender((_, token) async {
        await token!.whenCancelled;
        await settle.future;
        return false;
      });
      await _open(tester, sender, mode: 'terminal');
      await tester.pump(_grace);
      expect(sender.calls, 1);

      if (dismiss == 'Escape') {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pump();
      expect(sender.token!.isCancelled, isTrue);
      expect(find.text('Cancelling…'), findsWidgets);

      // The send settling is what closes the dialog, never the key itself.
      await tester.pump();
      expect(find.byType(CarbonModal), findsOneWidget);
      settle.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byType(CarbonModal), findsNothing);
    });
  }

  testWidgets('the chat route holds its done frame, then closes', (
    tester,
  ) async {
    final sender = _Sender((_, _) async => false);
    await _open(tester, sender, mode: 'chat');
    await tester.pump(_grace);
    await tester.pump();
    expect(find.text('Added to composer'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CarbonModal), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byType(CarbonModal), findsNothing);
  });
}
