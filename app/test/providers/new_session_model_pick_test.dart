import 'dart:io';

import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/models/capability_catalog.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/capability_catalog.dart';
import 'package:antgrid/providers/new_session_action.dart';
import 'package:antgrid/providers/new_session_model_pick.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/capability_catalog_cache.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

const _projectId = 'p1';
const _key = 'local__claude-code';

const _opus = AgentCapabilityModel(
  id: 'opus',
  name: 'Opus',
  efforts: ['low', 'high'],
  defaultEffort: 'high',
);
const _haiku = AgentCapabilityModel(id: 'haiku', name: 'Haiku');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer containerWith({List<Override> overrides = const []}) {
    final root = Directory.systemTemp.createTempSync('catalog');
    addTearDown(() => root.deleteSync(recursive: true));
    final c = ProviderContainer(
      overrides: [
        capabilityCatalogCacheProvider.overrideWithValue(
          CapabilityCatalogCache.testInstance(root: root.path),
        ),
        selectedTargetProjectProvider.overrideWith(
          () => ValueController(
            const PickerProject(
              id: _projectId,
              name: 'p1',
              detail: '/tmp/p1',
              isLocal: true,
            ),
          ),
        ),
        ...overrides,
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  void seed(ProviderContainer c, {String? lastModel, String? lastEffort}) {
    c
        .read(capabilityCatalogProvider.notifier)
        .remember(
          _key,
          CapabilityCatalog(
            models: const [_opus, _haiku],
            lastModelId: lastModel,
            lastEffortId: lastEffort,
          ),
        );
  }

  group('newSessionModelCapabilitiesProvider', () {
    test('is null until this machine has listed the agent\'s models', () {
      final c = containerWith();
      expect(c.read(newSessionModelCapabilitiesProvider), isNull);
    });

    test('opens on the last selection seen for this machine and agent', () {
      final c = containerWith();
      seed(c, lastModel: 'opus', lastEffort: 'low');
      final caps = c.read(newSessionModelCapabilitiesProvider)!;
      expect(caps.currentModelId, 'opus');
      expect(caps.currentEffortId, 'low');
    });

    test('a draft beats the last selection, but only for its own catalog', () {
      final c = containerWith();
      seed(c, lastModel: 'opus');
      c.read(newSessionModelDraftProvider.notifier).set((
        catalogKey: 'machine:other__claude-code',
        modelId: 'haiku',
        effortId: null,
      ));
      expect(
        c.read(newSessionModelCapabilitiesProvider)!.currentModelId,
        'opus',
      );
      c.read(newSessionModelDraftProvider.notifier).set((
        catalogKey: _key,
        modelId: 'haiku',
        effortId: null,
      ));
      expect(
        c.read(newSessionModelCapabilitiesProvider)!.currentModelId,
        'haiku',
      );
    });

    test('drops an effort the shown model does not offer', () {
      final c = containerWith();
      seed(c, lastModel: 'haiku', lastEffort: 'high');
      expect(
        c.read(newSessionModelCapabilitiesProvider)!.currentEffortId,
        isNull,
      );
    });
  });

  group('newSessionModelPicks', () {
    const shown = AgentCapabilities(
      sessionId: '',
      models: [_opus],
      currentModelId: 'opus',
      currentEffortId: 'low',
    );

    test('sends what was picked, model first', () {
      expect(
        newSessionModelPicks(shown, (
          catalogKey: _key,
          modelId: 'opus',
          effortId: 'low',
        ), _key),
        [('model', 'opus'), ('effort', 'low')],
      );
      expect(
        newSessionModelPicks(shown, (
          catalogKey: _key,
          modelId: null,
          effortId: 'low',
        ), _key),
        [('effort', 'low')],
      );
    });

    test('a remembered pick shown but never touched sends nothing', () {
      expect(newSessionModelPicks(shown, null, _key), isEmpty);
    });

    test('a pick for another catalog, or no longer shown, sends nothing', () {
      expect(
        newSessionModelPicks(shown, (
          catalogKey: 'machine:other__claude-code',
          modelId: 'opus',
          effortId: null,
        ), _key),
        isEmpty,
      );
      expect(
        newSessionModelPicks(shown, (
          catalogKey: _key,
          modelId: 'haiku',
          effortId: 'high',
        ), _key),
        isEmpty,
      );
    });
  });

  testWidgets('picking one half leaves the other unpicked', (tester) async {
    final c = containerWith();
    seed(c, lastModel: 'opus', lastEffort: 'low');
    late WidgetRef ref;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: Consumer(
          builder: (context, r, _) {
            ref = r;
            return const SizedBox();
          },
        ),
      ),
    );

    setNewSessionModelPick(ref, 'effort', 'high');
    expect(c.read(newSessionModelDraftProvider), (
      catalogKey: _key,
      modelId: null,
      effortId: 'high',
    ));
    setNewSessionModelPick(ref, 'model', 'haiku');
    expect(c.read(newSessionModelDraftProvider), (
      catalogKey: _key,
      modelId: 'haiku',
      effortId: 'high',
    ));
  });

  group('startNewSession with a model pick', () {
    Future<
      ({ProviderContainer c, FakeAgentTransport transport, List<String> order})
    >
    harness({required String mode, bool picked = true}) async {
      useInMemoryPrefs();
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);
      final transport = FakeAgentTransport();
      addTearDown(transport.dispose);
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: _projectId,
        transport: transport,
        mode: ProjectSessionMode.local,
        cachedSessionsStore: cache,
        onClose: transport.dispose,
      );
      addTearDown(session.close);
      final order = <String>[];
      final service = _RecordingSessionsService(session, cache, order);
      final c = containerWith(
        overrides: [
          ...stores.overrides,
          newSessionIsolationReadyProvider.overrideWithValue(true),
          newSessionChatCapableToolsProvider.overrideWith(
            (ref) async => {'claude-code'},
          ),
          projectSessionFactoryProvider.overrideWithValue(
            (Ref ref, String projectId) async => session,
          ),
          sessionsServiceProvider.overrideWithValue(service),
        ],
      );
      final tools = c.listen(newSessionChatCapableToolsProvider, (_, _) {});
      addTearDown(tools.close);
      await c.read(newSessionChatCapableToolsProvider.future);
      c.read(newSessionModeProvider.notifier).set(mode);
      c.read(newSessionPromptProvider.notifier).set('fix');
      seed(c, lastModel: 'opus');
      if (picked) {
        c.read(newSessionModelDraftProvider.notifier).set((
          catalogKey: _key,
          modelId: 'opus',
          effortId: 'low',
        ));
      }
      transport.sent.clear();
      service.onStart = () => order.addAll([
        for (final m in transport.sent)
          if (m['type'] == 'agent:set-config')
            'config:${m['key']}=${m['value']}',
      ]);
      return (c: c, transport: transport, order: order);
    }

    test('sends the pick for the created session before its start', () async {
      final h = await harness(mode: 'chat');

      await startNewSession(h.c);

      expect(h.order, [
        'create',
        'config:model=opus',
        'config:effort=low',
        'start',
      ]);
      final frames = h.transport.sent.where(
        (m) => m['type'] == 'agent:set-config',
      );
      expect(frames.map((m) => m['sessionId']).toSet(), {'s-new'});
      // The next composer opens on what was just used.
      final catalog = h.c.read(capabilityCatalogProvider)[_key]!;
      expect(catalog.lastModelId, 'opus');
      expect(catalog.lastEffortId, 'low');
      expect(h.c.read(newSessionModelDraftProvider), isNull);
    });

    test('a chat session whose pickers were never touched sends no pick, '
        'leaving the bridge its inherited setup', () async {
      final h = await harness(mode: 'chat', picked: false);

      await startNewSession(h.c);

      expect(h.order, ['create', 'start']);
    });

    test('a terminal session sends no pick', () async {
      final h = await harness(mode: 'terminal');

      await startNewSession(h.c);

      expect(h.order, ['create', 'start']);
    });
  });
}

class _RecordingSessionsService extends SessionsService {
  _RecordingSessionsService(
    super.session,
    CachedSessionsStore cache,
    this.order,
  ) : super.fromSession(cache: cache);

  final List<String> order;
  void Function() onStart = () {};

  @override
  Future<SessionEntry?> create({
    String? name,
    String? tool,
    String? command,
    String? args,
    String? mode,
    String approvalPolicy = 'default',
    String isolation = 'shared',
    String? baseBranch,
    String? requestId,
  }) async {
    order.add('create');
    return _entry('s-new');
  }

  @override
  Future<SessionEntry?> start(
    String id, {
    String? initialPrompt,
    bool raiseRefusal = false,
    String? requestId,
    Duration? connectWait,
  }) async {
    onStart();
    order.add('start');
    return _entry(id);
  }

  static SessionEntry _entry(String id) => SessionEntry(
    id: id,
    name: 'fix',
    createdAt: 0,
    lastUsedAt: 0,
    archived: false,
    running: true,
    checkoutId: 'main',
  );
}
