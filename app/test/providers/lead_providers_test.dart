import 'dart:async';

import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/fake_project_session.dart';
import '../helpers/prefs_test_mock.dart';
import '../lead/lead_fixtures.dart';

AgentDescriptor _tool(String id, {bool? leadCapable}) => AgentDescriptor(
  tool: id,
  label: id,
  chatCapable: true,
  judgeCapable: false,
  handlerTerminal: false,
  handlerChat: false,
  leadCapable: leadCapable,
);

int _count(FakeAgentTransport t, String kind) => t.sent
    .where(
      (m) =>
          m['type'] == 'lead:request' && (m['action'] as Map)['kind'] == kind,
    )
    .length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  test('leadStateProvider is null for a cold project and never warms it', () async {
    var built = 0;
    final c = ProviderContainer(
      overrides: [
        projectSessionFactoryProvider.overrideWithValue((ref, id) async {
          built++;
          return newFakeProjectSession(FakeAgentTransport(), projectId: id);
        }),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(leadStateProvider('p'), (_, _) {});
    await Future<void>.delayed(Duration.zero);
    expect(sub.read().value, isNull);
    expect(built, 0);
    expect(c.read(leadServiceProvider('p')), isNull);
  });

  group('warm project', () {
    late FakeAgentTransport t;
    late ProviderContainer c;

    setUp(() async {
      t = FakeAgentTransport();
      c = ProviderContainer(
        overrides: [
          projectSessionFactoryProvider.overrideWithValue(
            (ref, id) async => newFakeProjectSession(t, projectId: id),
          ),
        ],
      );
      addTearDown(c.dispose);
      await c.read(projectSessionProvider('p').future);
    });

    Future<void> frame(List<Map<String, dynamic>> tasks) async {
      t.emit('lead:state', leadStateFrame(tasks));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
    }

    test('leadTaskDetailProvider answers a draft without a request', () async {
      final draft = leadDraftDetail('d1');
      c.listen(leadStateProvider('p'), (_, _) {});
      await frame([draft]);
      const key = (entryId: 'p', taskId: 'd1');
      final detail = await c.read(leadTaskDetailProvider(key).future);
      expect(detail?.id, 'd1');
      expect(_count(t, 'get_task'), 0);
    });

    test('leadTaskDetailProvider refetches only when the task summary changes', () async {
      const key = (entryId: 'p', taskId: '1');
      c.listen(leadStateProvider('p'), (_, _) {});
      c.listen(leadTaskDetailProvider(key), (_, _) {});
      await frame([leadTaskSummary('1'), leadTaskSummary('2')]);
      await Future<void>.delayed(Duration.zero);
      expect(_count(t, 'get_task'), 1);

      await frame([leadTaskSummary('1'), leadTaskSummary('2', title: 'Renamed')]);
      await Future<void>.delayed(Duration.zero);
      expect(_count(t, 'get_task'), 1);

      await frame([leadTaskSummary('1', title: 'Changed'), leadTaskSummary('2')]);
      await Future<void>.delayed(Duration.zero);
      expect(_count(t, 'get_task'), 2);
    });
  });

  test('leadServiceProvider is null while a closed session is replaced', () async {
    var gate = Completer<void>();
    final c = ProviderContainer(
      overrides: [
        projectSessionFactoryProvider.overrideWithValue((ref, id) async {
          await gate.future;
          return newFakeProjectSession(FakeAgentTransport(), projectId: id);
        }),
      ],
    );
    addTearDown(c.dispose);
    gate.complete();
    await c.read(projectSessionProvider('p').future);
    c.listen(leadServiceProvider('p'), (_, _) {});
    expect(c.read(leadServiceProvider('p')), isNotNull);

    gate = Completer<void>();
    c.invalidate(projectSessionProvider('p'));
    expect(c.read(leadServiceProvider('p')), isNull);

    gate.complete();
    await c.read(projectSessionProvider('p').future);
    expect(c.read(leadServiceProvider('p')), isNotNull);
  });

  test('machineLeadSupportProvider follows the descriptors per machine', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(machineAgentDescriptorsProvider.notifier);
    n.setMachine('m1', [_tool('claude', leadCapable: true)]);
    n.setMachine('m2', [_tool('claude', leadCapable: false)]);
    final support = c.read(machineLeadSupportProvider);
    expect(leadSupportedOn(support, 'm1'), isTrue);
    expect(leadSupportedOn(support, 'm2'), isFalse);
    expect(leadSupportedOn(support, 'unknown'), isFalse);
    n.clearMachine('m1');
    expect(leadSupportedOn(c.read(machineLeadSupportProvider), 'm1'), isFalse);
  });

  test('clearRemote keeps the local machine', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(machineAgentDescriptorsProvider.notifier);
    n.setMachine(kLocalMachineKey, [_tool('claude', leadCapable: true)]);
    n.setMachine('m1', [_tool('claude', leadCapable: true)]);
    n.clearRemote();
    expect(c.read(machineAgentDescriptorsProvider).keys, [kLocalMachineKey]);
  });
}
