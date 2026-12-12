import 'dart:async';
import 'dart:convert';

import 'package:antgrid/providers/device_provisioning.dart';
import 'package:antgrid/services/devices_api.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/widgets/pulsing_opacity.dart';
import 'package:antgrid/launcher/host_control_client.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/providers/remote_access.dart';
import 'package:antgrid/services/auth_service.dart';
import 'package:antgrid/widgets/carbon_status_dot.dart';
import 'package:antgrid/widgets/remote_access_control.dart';
import 'package:antgrid/widgets/remote_access_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/carbon_guard.dart';

HostControlClient _fakeClient(Map<String, int> calls) {
  var enabled = false;
  final mock = MockClient((req) async {
    final body = jsonDecode(req.body) as Map<String, dynamic>;
    final type = body['type'] as String;
    calls[type] = (calls[type] ?? 0) + 1;
    if (type == 'mobile-access:set') enabled = body['enabled'] == true;
    return http.Response(
      jsonEncode({
        'id': body['id'],
        'ok': true,
        'type': type,
        'enabled': enabled,
        'phones': const [],
        'knownProjects': const [],
      }),
      200,
    );
  });
  return HostControlClient(port: 1, token: 't', httpClient: mock);
}

Future<void> _pump(
  WidgetTester tester,
  Future<HostControlClient> Function() client, {
  bool signedIn = true,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hostControlClientProvider.overrideWith((ref) => client()),
        currentUserProvider.overrideWith(
          (ref) =>
              signedIn ? CurrentUser(userId: 'u-1', email: 'a@b.test') : null,
        ),
      ],
      child: const MaterialApp(
        home: Scaffold(body: Center(child: RemoteAccessControl())),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

class _Devices extends RemoteDevicesNotifier {
  final List<String> unpaired = [];

  @override
  Future<PhonesList> build() async => const PhonesList(
    phones: [
      PairedPhoneSummary(
        phonePubkey: 'pk-1',
        phoneDeviceId: 'ph-1',
        pairedAt: 'x',
        lastSeenAt: 'y',
      ),
    ],
    knownProjects: [],
  );

  @override
  Future<void> unpair({required String phonePubkey}) async {
    unpaired.add(phonePubkey);
  }
}

class _Policy extends RemoteAccessPolicyNotifier {
  @override
  Future<RemoteAccessPolicy> build() async =>
      const RemoteAccessPolicy(enabled: true);
}

class _Reach extends AgentReachPolicyNotifier {
  @override
  Future<AgentReachPolicy> build() async => AgentReachPolicy(enabled: true);
}

/// The control with the roster, account inventory and devices API faked, so the
/// panel it opens can act on a device. Returns the requests the API saw.
Future<({List<http.Request> requests, _Devices roster})> _pumpWithDevice(
  WidgetTester tester,
) async {
  final requests = <http.Request>[];
  final roster = _Devices();
  final api = DevicesApi(
    licenseApiUrl: 'http://web.test',
    cookieProvider: () async => 'session=abc',
    httpClient: MockClient((req) async {
      requests.add(req);
      return http.Response('{}', 200);
    }),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localDeviceUuidProvider.overrideWith((ref) async => null),
        currentUserProvider.overrideWith(
          (ref) => CurrentUser(userId: 'u-1', email: 'a@b.test'),
        ),
        remoteDevicesProvider.overrideWith(() => roster),
        remoteAccessPolicyProvider.overrideWith(_Policy.new),
        agentReachPolicyProvider.overrideWith(_Reach.new),
        accountDevicesByBridgeIdProvider.overrideWith(
          (ref) async => {
            'ph-1': DeviceSummary(
              id: 'acct-uuid-1',
              deviceId: 'ph-1',
              kind: 'app',
              platform: 'ios',
              displayName: 'iPhone',
            ),
          },
        ),
        devicesApiProvider.overrideWithValue(api),
      ],
      child: const MaterialApp(
        home: Scaffold(body: Center(child: RemoteAccessControl())),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return (requests: requests, roster: roster);
}

void main() {
  testWidgets('reports the machine state, and never an action', (tester) async {
    final calls = <String, int>{};
    await _pump(tester, () async => _fakeClient(calls));

    expect(find.text('Remote off'), findsOneWidget);
    // The chip is not the switch: tapping it must not write anything.
    await tester.tap(find.text('Remote off'));
    await tester.pump();
    expect(calls['mobile-access:set'], isNull);
  });

  testWidgets('opens the panel, where the switch lives', (tester) async {
    final calls = <String, int>{};
    await _pump(tester, () async => _fakeClient(calls));

    await tester.tap(find.byKey(const Key('remote-access-chip')));
    await tester.pump();
    await tester.pump();

    expect(find.text('Remote access'), findsOneWidget);
    expect(find.byKey(const Key('remote-access-switch')), findsOneWidget);
  });

  testWidgets('stays visible while the host client is still loading', (
    tester,
  ) async {
    final completer = Completer<HostControlClient>();
    await _pump(tester, () => completer.future);

    // The chip must NOT vanish while the policy is unknown — a missing control
    // leaves no affordance and no retry surface on a persistent host error. It
    // reports "unknown" rather than guessing a state.
    expect(find.text('Remote'), findsOneWidget);
    expect(find.text('Remote off'), findsNothing);

    completer.complete(_fakeClient(<String, int>{}));
    await tester.pump();
    await tester.pump();
    expect(find.text('Remote off'), findsOneWidget);
  });

  testWidgets('reads on when the machine is enabled', (tester) async {
    final calls = <String, int>{};
    final client = _fakeClient(calls);
    await client.remoteAccessSet(true);

    await _pump(tester, () async => client);

    expect(find.text('Remote on'), findsOneWidget);
  });

  CarbonButton button(WidgetTester tester) =>
      tester.widget<CarbonButton>(find.byKey(const Key('remote-access-chip')));
  final onDot = find.byKey(const Key('remote-access-on-dot'));

  testWidgets('the trigger is a ghost button, with a green dot only when on', (
    tester,
  ) async {
    await _pump(tester, () async => _fakeClient(<String, int>{}));

    expect(button(tester).label, 'Remote off');
    expect(button(tester).kind, CarbonButtonKind.ghost);
    expect(onDot, findsNothing);
    expect(button(tester).onPressed, isNotNull);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonTooltip &&
            w.message == 'This machine is not reachable from your other devices',
      ),
      findsOneWidget,
    );
  });

  testWidgets('an enabled machine reads "Remote on" beside a green dot', (
    tester,
  ) async {
    final client = _fakeClient(<String, int>{});
    await client.remoteAccessSet(true);
    await _pump(tester, () async => client);

    expect(button(tester).label, 'Remote on');
    final ink = CarbonTheme.of(tester.element(onDot)).colors.supportSuccess;
    expect(tester.widget<CarbonStatusDot>(onDot).color, ink);
  });

  testWidgets('an unknown policy reads "Remote", with no dot, and still opens '
      'the panel', (tester) async {
    final completer = Completer<HostControlClient>();
    await _pump(tester, () => completer.future);

    expect(button(tester).label, 'Remote');
    expect(onDot, findsNothing);
    await tester.tap(find.byKey(const Key('remote-access-chip')));
    await tester.pump();
    expect(find.byType(RemoteAccessPanel), findsOneWidget);
  });

  testWidgets('signed out, an enabled machine does not claim to be reachable', (
    tester,
  ) async {
    final client = _fakeClient(<String, int>{});
    await client.remoteAccessSet(true);
    await _pump(tester, () async => client, signedIn: false);

    expect(find.text('Remote on'), findsNothing);
    expect(button(tester).label, 'Remote: sign in');
    expect(onDot, findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonTooltip &&
            w.message ==
                'Sign in to reach this machine from your other devices',
      ),
      findsOneWidget,
    );
  });

  testWidgets('the open panel renders no Ab widgets', (tester) async {
    await _pump(tester, () async => _fakeClient(<String, int>{}));
    await tester.tap(find.byKey(const Key('remote-access-chip')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(RemoteAccessPanel), findsOneWidget);
    expect(
      abWidgetsInScope(
        tester,
        scope: find.byType(AbCarbonScope).first,
        allow: const {'AbAgentMark', 'AbCarbonScope'},
      ),
      isEmpty,
    );
  });

  testWidgets('Escape closes the panel', (
    tester,
  ) async {
    await _pump(tester, () async => _fakeClient(<String, int>{}));
    await tester.tap(find.byKey(const Key('remote-access-chip')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(RemoteAccessPanel), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump();

    expect(find.byType(RemoteAccessPanel), findsNothing);
  });

  testWidgets('signing a device out from the open panel survives the confirm', (
    tester,
  ) async {
    final seen = await _pumpWithDevice(tester);
    await tester.tap(find.byKey(const Key('remote-access-chip')));
    await tester.pumpAndSettle();

    // The panel is taller than the 600 test surface and scrolls inside the
    // popup.
    await tester.ensureVisible(find.byKey(const ValueKey('signout-pk-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('signout-pk-1')));
    await tester.pumpAndSettle();
    expect(find.text('Sign out iPhone?'), findsOneWidget);

    // The confirm is a route under the popup's own tap region: pressing its
    // button must not read as an outside tap that closes the panel and drops
    // the revoke with the row.
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    expect(seen.requests.map((r) => '${r.method} ${r.url.path}'), [
      'DELETE /account/devices/acct-uuid-1',
    ]);
    expect(seen.roster.unpaired, ['pk-1']);
    expect(find.byType(RemoteAccessPanel), findsOneWidget);
  });

  testWidgets('a policy re-read keeps the open panel mounted', (tester) async {
    await _pump(tester, () async => _fakeClient(<String, int>{}));
    await tester.tap(find.byKey(const Key('remote-access-chip')));
    await tester.pump();
    await tester.pump();
    final before = tester.state(find.byType(RemoteAccessPanel));

    ProviderScope.containerOf(
      tester.element(find.byType(RemoteAccessControl)),
    ).invalidate(remoteAccessPolicyProvider);
    await tester.pump();
    // The chip pulses while the read is in flight, so the flip did happen.
    expect(find.byType(PulsingOpacity), findsOneWidget);
    await tester.pump();
    await tester.pump();

    // A remount would reset the roster's scroll and pull focus back to the
    // main switch on every flip, Retry and confirm.
    expect(tester.state(find.byType(RemoteAccessPanel)), same(before));
  });

  testWidgets('a tap outside the panel still closes it', (tester) async {
    await _pump(tester, () async => _fakeClient(<String, int>{}));
    await tester.tap(find.byKey(const Key('remote-access-chip')));
    await tester.pump();
    await tester.pump();

    await tester.tapAt(const Offset(5, 590));
    await tester.pump();
    await tester.pump();

    expect(find.byType(RemoteAccessPanel), findsNothing);
  });
}
