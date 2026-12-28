import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:antgrid/launcher/host_control_client.dart';
import 'package:antgrid/models/device_stats.dart';
import 'package:antgrid/providers/account_machines.dart';
import 'package:antgrid/providers/device_provisioning.dart';
import 'package:antgrid/providers/remote_access.dart';
import 'package:antgrid/services/devices_api.dart';
import 'package:antgrid/widgets/remote_access_panel.dart';

import '../helpers/carbon_guard.dart';

class _FakeNotifier extends RemoteDevicesNotifier {
  final List<String> unpaired = [];
  @override
  Future<PhonesList> build() async => const PhonesList(
    // No label, matching the bridge: nothing writes `PairedPhone.label`,
    // so a readable name can only come from the account join.
    phones: [
      PairedPhoneSummary(
        phonePubkey: 'pk-1',
        phoneDeviceId: 'ph-1',
        pairedAt: 'x',
        lastSeenAt: 'y',
      ),
    ],
    knownProjects: [
      KnownProject(
        projectId: 'p1',
        label: 'Proj One',
        path: '/p1',
        running: true,
      ),
    ],
  );
  @override
  Future<void> unpair({required String phonePubkey}) async {
    unpaired.add(phonePubkey);
  }
}

/// A device that has reported its hardware since the host started, [ago].
class _ReportingNotifier extends RemoteDevicesNotifier {
  _ReportingNotifier([this.ago = Duration.zero]);
  final Duration ago;

  @override
  Future<PhonesList> build() async => PhonesList(
    phones: [
      PairedPhoneSummary(
        phonePubkey: 'pk-1',
        phoneDeviceId: 'ph-1',
        pairedAt: 'x',
        lastSeenAt: 'y',
        stats: DeviceStats(
          model: 'iPhone 15 Pro',
          ramTotalBytes: 8 * 1024 * 1024 * 1024,
          ramAvailableBytes: 3 * 1024 * 1024 * 1024,
          storageTotalBytes: 256000000000,
          reportedAt: DateTime.now().subtract(ago).toIso8601String(),
        ),
      ),
    ],
    knownProjects: const [],
  );
}

/// Admitted long ago and still connected: its latest report is just now.
class _StillConnectedNotifier extends RemoteDevicesNotifier {
  @override
  Future<PhonesList> build() async => PhonesList(
    phones: [
      PairedPhoneSummary(
        phonePubkey: 'pk-1',
        phoneDeviceId: 'ph-1',
        pairedAt: 'x',
        lastSeenAt: DateTime.now()
            .subtract(const Duration(days: 3))
            .toIso8601String(),
        stats: DeviceStats(
          ramTotalBytes: 1,
          reportedAt: DateTime.now().toIso8601String(),
        ),
      ),
    ],
    knownProjects: const [],
  );
}

class _EmptyNotifier extends RemoteDevicesNotifier {
  @override
  Future<PhonesList> build() async =>
      const PhonesList(phones: [], knownProjects: []);
}

class _FakePolicyNotifier extends RemoteAccessPolicyNotifier {
  _FakePolicyNotifier(this._enabled, {this.unreadable = false});
  final bool _enabled;

  /// The loopback host could not be reached at all — a third state the reach
  /// row below must not speak as "remote access is off".
  final bool unreadable;
  final List<bool> writes = [];
  @override
  Future<RemoteAccessPolicy> build() async {
    if (unreadable) throw StateError('TRANSPORT');
    return RemoteAccessPolicy(enabled: _enabled);
  }

  @override
  Future<void> setEnabled(bool enabled) async => writes.add(enabled);
}

class _PendingPolicyNotifier extends RemoteAccessPolicyNotifier {
  @override
  Future<RemoteAccessPolicy> build() => Completer<RemoteAccessPolicy>().future;
}

/// Fails its first read — the host was not up yet — and answers every later
/// one.
class _FlakyPolicyNotifier extends RemoteAccessPolicyNotifier {
  _FlakyPolicyNotifier(this._onBuild);
  final int Function() _onBuild;
  @override
  Future<RemoteAccessPolicy> build() async {
    if (_onBuild() == 1) throw StateError('no host yet');
    return const RemoteAccessPolicy(enabled: false);
  }
}

/// The subordinate bit. [unreadable] is the bridge that predates the verb —
/// distinct from off, and the panel must not render it as a refusal the user
/// chose.
class _FakeReachNotifier extends AgentReachPolicyNotifier {
  _FakeReachNotifier(this._enabled, {this.unreadable = false});
  final bool _enabled;
  final bool unreadable;
  final List<bool> writes = [];
  @override
  Future<AgentReachPolicy> build() async {
    if (unreadable) throw StateError('BAD_REQUEST');
    return AgentReachPolicy(enabled: _enabled);
  }

  @override
  Future<void> setEnabled(bool enabled) async => writes.add(enabled);
}

/// The account inventory the roster joins against. `ph-1` is the bridge-side
/// id of the one device [_FakeNotifier] lists.
final _accountDevices = <String, DeviceSummary>{
  'ph-1': DeviceSummary(
    id: 'acct-uuid-1',
    deviceId: 'ph-1',
    kind: 'app',
    platform: 'ios',
    displayName: 'iPhone',
  ),
};

/// Pumps the panel with every provider faked. The real
/// [remoteAccessPolicyProvider] would reach for the loopback host through
/// `ensureHost()`, and [accountDevicesByBridgeIdProvider] would hit the account
/// API, so both must be overridden even in tests that only care about the
/// roster.
Future<void> _pumpPanel(
  WidgetTester tester, {
  required RemoteDevicesNotifier Function() devices,
  RemoteAccessPolicyNotifier Function()? policy,
  AgentReachPolicyNotifier Function()? reach,
  Map<String, DeviceSummary>? accounts,
  String? machineName,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localDeviceUuidProvider.overrideWith((ref) async => null),
        localMachineNameProvider.overrideWith((ref) => machineName),
        remoteDevicesProvider.overrideWith(devices),
        remoteAccessPolicyProvider.overrideWith(
          policy ?? () => _FakePolicyNotifier(false),
        ),
        agentReachPolicyProvider.overrideWith(
          reach ?? () => _FakeReachNotifier(true),
        ),
        accountDevicesByBridgeIdProvider.overrideWith(
          (ref) async => accounts ?? _accountDevices,
        ),
      ],
      child: const MaterialApp(home: Scaffold(body: RemoteAccessPanel())),
    ),
  );
  await tester.pump();
  await tester.pump();
}

final _remoteSwitch = find.byKey(const Key('remote-access-switch'));
final _reachSwitch = find.byKey(const Key('agent-reach-switch'));

void main() {
  testWidgets('the panel names the computer its switch governs', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      devices: () => _FakeNotifier(),
      machineName: 'studio-pc',
    );

    expect(
      tester.widget<Text>(find.byKey(const Key('remote-access-machine-name'))).data,
      'studio-pc',
    );
    expect(find.text('This computer'), findsOneWidget);
  });

  testWidgets('an unlisted computer is still named as this one', (
    tester,
  ) async {
    await _pumpPanel(tester, devices: () => _FakeNotifier());

    expect(
      tester.widget<Text>(find.byKey(const Key('remote-access-machine-name'))).data,
      'This computer',
    );
    expect(find.text('This computer'), findsOneWidget);
  });

  testWidgets('a device still on the account offers sign-out, not forget', (
    tester,
  ) async {
    final fake = _FakeNotifier();
    await _pumpPanel(tester, devices: () => fake);

    // The name is the ACCOUNT device's, joined on the bridge id — the bridge
    // itself only knows 'ph-1'.
    expect(find.text('iPhone'), findsOneWidget);
    // Access is machine-wide, so no project ever appears against a device.
    expect(find.text('Proj One'), findsNothing);

    // Clearing the local record is not a remedy for an account device: it
    // re-creates its row on the next connect. The row must not offer it.
    expect(find.byKey(const ValueKey('forget-pk-1')), findsNothing);
    expect(find.byKey(const ValueKey('signout-pk-1')), findsOneWidget);
  });

  testWidgets('a device the account no longer has offers forget instead', (
    tester,
  ) async {
    final fake = _FakeNotifier();
    await _pumpPanel(tester, devices: () => fake, accounts: const {});

    // With no account record there is no name either; the row falls back to
    // the bridge id rather than going nameless.
    expect(find.text('ph-1'), findsOneWidget);
    // Nothing left to revoke, so clearing the leftover row IS the whole
    // remedy — the one case where Forget is honest.
    expect(find.byKey(const ValueKey('signout-pk-1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('forget-pk-1')));
    await tester.pump();
    expect(fake.unpaired, ['pk-1']);
  });

  testWidgets('a live device shows its model and RAM, not storage', (
    tester,
  ) async {
    await _pumpPanel(tester, devices: _ReportingNotifier.new);

    expect(find.textContaining('iPhone 15 Pro · last seen'), findsOneWidget);
    expect(find.text('RAM 5.0 / 8.0 GB'), findsOneWidget);
    expect(find.textContaining('Storage'), findsNothing);
  });

  testWidgets('a device that stopped reporting shows no RAM or storage', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      devices: () => _ReportingNotifier(const Duration(minutes: 2)),
    );

    // Still identified by model; only the stale figures go.
    expect(find.textContaining('iPhone 15 Pro · last seen'), findsOneWidget);
    expect(find.byKey(const ValueKey('device-usage-pk-1')), findsNothing);
  });

  test('a report is live for three missed intervals', () {
    final now = DateTime.utc(2026, 1, 1, 12);
    String ago(int s) => now.subtract(Duration(seconds: s)).toIso8601String();
    expect(isLiveReport(ago(0), now: now), isTrue);
    expect(isLiveReport(ago(44), now: now), isTrue);
    expect(isLiveReport(ago(45), now: now), isFalse);
    expect(isLiveReport(null, now: now), isFalse);
    expect(isLiveReport('garbage', now: now), isFalse);
  });

  testWidgets('a connected device is last seen at its latest report', (
    tester,
  ) async {
    await _pumpPanel(tester, devices: _StillConnectedNotifier.new);

    final seen = tester.widget<Text>(
      find.byKey(const ValueKey('device-seen-pk-1')),
    );
    expect(seen.data, isNot(contains('day')));
  });

  testWidgets('a device that has not reported shows no usage line', (
    tester,
  ) async {
    await _pumpPanel(tester, devices: _FakeNotifier.new);

    expect(find.text('last seen y'), findsOneWidget);
    expect(find.byKey(const ValueKey('device-usage-pk-1')), findsNothing);
  });

  testWidgets('turning OFF needs no confirm', (tester) async {
    final policy = _FakePolicyNotifier(true);
    await _pumpPanel(tester, devices: _FakeNotifier.new, policy: () => policy);

    expect(find.text('Remote access'), findsOneWidget);
    expect(tester.widget<CarbonToggle>(_remoteSwitch).value, isTrue);

    await tester.tap(_remoteSwitch);
    await tester.pump();
    // Withdrawing access must never be slower than the fear that prompted it.
    expect(policy.writes, [false]);
  });

  testWidgets('turning ON is confirmed before anything is written', (
    tester,
  ) async {
    final policy = _FakePolicyNotifier(false);
    await _pumpPanel(tester, devices: _FakeNotifier.new, policy: () => policy);

    await tester.tap(_remoteSwitch);
    await tester.pumpAndSettle();
    expect(policy.writes, isEmpty, reason: 'the dialog must gate the write');

    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(policy.writes, [true]);
  });

  testWidgets('the switch stays reachable when no device has ever connected', (
    tester,
  ) async {
    // The switch is what grants access, so it must not be gated on the roster
    // being non-empty — otherwise a fresh machine has no way to turn it on.
    await _pumpPanel(tester, devices: _EmptyNotifier.new);

    expect(_remoteSwitch, findsOneWidget);
    // There is no pairing ceremony — an account device admits itself, so the
    // empty roster has no action to offer.
    expect(find.byType(CarbonButton), findsNothing);
  });

  testWidgets('agent reach turns off in one tap, with no confirm', (
    tester,
  ) async {
    final reach = _FakeReachNotifier(true);
    await _pumpPanel(
      tester,
      devices: _FakeNotifier.new,
      policy: () => _FakePolicyNotifier(true),
      reach: () => reach,
    );

    expect(tester.widget<CarbonToggle>(_reachSwitch).value, isTrue);
    await tester.tap(_reachSwitch);
    await tester.pumpAndSettle();

    // Narrowing what a machine discloses is the same shape as withdrawing
    // remote access: never slower than the fear that prompted it.
    expect(reach.writes, [false]);
  });

  testWidgets('agent reach stays tappable while remote access is off', (
    tester,
  ) async {
    // The stored answer is independent of the switch above, so devices-yes /
    // agents-no can be said before anything is granted.
    final reach = _FakeReachNotifier(true);
    await _pumpPanel(
      tester,
      devices: _FakeNotifier.new,
      policy: () => _FakePolicyNotifier(false),
      reach: () => reach,
    );

    expect(find.textContaining('Nothing until remote access is on'), findsOne);
    await tester.tap(_reachSwitch);
    await tester.pumpAndSettle();
    expect(reach.writes, [false]);
  });

  testWidgets('a bridge that cannot answer is inert, not off', (tester) async {
    await _pumpPanel(
      tester,
      devices: _FakeNotifier.new,
      policy: () => _FakePolicyNotifier(true),
      reach: () => _FakeReachNotifier(true, unreadable: true),
    );

    // Rendering "cannot say" as a refusal the user chose would invite a tap
    // writing a value nothing on that machine reads.
    expect(tester.widget<CarbonToggle>(_reachSwitch).onChanged, isNull);
    expect(find.textContaining("Couldn't read"), findsWidgets);
  });

  // A failed remote-access read stays unknown until a host comes up or the
  // user retries — and the machine default for agent reach is ON, which makes
  // "nothing until remote access is on" a positive claim that the bit is inert
  // while a peer agent may be reading this machine's session titles.
  testWidgets('an unreadable remote access is not spoken as off', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      devices: _FakeNotifier.new,
      policy: () => _FakePolicyNotifier(false, unreadable: true),
      reach: () => _FakeReachNotifier(true),
    );

    expect(
      find.textContaining('Nothing until remote access is on'),
      findsNothing,
    );
    expect(find.textContaining("Couldn't read remote access"), findsOne);
  });

  testWidgets('an unreadable switch offers Retry, and Retry re-reads it', (
    tester,
  ) async {
    var builds = 0;
    await _pumpPanel(
      tester,
      devices: _FakeNotifier.new,
      policy: () => _FlakyPolicyNotifier(() => ++builds),
    );

    // Inert without a value, so Retry is the only way out short of a restart.
    expect(tester.widget<CarbonToggle>(_remoteSwitch).onChanged, isNull);
    // Unread is not off: the switch states no word it does not know.
    expect(tester.widget<CarbonToggle>(_remoteSwitch).hideStateText, isTrue);
    await tester.tap(find.byKey(const Key('remote-access-retry')));
    await tester.pump();
    await tester.pump();

    expect(builds, 2);
    expect(find.byKey(const Key('remote-access-retry')), findsNothing);
    expect(tester.widget<CarbonToggle>(_remoteSwitch).onChanged, isNotNull);
  });

  // The gate refuses a peer OPENING an exchange here; an answer inside one an
  // agent here started is admitted by design. Copy that claims the machine is
  // sealed is wrong in exactly the case the next sentence invites.
  testWidgets('the off copy does not promise more than the gate does', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      devices: _FakeNotifier.new,
      policy: () => _FakePolicyNotifier(true),
      reach: () => _FakeReachNotifier(false),
    );

    expect(find.textContaining('the answers they get still land'), findsOne);
  });

  testWidgets('the panel renders no Ab widgets', (tester) async {
    await _pumpPanel(
      tester,
      devices: _ReportingNotifier.new,
      policy: () => _FakePolicyNotifier(true),
    );

    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('the panel is in Carbon scope even with no scope above it', (
    tester,
  ) async {
    await _pumpPanel(tester, devices: _FakeNotifier.new);

    expect(find.text('Devices (1)'), findsOneWidget);
    expect(find.text('Reachable by agents'), findsOneWidget);
  });

  testWidgets('a setting still being read is not reported as a failure', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      devices: _FakeNotifier.new,
      policy: _PendingPolicyNotifier.new,
    );
    expect(find.textContaining("Reading this machine's setting"), findsWidgets);
    expect(find.byKey(const Key('remote-access-retry')), findsNothing);
  });
}
