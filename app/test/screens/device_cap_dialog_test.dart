import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:antgrid/billing/pricing_visibility.dart';
import 'package:antgrid/providers/device_provisioning.dart';
import 'package:antgrid/providers/provisioning_coordinator.dart';
import 'package:antgrid/screens/device_cap_dialog.dart';
import 'package:antgrid/services/devices_api.dart';
import 'package:antgrid/services/keychain_device_store.dart';
import 'package:antgrid/services/provisioning_coordinator.dart';

class _FailingProvisioning extends Fake implements ProvisioningCoordinator {
  int calls = 0;

  @override
  Future<DeviceRecord> retryCurrentUser() async {
    calls++;
    throw StateError('keychain');
  }
}

DeviceCapInfo _info() => DeviceCapInfo(
  message:
      'Device limit reached (10/10). Remove a device to register this one.',
  kind: DeviceCapKind.appDevice,
  limit: 10,
  devices: [
    CappedDevice(id: 'd1', deviceId: 'uuid-aaa', displayName: 'Old laptop'),
    CappedDevice(id: 'd2', deviceId: 'uuid-bbb', displayName: 'Spare phone'),
  ],
);

DeviceCapInfo _workerInfo({int devices = 2}) => DeviceCapInfo(
  message: 'Machine limit reached (1/1). Sign out a machine to add this one.',
  kind: DeviceCapKind.worker,
  limit: 1,
  devices: [
    for (var i = 0; i < devices; i++)
      CappedDevice(
        id: 'w$i',
        deviceId: 'uuid-worker-$i',
        displayName: 'Build box $i',
      ),
  ],
);

Future<void> _pump(
  WidgetTester tester, {
  List<Override> overrides = const [],
  DeviceCapInfo? info,
  double textScale = 1,
  bool offerWaitlist = true,
}) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: DeviceCapDialog(
          info: info ?? _info(),
          offerWaitlist: offerWaitlist,
        ),
      ),
    ),
  );
}

Finder _button(String label) => find.widgetWithText(CarbonButton, label);

CarbonButton _buttonWidget(WidgetTester tester, String label) =>
    tester.widget<CarbonButton>(_button(label));

void main() {
  testWidgets('lists capped devices with an actionable, non-upgrade message', (
    tester,
  ) async {
    await _pump(tester);

    expect(find.text('Device limit reached'), findsOneWidget);
    expect(find.textContaining('Remove a device'), findsOneWidget);
    // The app-device ceiling is an abuse bound pricing never mentions, so no
    // plan can raise it and the message must never push an upgrade.
    expect(find.textContaining('upgrade', skipOffstage: false), findsNothing);
    expect(find.text('Old laptop'), findsOneWidget);
    expect(find.text('Spare phone'), findsOneWidget);
    expect(find.text('uuid-aaa'), findsOneWidget);
    // One Remove per device + a Close.
    expect(_button('Remove'), findsNWidgets(2));
    expect(_button('Close'), findsOneWidget);
  });

  testWidgets('a failed revoke surfaces an error and keeps the device listed', (
    tester,
  ) async {
    // DELETE → 500 so DevicesApi.revoke returns false (the failure branch).
    final failingApi = DevicesApi(
      licenseApiUrl: 'https://api.test',
      cookieProvider: () async => 'session=v',
      httpClient: MockClient((_) async => http.Response('nope', 500)),
    );

    await _pump(
      tester,
      overrides: [devicesApiProvider.overrideWithValue(failingApi)],
    );

    await tester.tap(_button('Remove').first);
    await tester.pumpAndSettle();

    // The dialog now asks, in place: one Remove left, and no second modal.
    expect(find.byType(CarbonModal), findsOneWidget);
    await tester.tap(_button('Remove'));
    await tester.pumpAndSettle();

    expect(find.textContaining("Couldn't remove"), findsOneWidget);
    // Revoke failed, so the device stays in the list.
    expect(find.text('Old laptop'), findsOneWidget);
    // The failure reads as Carbon's inline error notification, not bare text.
    final notification = tester.widget<CarbonNotification>(
      find.byType(CarbonNotification),
    );
    expect(notification.kind, CarbonNotificationKind.error);
  });

  testWidgets('Escape and Cancel answer the question, not the dialog', (
    tester,
  ) async {
    // Through the real route: Escape is the route's to hand on.
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showDeviceCapDialog(context, ref, _info()),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(_button('Remove').first);
    await tester.pumpAndSettle();
    expect(find.text('Remove device'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Device limit reached'), findsOneWidget);
    expect(_button('Remove'), findsNWidgets(2));

    await tester.tap(_button('Remove').first);
    await tester.pumpAndSettle();
    await tester.tap(_button('Cancel'));
    await tester.pumpAndSettle();
    expect(_button('Remove'), findsNWidgets(2));
  });

  testWidgets('a failed registration offers Try again as the one primary', (
    tester,
  ) async {
    final api = DevicesApi(
      licenseApiUrl: 'https://api.test',
      cookieProvider: () async => 'session=v',
      httpClient: MockClient((_) async => http.Response('', 200)),
    );
    final provisioning = _FailingProvisioning();
    await _pump(
      tester,
      info: _workerInfo(),
      overrides: [
        devicesApiProvider.overrideWithValue(api),
        provisioningCoordinatorProvider.overrideWithValue(provisioning),
      ],
    );

    await tester.tap(_button('Sign out').first);
    await tester.pumpAndSettle();
    await tester.tap(_button('Sign out'));
    await tester.pumpAndSettle();

    expect(find.textContaining("couldn't register"), findsOneWidget);
    expect(find.textContaining('keychain'), findsNothing);
    expect(_buttonWidget(tester, 'Try again').kind, CarbonButtonKind.primary);
    expect(
      _buttonWidget(tester, 'Join the waitlist').kind,
      CarbonButtonKind.tertiary,
    );

    await tester.tap(_button('Try again'));
    await tester.pumpAndSettle();
    expect(provisioning.calls, 2);
  });

  testWidgets('the app-limit footer is Close alone, as a tertiary button', (
    tester,
  ) async {
    await _pump(tester);

    expect(_button('Join the waitlist'), findsNothing);
    expect(_buttonWidget(tester, 'Close').kind, CarbonButtonKind.tertiary);
    // Footer buttons are flush Carbon actions: the lone Close hangs off the
    // modal's bottom edge rather than floating in a padded wrap.
    final modal = tester.getRect(find.byType(CarbonModal));
    final close = tester.getRect(_button('Close'));
    expect(close.bottom, closeTo(modal.bottom, 2));
    expect(close.right, closeTo(modal.right, 2));
  });

  testWidgets('the worker footer is Close then a primary Join the waitlist', (
    tester,
  ) async {
    await _pump(tester, info: _workerInfo());

    expect(find.text('Machine limit reached'), findsOneWidget);
    expect(_buttonWidget(tester, 'Close').kind, CarbonButtonKind.secondary);
    expect(
      _buttonWidget(tester, 'Join the waitlist').kind,
      CarbonButtonKind.primary,
    );
    final close = tester.getRect(_button('Close'));
    final join = tester.getRect(_button('Join the waitlist'));
    // Test fonts are about 2x real width, so the set may stack instead of
    // sitting in one row; either way Join is first (left, or on top).
    final inRow = close.right <= join.left + 0.5;
    final stacked = join.bottom <= close.top + 0.5;
    expect(inRow || stacked, isTrue);
    expect(close.width, closeTo(join.width, 0.5));
  });

  testWidgets('with pricing surfaces off the worker footer is Close alone', (
    tester,
  ) async {
    await _pump(tester, info: _workerInfo(), offerWaitlist: false);

    expect(find.text('Machine limit reached'), findsOneWidget);
    expect(_button('Join the waitlist'), findsNothing);
    expect(find.text('More machines aren\'t on sale yet.'), findsNothing);
    expect(_buttonWidget(tester, 'Close').kind, CarbonButtonKind.tertiary);
  });

  testWidgets('the shipped dialog offers the waitlist only with pricing on', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: DeviceCapDialog(info: _workerInfo())),
      ),
    );

    expect(
      _button('Join the waitlist'),
      kPricingSurfacesEnabled ? findsOneWidget : findsNothing,
    );
  });

  testWidgets('the not-on-sale line sits in the body above the device list', (
    tester,
  ) async {
    await _pump(tester, info: _workerInfo());

    final line = find.text('More machines aren\'t on sale yet.');
    expect(
      find.descendant(of: find.byType(CarbonModal), matching: line),
      findsOneWidget,
    );
    final lineRect = tester.getRect(line);
    final firstRow = tester.getRect(find.text('Build box 0'));
    final footer = tester.getRect(_button('Close'));
    expect(lineRect.bottom, lessThanOrEqualTo(firstRow.top));
    // Not beside the footer buttons: it ends before the footer begins.
    expect(lineRect.bottom, lessThanOrEqualTo(footer.top));
    expect(find.text('More machines aren\'t on sale yet.'), findsOneWidget);
  });

  testWidgets('Remove is a danger ghost button and the id is in code type', (
    tester,
  ) async {
    await _pump(tester);

    for (final button in tester.widgetList<CarbonButton>(_button('Remove'))) {
      expect(button.kind, CarbonButtonKind.dangerGhost);
    }
    final id = tester.widget<Text>(find.text('uuid-aaa'));
    expect(id.style?.fontFamily, contains(CarbonTypography.monoFamily));
    final name = tester.widget<Text>(find.text('Old laptop'));
    expect(name.style?.fontFamily, isNot(contains(CarbonTypography.monoFamily)));
  });

  testWidgets('the worker rows say Sign out, not Remove', (tester) async {
    await _pump(tester, info: _workerInfo());

    expect(_button('Sign out'), findsNWidgets(2));
    expect(_button('Remove'), findsNothing);
    for (final b in tester.widgetList<CarbonButton>(_button('Sign out'))) {
      expect(b.kind, CarbonButtonKind.dangerGhost);
    }
  });

  testWidgets('a row is named by device and id so same-named devices differ', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(
      tester,
      info: DeviceCapInfo(
        message: 'Device limit reached (2/2).',
        kind: DeviceCapKind.appDevice,
        limit: 2,
        devices: [
          CappedDevice(id: 'a', deviceId: 'uuid-aaa', displayName: 'iPhone'),
          CappedDevice(id: 'b', deviceId: 'uuid-bbb', displayName: 'iPhone'),
        ],
      ),
    );

    expect(find.bySemanticsLabel(RegExp('iPhone.*uuid-aaa')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('iPhone.*uuid-bbb')), findsOneWidget);
    handle.dispose();
  });

  testWidgets("the scrim is Carbon's overlay, not the Material barrier", (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showDeviceCapDialog(context, ref, _info()),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final overlay = CarbonTheme.of(tester.element(find.byType(CarbonModal)))
        .colors
        .overlay;
    expect(
      find.descendant(
        of: find.byType(DeviceCapDialog),
        matching: find.byWidgetPredicate(
          (w) => w is ColoredBox && w.color == overlay,
        ),
      ),
      findsOneWidget,
    );
    // The route's own barrier must add no second, Material-black dimming.
    for (final b in tester.widgetList<ModalBarrier>(find.byType(ModalBarrier))) {
      expect((b.color?.toARGB32() ?? 0) >>> 24, 0);
    }
  });

  testWidgets('the confirm stays busy and cannot be pressed twice', (
    tester,
  ) async {
    final gate = Completer<http.Response>();
    var requests = 0;
    final slowApi = DevicesApi(
      licenseApiUrl: 'https://api.test',
      cookieProvider: () async => 'session=v',
      httpClient: MockClient((_) {
        requests++;
        return gate.future;
      }),
    );
    await _pump(
      tester,
      info: _workerInfo(),
      overrides: [devicesApiProvider.overrideWithValue(slowApi)],
    );

    await tester.tap(_button('Sign out').first);
    await tester.pumpAndSettle();
    await tester.tap(_button('Sign out'));
    await tester.pump();
    await tester.tap(_button('Sign out'), warnIfMissed: false);
    await tester.pump();

    expect(_buttonWidget(tester, 'Sign out').busy, isTrue);
    expect(_buttonWidget(tester, 'Cancel').onPressed, isNull);
    expect(requests, 1);

    gate.complete(http.Response('nope', 500));
    await tester.pumpAndSettle();
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('at 320x640 and ${scale}x text nothing overflows, leaves the '
        'view or crushes a device name', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });

      await _pump(tester, info: _workerInfo(devices: 8));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final modal = tester.getRect(find.byType(CarbonModal));
      expect(modal.left, greaterThanOrEqualTo(0));
      expect(modal.right, lessThanOrEqualTo(320));
      expect(modal.top, greaterThanOrEqualTo(0));
      expect(modal.bottom, lessThanOrEqualTo(640));
      // The footer stays reachable however long the list is.
      for (final label in ['Close', 'Join the waitlist']) {
        final r = tester.getRect(_button(label));
        expect(r.bottom, lessThanOrEqualTo(640));
        expect(r.right, lessThanOrEqualTo(320));
      }
      // The first row: its action sits beside the name or under it, and the
      // name keeps at least half the row either way.
      final name = tester.getRect(find.text('Build box 0'));
      final action = tester.getRect(_button('Sign out').first);
      expect(
        action.left >= name.right || action.top >= name.bottom,
        isTrue,
        reason: 'the action must not overlap the name',
      );
      final nameBox = tester.getRect(
        find
            .ancestor(of: find.text('Build box 0'), matching: find.byType(Column))
            .first,
      );
      expect(nameBox.width, greaterThanOrEqualTo(modal.width / 2 - 32));
    });
  }
}
