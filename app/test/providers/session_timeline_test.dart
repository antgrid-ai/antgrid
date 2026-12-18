import 'package:antgrid/models/project_catalog.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/session_timeline.dart';
import 'package:antgrid/services/app_settings_service.dart'
    show showLeadSessionsProvider;
import 'package:antgrid/providers/value_controller.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

RecentSessionRow rowAt(
  String id,
  DateTime when, {
  String? machineUuid,
  int? lastUsedAt,
  String? role,
}) => RecentSessionRow(
  session: SessionEntry(
    id: id,
    name: id,
    createdAt: 0,
    lastUsedAt: lastUsedAt ?? when.millisecondsSinceEpoch,
    lastUserAt: when.millisecondsSinceEpoch,
    archived: false,
    running: false,
    role: role,
  ),
  origin: RecentOrigin(
    isLocal: machineUuid == null,
    registrationId: id,
    projectId: 'p',
    machineUuid: machineUuid,
    projectName: 'p',
    deviceName: 'd',
  ),
);

void main() {
  final now = DateTime(2026, 12, 9, 12);

  group('sessionDateGroupOf', () {
    int ms(DateTime d) => d.millisecondsSinceEpoch;

    test('a calendar day boundary, not a 24 hour span', () {
      final justAfterMidnight = DateTime(2026, 12, 9, 0, 1);
      expect(
        sessionDateGroupOf(ms(DateTime(2026, 12, 8, 23, 59)), justAfterMidnight),
        SessionDateGroup.yesterday,
      );
      expect(
        sessionDateGroupOf(ms(DateTime(2026, 12, 9, 0, 1)), justAfterMidnight),
        SessionDateGroup.today,
      );
    });

    test('exactly 7 days back is Previous 7 days, 8 days back is Older', () {
      expect(
        sessionDateGroupOf(ms(DateTime(2026, 12, 2, 8)), now),
        SessionDateGroup.previous7Days,
      );
      expect(
        sessionDateGroupOf(ms(DateTime(2026, 12, 7, 23)), now),
        SessionDateGroup.previous7Days,
      );
      expect(
        sessionDateGroupOf(ms(DateTime(2026, 12, 1, 23)), now),
        SessionDateGroup.older,
      );
    });

    test('a timestamp ahead of now is Today', () {
      expect(
        sessionDateGroupOf(ms(DateTime(2026, 12, 10)), now),
        SessionDateGroup.today,
      );
    });
  });

  group('groupSessionsByDate', () {
    test('omits empty buckets and sorts each by recency', () {
      final buckets = groupSessionsByDate([
        rowAt('old', DateTime(2026, 11, 1)),
        rowAt('t1', DateTime(2026, 12, 9, 8)),
        rowAt('t2', DateTime(2026, 12, 9, 11)),
      ], now);
      expect(buckets.map((b) => b.group), [
        SessionDateGroup.today,
        SessionDateGroup.older,
      ]);
      expect(buckets.first.rows.map((r) => r.session.id), ['t2', 't1']);
    });

    test('no rows, no buckets', () {
      expect(groupSessionsByDate(const [], now), isEmpty);
    });

    test('buckets by the user recency, not the agent-touched time', () {
      final buckets = groupSessionsByDate([
        rowAt(
          'agent-touched',
          DateTime(2026, 11, 1),
          lastUsedAt: DateTime(2026, 12, 9, 11).millisecondsSinceEpoch,
        ),
      ], now);
      expect(buckets.single.group, SessionDateGroup.older);
    });
  });

  group('scopedRecentSessionsProvider', () {
    final rows = [
      rowAt('here', DateTime(2026, 12, 9, 9)),
      rowAt('there', DateTime(2026, 12, 9, 10), machineUuid: 'mbp'),
    ];

    test('drops a row from an out-of-scope machine', () {
      final container = ProviderContainer(
        overrides: [
          recentSessionsProvider.overrideWith((_) => rows),
          scopedMachineIdsProvider.overrideWith((_) => {kLocalMachineKey}),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(scopedRecentSessionsProvider).map((r) => r.session.id), [
        'here',
      ]);
    });

    test('keeps in-scope rows most recent first', () {
      final container = ProviderContainer(
        overrides: [
          recentSessionsProvider.overrideWith((_) => rows),
          scopedMachineIdsProvider.overrideWith(
            (_) => {kLocalMachineKey, 'mbp'},
          ),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(scopedRecentSessionsProvider).map((r) => r.session.id), [
        'there',
        'here',
      ]);
    });

    test('demo rows survive an empty scope', () {
      final container = ProviderContainer(
        overrides: [
          demoModeProvider.overrideWith(() => ValueController(true)),
          recentSessionsProvider.overrideWith((_) => rows),
          scopedMachineIdsProvider.overrideWith((_) => <String>{}),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(scopedRecentSessionsProvider), hasLength(2));
    });
  });

  group('sessionDateBucketsProvider', () {
    test('buckets the scoped rows against the day provider', () {
      final container = ProviderContainer(
        overrides: [
          recentSessionsProvider.overrideWith(
            (_) => [rowAt('a', DateTime(2026, 12, 8, 9))],
          ),
          scopedMachineIdsProvider.overrideWith((_) => {kLocalMachineKey}),
          sessionDayProvider.overrideWith(() => _FixedDay(now)),
        ],
      );
      addTearDown(container.dispose);
      expect(
        container.read(sessionDateBucketsProvider).single.group,
        SessionDateGroup.yesterday,
      );
    });
  });

  group('sessionDayProvider', () {
    test('follows the wall clock, not elapsed timer time', () {
      fakeAsync((async) {
        var wall = DateTime(2026, 12, 9, 22);
        final container = ProviderContainer(
          overrides: [sessionClockProvider.overrideWithValue(() => wall)],
        );
        addTearDown(container.dispose);
        final seen = <DateTime>[];
        container.listen(
          sessionDayProvider,
          (_, next) => seen.add(next),
        );
        expect(container.read(sessionDayProvider).day, 9);

        // Same date: polling must not notify.
        wall = DateTime(2026, 12, 9, 23, 30);
        async.elapse(kSessionDayCheckInterval);
        expect(seen, isEmpty);

        // The wall clock jumps past midnight while little timer time passes.
        wall = DateTime(2026, 12, 10, 8);
        async.elapse(kSessionDayCheckInterval);
        expect(container.read(sessionDayProvider), wall);
        expect(seen, [wall]);
      });
    });

    test('refresh adopts a new date at once and ignores the same date', () {
      var wall = DateTime(2026, 12, 9, 22);
      final container = ProviderContainer(
        overrides: [sessionClockProvider.overrideWithValue(() => wall)],
      );
      addTearDown(container.dispose);
      container.read(sessionDayProvider);

      wall = DateTime(2026, 12, 9, 23);
      container.read(sessionDayProvider.notifier).refresh();
      expect(container.read(sessionDayProvider).hour, 22);

      wall = DateTime(2026, 12, 10, 7);
      container.read(sessionDayProvider.notifier).refresh();
      expect(container.read(sessionDayProvider), wall);
    });
  });

  group('hidden orchestrator sessions', () {
    test('date buckets exclude hidden orchestrator sessions', () {
      final container = ProviderContainer(
        overrides: [
          recentSessionsProvider.overrideWith(
            (_) => [
              rowAt('plain', DateTime(2026, 12, 9, 9)),
              rowAt('lead', DateTime(2026, 12, 9, 10), role: 'lead'),
            ],
          ),
          scopedMachineIdsProvider.overrideWith((_) => {kLocalMachineKey}),
          machineLeadSupportProvider.overrideWithValue(
            const {kLocalMachineKey: true},
          ),
          showLeadSessionsProvider.overrideWithValue(false),
          leadStateProvider('lead').overrideWith((_) => Stream.value(null)),
        ],
      );
      addTearDown(container.dispose);
      expect(
        container.read(scopedRecentSessionsProvider).map((r) => r.session.id),
        ['plain'],
      );
    });
  });
}

class _FixedDay extends SessionDayNotifier {
  _FixedDay(this._day);
  final DateTime _day;

  @override
  DateTime build() => _day;
}
