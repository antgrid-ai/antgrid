// Which workspace tabs are on offer: Tasks belongs to the project's current
// Orchestrator chat alone, and must not blink away while a reconnect leaves the
// state unknown.
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart';
import '../widgets/lead/lead_chat_harness.dart' show harnessEntry;

final _sessions = SessionsState(
  projectId: 'p',
  sessions: [harnessEntry('s-lead', role: 'lead'), harnessEntry('s-other')],
);

final _state =
    NotifierProvider<ValueController<LeadStateModel?>, LeadStateModel?>(
      () => ValueController(leadStateFixture()),
    );
final _fresh =
    NotifierProvider<ValueController<SessionsState?>, SessionsState?>(
      () => ValueController(_sessions),
    );

(ProviderContainer, List<WorkspaceView> Function()) _container({
  bool supported = true,
  String? session = 's-lead',
}) {
  final c = ProviderContainer(
    overrides: [
      focusedLeadSupportedProvider.overrideWithValue(supported),
      focusedLeadStateProvider.overrideWith((ref) => ref.watch(_state)),
      freshSessionsStateProvider.overrideWith((ref) => ref.watch(_fresh)),
    ],
  );
  addTearDown(c.dispose);
  if (session != null) c.read(activeSessionIdProvider.notifier).set(session);
  final sub = c.listen(visibleWorkspaceViewsProvider, (_, _) {});
  return (c, sub.read);
}

void main() {
  final without = [
    for (final v in WorkspaceView.values)
      if (v != WorkspaceView.tasks) v,
  ];

  test('the current Orchestrator chat offers every view, Tasks last', () {
    final (_, views) = _container();
    expect(views(), WorkspaceView.values);
    expect(views().last, WorkspaceView.tasks);
  });

  test('no other chat offers Tasks', () {
    expect(_container(session: null).$2(), without);
    expect(_container(session: 's-other').$2(), without);
    expect(_container(supported: false).$2(), without);
  });

  test('closing the Orchestrator takes the tab away', () {
    final (c, views) = _container();
    c
        .read(_state.notifier)
        .set(leadStateFixture(lead: leadRunJson(status: 'closed')));
    expect(views(), without);
  });

  test('a reconnect that loses the state or the sessions keeps the tab', () {
    final (c, views) = _container();
    c.read(_state.notifier).set(null);
    expect(views(), WorkspaceView.values);
    c.read(_state.notifier).set(leadStateFixture());
    c.read(_fresh.notifier).set(null);
    expect(views(), WorkspaceView.values);
  });

  test('switching session while the state is unknown does not carry the tab '
      'over, and it returns once known', () {
    final (c, views) = _container();
    c.read(_state.notifier).set(null);
    c.read(activeSessionIdProvider.notifier).set('s-other');
    expect(views(), without);
    c.read(activeSessionIdProvider.notifier).set('s-lead');
    expect(views(), without);
    c.read(_state.notifier).set(leadStateFixture());
    expect(views(), WorkspaceView.values);
  });
}
