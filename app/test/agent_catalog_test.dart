import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/lead/lead_capability.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/agent_catalog.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid/storage/agent_catalog_store.dart';

import 'helpers/prefs_test_mock.dart';

Map<String, dynamic> _wire(
  String tool, {
  String? label,
  bool chatCapable = false,
}) => {
  'tool': tool,
  'label': label ?? tool,
  'chatCapable': chatCapable,
};

AgentDescriptor _d(
  String tool, {
  String? label,
  bool chatCapable = false,
}) => AgentDescriptor(
  tool: tool,
  label: label ?? tool,
  chatCapable: chatCapable,
);

SessionEntry _session({String? tool, String? command}) => SessionEntry(
  id: 's1',
  name: 'a session',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
  tool: tool,
  command: command,
);

/// Lets the notifier's unawaited disk hydration — and the write it may chain
/// behind it — land.
Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(useInMemoryPrefs);

  group('AgentDescriptor.fromJson', () {
    test(
      'installation guide survives wire and cache without being required',
      () {
        final old = AgentDescriptor.fromJson(_wire('codex'))!;
        expect(old.installUrl, isNull);
        final wire = _wire('codex')
          ..['installUrl'] = 'https://developers.openai.com/codex/cli/';
        final described = AgentDescriptor.fromJson(wire)!;
        expect(AgentDescriptor.fromJson(described.toJson()), described);
        expect(described, isNot(old));
      },
    );
    test('parses a complete descriptor', () {
      final wire = _wire(
        'codex',
        label: 'Codex',
        chatCapable: true,
      );
      wire['approvalPolicies'] = {
        'terminal': ['default', 'bypass'],
        'chat': ['default', 'bypass'],
      };
      wire['approvalPolicyRisk'] = 'bypasses-approvals-and-sandbox';
      final d = AgentDescriptor.fromJson(wire);
      expect(d, isNotNull);
      expect(d!.label, 'Codex');
      expect(d.chatCapable, isTrue);
      expect(d.terminalApprovalPolicies, ['default', 'bypass']);
      expect(d.chatApprovalPolicies, ['default', 'bypass']);
      expect(d.approvalPolicyRisk, 'bypasses-approvals-and-sandbox');
    });

    test('an old bridge advertises no bypass capability', () {
      final d = AgentDescriptor.fromJson(_wire('codex'))!;
      expect(d.terminalApprovalPolicies, ['default']);
      expect(d.chatApprovalPolicies, ['default']);
    });

    test('drops a partial descriptor rather than defaulting its fields', () {
      // A missing field would otherwise become a confident `false`, which is the
      // exact failure the descriptor exists to remove.
      final partial = _wire('codex')..remove('chatCapable');
      expect(AgentDescriptor.fromJson(partial), isNull);
      final noLabel = _wire('codex')..remove('label');
      expect(AgentDescriptor.fromJson(noLabel), isNull);
      expect(AgentDescriptor.fromJson({..._wire('codex'), 'tool': ''}), isNull);
    });

    test('a descriptor from an older bridge with judgeCapable and handler still parses', () {
      final old = AgentDescriptor.fromJson({
        'tool': 'x',
        'label': 'X',
        'chatCapable': true,
        'judgeCapable': true,
        'handler': {'terminal': true, 'chat': false},
      });
      expect(old, isNotNull);
      expect(
        old,
        AgentDescriptor.fromJson({
          'tool': 'x',
          'label': 'X',
          'chatCapable': true,
        }),
      );
    });

    test('descriptors without judgeCapable or handler still parse', () {
      final d = AgentDescriptor.fromJson({
        'tool': 'x',
        'label': 'X',
        'chatCapable': true,
        'leadCapable': true,
      });
      expect(d, isNotNull);
      expect(machineSupportsLead([d!]), isTrue);
    });

    test('toJson carries neither judgeCapable nor handler', () {
      final json = AgentDescriptor.fromJson({
        ..._wire('codex'),
        'judgeCapable': true,
        'handler': {'terminal': true, 'chat': true},
      })!.toJson();
      expect(json.containsKey('judgeCapable'), isFalse);
      expect(json.containsKey('handler'), isFalse);
    });

    test('round-trips through toJson', () {
      final d = AgentDescriptor.fromJson(
        _wire('opencode', label: 'opencode', chatCapable: true),
      )!;
      expect(AgentDescriptor.fromJson(d.toJson()), d);
    });
  });

  group('parseAgentDescriptors', () {
    test('an absent array is empty, not a guess', () {
      expect(parseAgentDescriptors(null), isEmpty);
      expect(parseAgentDescriptors('nonsense'), isEmpty);
    });

    test('one malformed row degrades one agent, not all of them', () {
      final parsed = parseAgentDescriptors([
        _wire('codex'),
        {'tool': 'broken'},
        _wire('kilo'),
      ]);
      expect(parsed.map((d) => d.tool), ['codex', 'kilo']);
    });
  });

  group('agentCatalogProvider', () {
    test('merges adverts across machines, latest advert winning per key', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(agentCatalogProvider.notifier);

      notifier.merge([_d('codex', label: 'Codex')]);
      notifier.merge([
        _d('kilo', label: 'Kilo'),
        _d('codex', label: 'Codex 2'),
      ]);

      expect(container.read(agentCatalogProvider).keys, ['codex', 'kilo']);
      expect(container.read(agentCatalogProvider)['codex']!.label, 'Codex 2');
    });

    test('adverts differing only in orchestrator support leave the catalog alone', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(agentCatalogProvider.notifier);
      await _settle();
      notifier.merge([_d('claude')]);
      final before = container.read(agentCatalogProvider);
      final withLead = AgentDescriptor(
        tool: 'claude',
        label: 'claude',
        chatCapable: false,
        leadCapable: true,
      );
      notifier.merge([withLead]);
      expect(identical(container.read(agentCatalogProvider), before), isTrue);
      expect(container.read(agentCatalogProvider)['claude']!.leadCapable, isNull);
    });

    test('an empty advert is a no-op, never a clear', () {
      // An older bridge sends no descriptor at all; dropping the cache on it
      // would blank every label the moment such a machine connected.
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(agentCatalogProvider.notifier);

      notifier.merge([_d('codex', label: 'Codex')]);
      notifier.merge(const []);

      expect(container.read(agentCatalogProvider)['codex']!.label, 'Codex');
    });

    test('persists across containers', () async {
      final first = ProviderContainer();
      first.read(agentCatalogProvider.notifier).merge([
        _d('kilo', label: 'Kilo'),
      ]);
      await _settle();
      first.dispose();

      final second = ProviderContainer();
      addTearDown(second.dispose);
      second.read(agentCatalogProvider);
      await _settle();
      expect(second.read(agentCatalogProvider)['kilo']?.label, 'Kilo');
    });

    test(
      'a live advert outranks the disk read that was still in flight',
      () async {
        await AgentCatalogStore().write({'codex': _d('codex', label: 'stale')});

        final container = ProviderContainer();
        addTearDown(container.dispose);
        // Build, then merge before the hydration future completes.
        container.read(agentCatalogProvider);
        container.read(agentCatalogProvider.notifier).merge([
          _d('codex', label: 'fresh'),
        ]);
        await _settle();

        expect(container.read(agentCatalogProvider)['codex']!.label, 'fresh');
      },
    );

    test(
      'an advert that beats the disk read still leaves the cache on disk',
      () async {
        // The store REPLACES the blob, so an advert persisting from pre-hydration
        // state would drop every previously cached agent — and the union the
        // hydrate then builds in memory would never reach disk, making the loss
        // permanent across restarts.
        await AgentCatalogStore().write({'kilo': _d('kilo', label: 'Kilo')});

        final first = ProviderContainer();
        first.read(agentCatalogProvider);
        first.read(agentCatalogProvider.notifier).merge([
          _d('codex', label: 'Codex'),
        ]);
        await _settle();
        first.dispose();

        expect((await AgentCatalogStore().read()).keys, contains('kilo'));

        final second = ProviderContainer();
        addTearDown(second.dispose);
        second.read(agentCatalogProvider);
        await _settle();
        expect(
          second.read(agentCatalogProvider).keys,
          unorderedEquals(['kilo', 'codex']),
        );
      },
    );
  });

  group('sessionAgentDisplayLabel', () {
    test('names a cached row from the machine-independent catalog', () {
      expect(
        sessionAgentDisplayLabel(_session(tool: 'codex'), {
          'codex': _d('codex', label: 'Codex'),
        }),
        'Codex',
      );
    });

    test('an agent nothing has described renders its raw key', () {
      // Honesty over a guess: the app-side enum this replaced showed such an
      // agent as "Claude Code".
      expect(
        sessionAgentDisplayLabel(_session(tool: 'kilo'), const {}),
        'kilo',
      );
    });

    test('a custom launch command shows the command itself', () {
      expect(
        sessionAgentDisplayLabel(_session(command: 'npm run dev'), const {}),
        'npm run dev',
      );
    });
  });

  group('agentSupportsChatResolved', () {
    test('the target machine advert wins when it spoke', () {
      expect(
        agentSupportsChatResolved(
          const KnownAgent('codex'),
          wireChatCapable: const {'codex'},
          descriptor: _d('codex'),
        ),
        isTrue,
      );
      expect(
        agentSupportsChatResolved(
          const KnownAgent('codex'),
          wireChatCapable: const <String>{},
          descriptor: _d('codex', chatCapable: true),
        ),
        isFalse,
      );
    });

    test('falls back to the catalog when the target said nothing', () {
      expect(
        agentSupportsChatResolved(
          const KnownAgent('codex'),
          wireChatCapable: null,
          descriptor: _d('codex', chatCapable: true),
        ),
        isTrue,
      );
    });

    test('is null when neither the target nor the catalog has said', () {
      expect(
        agentSupportsChatResolved(
          const KnownAgent('kilo'),
          wireChatCapable: null,
          descriptor: null,
        ),
        isNull,
      );
    });

    test('stays unknown for a chat-capable agent nobody has described', () {
      // Guessing `true` from the app's own knowledge is the registry mirror
      // this surface deleted; the caller renders disabled with a reason.
      for (final tool in ['claude-code', 'codex', 'opencode']) {
        expect(
          agentSupportsChatResolved(
            KnownAgent(tool),
            wireChatCapable: null,
            descriptor: null,
          ),
          isNull,
          reason: tool,
        );
      }
    });

    test('a descriptor answers in both directions', () {
      expect(
        agentSupportsChatResolved(
          const KnownAgent('codex'),
          wireChatCapable: null,
          descriptor: _d('codex'),
        ),
        isFalse,
      );
      expect(
        agentSupportsChatResolved(
          const KnownAgent('codex'),
          wireChatCapable: const <String>{},
          descriptor: null,
        ),
        isFalse,
      );
    });

    test('a custom command is false, not unknown', () {
      // No registry entry, so nothing could carry a driver.
      expect(
        agentSupportsChatResolved(
          const CustomAgent(),
          wireChatCapable: null,
          descriptor: null,
        ),
        isFalse,
      );
    });
  });
}
