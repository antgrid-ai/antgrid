// A Lead row, or a worker it made, never gets the Handler tab: the bridge
// refuses to arm one, and an armed record left over from before must not
// bring the tab back.
import 'dart:async';

import 'package:antgrid/models/handler_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

SessionEntry _row({String? role, String? leadTaskId}) => SessionEntry(
  id: 's1',
  name: 'row',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
  role: role,
  leadTaskId: leadTaskId,
);

const _armed = HandlerSessionState(
  terminalId: 's1',
  runState: HandlerRunState.watching,
  pendingEscalations: 0,
  armedAt: 1,
  goal: 'goal',
  backlog: [],
  escalations: [],
);

final _question = HandlerEscalation(
  escalationId: 'e1',
  terminalId: 's1',
  question: 'q',
  reasoning: 'r',
  draftReply: 'd',
  urgency: 'normal',
  at: 1,
);

Future<List<WorkspaceView>> _viewsFor(
  SessionEntry row,
  HandlerState state,
) async {
  final states = StreamController<HandlerState>();
  // Not awaited: a guarded provider never subscribes, and closing a stream
  // nobody listens to never completes.
  addTearDown(() => unawaited(states.close()));
  final container = ProviderContainer(
    overrides: [
      activeSessionIdProvider.overrideWith(() => ValueController('s1')),
      activeSessionProvider.overrideWithValue(row),
      handlerStateProvider.overrideWith((ref) => states.stream),
    ],
  );
  addTearDown(container.dispose);
  container.listen(visibleWorkspaceViewsProvider, (_, _) {});
  states.add(state);
  await Future<void>.delayed(Duration.zero);
  return container.read(visibleWorkspaceViewsProvider);
}

void main() {
  const none = HandlerState.initial();

  test('a lead row never offers the Handler tab even when armed', () async {
    final views = await _viewsFor(
      _row(role: 'lead'),
      none.copyWith(sessions: {'s1': _armed}),
    );
    expect(views, isNot(contains(WorkspaceView.handler)));
  });

  test('a worker row never offers it with an escalation', () async {
    final views = await _viewsFor(
      _row(leadTaskId: 't1'),
      none.copyWith(escalations: [_question]),
    );
    expect(views, isNot(contains(WorkspaceView.handler)));
  });

  test('a plain armed row still offers it', () async {
    final views = await _viewsFor(
      _row(),
      none.copyWith(sessions: {'s1': _armed}),
    );
    expect(views, contains(WorkspaceView.handler));
  });
}
