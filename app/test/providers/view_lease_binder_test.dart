// viewLeaseBinderProvider tells each open project's bridge what this client has
// on screen: the selected project gets (focused checkout, Git tab visible?) and
// every other open project gets a null lease, so the bridge only does
// background git for checkouts someone is looking at.

import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/providers/view_lease.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

final _selected = NotifierProvider<ValueController<String?>, String?>(
  () => ValueController(null),
);
final _checkout = NotifierProvider<ValueController<String>, String>(
  () => ValueController('main'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  late FakeAgentTransport ta;
  late FakeAgentTransport tb;
  late ProviderContainer container;

  Future<ProjectSession> makeSession(String id, FakeAgentTransport t) async {
    final cache = await CachedSessionsStore.open();
    final s = ProjectSession(
      projectId: id,
      transport: t,
      mode: ProjectSessionMode.local,
      cachedSessionsStore: cache,
      onClose: () async => t.dispose(),
    );
    addTearDown(s.close);
    return s;
  }

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  List<Map<String, dynamic>> leases(FakeAgentTransport t) =>
      t.sent.where((m) => m['type'] == 'client:view-state').toList();

  Map<String, dynamic>? lastLease(FakeAgentTransport t) {
    final all = leases(t);
    return all.isEmpty ? null : all.last;
  }

  setUp(() async {
    ta = FakeAgentTransport();
    tb = FakeAgentTransport();
    final a = await makeSession('A', ta);
    final b = await makeSession('B', tb);
    container = ProviderContainer(
      overrides: [
        projectSessionProvider('A').overrideWith((ref) => a),
        projectSessionProvider('B').overrideWith((ref) => b),
        selectedRegistrationIdProvider.overrideWith(
          (ref) => ref.watch(_selected),
        ),
        focusedCheckoutIdProvider.overrideWith((ref) => ref.watch(_checkout)),
      ],
    );
    addTearDown(container.dispose);
    final registry = container.read(projectSessionRegistryProvider.notifier);
    registry.touch('A', isLocal: true);
    registry.touch('B', isLocal: true);
    container.read(_selected.notifier).set('A');
    await container.read(projectSessionProvider('A').future);
    await container.read(projectSessionProvider('B').future);
    container.listen(viewLeaseBinderProvider, (_, _) {});
    await settle();
  });

  test('the selected project leases its focused checkout, Git tab off', () {
    final m = lastLease(ta)!;
    expect(m['checkoutId'], 'main');
    expect(m['gitTab'], false);
    expect(
      leases(tb).map((m) => m['checkoutId']),
      [null],
      reason:
          'the first lease is sent even when null: until a client declares '
          'one, the bridge cannot tell it from an app that predates the message',
    );
  });

  test('the Git tab becoming visible flips gitTab', () async {
    container
        .read(visibleWorkspaceViewProvider.notifier)
        .set(WorkspaceView.git);
    await settle();
    expect(lastLease(ta)!['gitTab'], true);

    container
        .read(visibleWorkspaceViewProvider.notifier)
        .set(WorkspaceView.files);
    await settle();
    expect(lastLease(ta)!['gitTab'], false);
  });

  test('a focus move to another checkout re-leases it', () async {
    container.read(_checkout.notifier).set('wt1');
    await settle();
    expect(lastLease(ta)!['checkoutId'], 'wt1');
  });

  test('selecting another project releases the old one and leases the new', () async {
    container.read(_selected.notifier).set('B');
    await settle();

    final released = lastLease(ta)!;
    expect(released['checkoutId'], isNull);
    expect(released['gitTab'], false);
    expect(lastLease(tb)!['checkoutId'], 'main');
  });

  test('a hidden app releases the lease and resuming restores it', () async {
    final lifecycle = container.read(appLifecycleStateProvider.notifier);
    lifecycle.set(AppLifecycleState.hidden);
    await settle();
    expect(lastLease(ta)!['checkoutId'], isNull);

    lifecycle.set(AppLifecycleState.resumed);
    await settle();
    expect(lastLease(ta)!['checkoutId'], 'main');
  });

  test('paused and detached release the lease too', () async {
    final lifecycle = container.read(appLifecycleStateProvider.notifier);
    for (final state in [AppLifecycleState.paused, AppLifecycleState.detached]) {
      lifecycle.set(AppLifecycleState.resumed);
      await settle();
      lifecycle.set(state);
      await settle();
      expect(lastLease(ta)!['checkoutId'], isNull, reason: state.name);
    }
  });

  test('an unfocused but visible window keeps its lease', () async {
    final before = leases(ta).length;
    container
        .read(appLifecycleStateProvider.notifier)
        .set(AppLifecycleState.inactive);
    await settle();
    expect(leases(ta), hasLength(before));
    expect(lastLease(ta)!['checkoutId'], 'main');
  });

  test('an identical lease is not sent twice', () async {
    final before = leases(ta).length;
    container.read(_checkout.notifier).set('main');
    container
        .read(visibleWorkspaceViewProvider.notifier)
        .set(WorkspaceView.files);
    await settle();
    expect(leases(ta), hasLength(before));
  });

  test('a re-establish re-sends the current lease', () async {
    container.read(_checkout.notifier).set('wt1');
    await settle();
    final before = leases(ta).length;

    ta.setEstablished(true);
    await settle();

    expect(leases(ta), hasLength(before + 1));
    expect(lastLease(ta)!['checkoutId'], 'wt1');
  });
}
