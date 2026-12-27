// The local-bridge banner: a warning while the host restarts, an error with a
// Restart action once it gave up, a disabled "Restarting…" while the
// manual retry is in flight, and nothing the rest of the time.
import 'dart:async';

import 'package:antgrid/launcher/host_controller.dart';
import 'package:antgrid/providers/control_plane.dart'
    show hostControllerProvider;
import 'package:antgrid/providers/host_status.dart';
import 'package:antgrid/widgets/host_banner.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

class _FakeHost extends HostController {
  _FakeHost() : super(spawnHost: () async => throw UnimplementedError());

  Completer<void>? pending;
  int retries = 0;

  @override
  Future<void> retryNow() {
    retries++;
    return (pending = Completer<void>()).future;
  }
}

class _Rig {
  _Rig(this.host, this.status);
  final _FakeHost host;
  final StreamController<HostStatus> status;
}

Future<_Rig> _pump(WidgetTester tester, HostStatus? initial) async {
  final host = _FakeHost();
  // Broadcast: on a mobile platform the banner never subscribes, and closing an
  // unlistened single-subscription controller never completes.
  final status = StreamController<HostStatus>.broadcast();
  addTearDown(status.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hostControllerProvider.overrideWithValue(host),
        hostStatusProvider.overrideWith((ref) => status.stream),
      ],
      child: const Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData(size: Size(800, 600)),
          child: Column(children: [HostBanner()]),
        ),
      ),
    ),
  );
  if (initial != null) await _emit(tester, status, initial);
  return _Rig(host, status);
}

Future<void> _emit(
  WidgetTester tester,
  StreamController<HostStatus> status,
  HostStatus s,
) async {
  status.add(s);
  await tester.pump();
  await tester.pump();
}

CarbonNotification _notification(WidgetTester tester) =>
    tester.widget<CarbonNotification>(find.byType(CarbonNotification));

// A variant, not a hand-set override: flutter_test checks the foundation
// debug vars before addTearDown callbacks run, so a reset there is too late.
void _desktopTest(String description, WidgetTesterCallback body) => testWidgets(
  description,
  body,
  variant: TargetPlatformVariant.only(TargetPlatform.windows),
);

void main() {
  _desktopTest('is hidden while the host is up or idle', (tester) async {
    final rig = await _pump(tester, const HostStatus(HostPhase.up));
    expect(find.byType(CarbonNotification), findsNothing);
    expect(tester.getSize(find.byType(HostBanner)), Size.zero);
    await _emit(tester, rig.status, const HostStatus(HostPhase.idle));
    expect(find.byType(CarbonNotification), findsNothing);
  });

  _desktopTest('restarting is a warning with the attempt and no action', (
    tester,
  ) async {
    await _pump(tester, const HostStatus(HostPhase.restarting, attempt: 2));
    final n = _notification(tester);
    expect(n.kind, CarbonNotificationKind.warning);
    expect(n.title, "Antgrid's local service stopped — restarting (attempt 2)…");
    expect(n.action, isNull);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  _desktopTest('restarting omits the attempt when it is zero', (tester) async {
    await _pump(tester, const HostStatus(HostPhase.restarting));
    expect(
      _notification(tester).title,
      "Antgrid's local service stopped — restarting…",
    );
  });

  _desktopTest('failed is an error that offers Restart', (tester) async {
    await _pump(
      tester,
      const HostStatus(HostPhase.failed, detail: 'crash loop'),
    );
    final n = _notification(tester);
    expect(n.kind, CarbonNotificationKind.error);
    expect(n.title, "Antgrid's local service stopped");
    expect(find.textContaining('crash loop', findRichText: true), findsNothing);
    expect(n.action?.label, 'Restart');
  });

  _desktopTest('failed without a detail reads the same', (tester) async {
    await _pump(tester, const HostStatus(HostPhase.failed));
    expect(_notification(tester).title, "Antgrid's local service stopped");
  });

  _desktopTest(
    'Restart calls retryNow and stays up, disabled, while pending',
    (tester) async {
      final rig = await _pump(
        tester,
        const HostStatus(HostPhase.failed, detail: 'crash loop'),
      );
      await tester.tap(find.text('Restart'));
      await tester.pump();

      expect(rig.host.retries, 1);
      final n = _notification(tester);
      expect(n.action?.label, 'Restarting…');
      expect(n.action?.onPressed, isNull);

      // The phase leaves `failed` the moment the retry starts; the banner stays.
      await _emit(tester, rig.status, const HostStatus(HostPhase.starting));
      expect(find.byType(CarbonNotification), findsOneWidget);

      rig.host.pending!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byType(CarbonNotification), findsNothing);
    },
  );

  _desktopTest('a failed retry leaves the banner reflecting the status', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      const HostStatus(HostPhase.failed, detail: 'crash loop'),
    );
    await tester.tap(find.text('Restart'));
    await tester.pump();
    rig.host.pending!.completeError(StateError('nope'));
    await tester.pump();
    await tester.pump();
    expect(_notification(tester).action?.label, 'Restart');
  });

  testWidgets('is hidden on a mobile platform', (tester) async {
    await _pump(tester, const HostStatus(HostPhase.failed));
    expect(find.byType(CarbonNotification), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
