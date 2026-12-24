// The Orchestrator's Tasks tab in the real shell: how the phone reaches it, how
// each session keeps its own view, and what the project is left with.
import 'package:antgrid/lead/lead_open_task.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/pending_lead_task.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/session_workspace_state.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/screens/workspace_shell.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/widgets/agent_panel.dart';
import 'package:antgrid/widgets/lead/lead_status_bar.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:antgrid/widgets/lead/lead_tasks_body.dart';
import 'package:antgrid/widgets/lead/lead_tasks_tab_view.dart';
import 'package:antgrid/widgets/mobile_bottom_nav.dart';
import 'package:antgrid/widgets/projects_drawer.dart';
import 'package:antgrid/widgets/workspace_panel.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/workspace_shell_harness.dart';
import '../lead/lead_fixtures.dart';
import '../widgets/lead/lead_chat_harness.dart' show harnessEntry;

final _state =
    NotifierProvider<ValueController<LeadStateModel?>, LeadStateModel?>(
      () => ValueController(leadStateFixture()),
    );

const _lead = (entryId: testAgentDeviceId, sessionId: 's-lead');

/// The shell on an Orchestrator project with no session focused yet, so each
/// test can arrange a session's stored layout before it is shown.
Future<void> _withShell(
  WidgetTester tester,
  Future<void> Function(ProviderContainer container) body, {
  bool phone = true,
}) async {
  try {
    debugDefaultTargetPlatformOverride = phone
        ? TargetPlatform.android
        : TargetPlatform.windows;
    tester.view.physicalSize = phone
        ? const Size(400, 800)
        : const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = await pumpWorkspaceShell(
      tester,
      extraOverrides: [
        focusedLeadSupportedProvider.overrideWithValue(true),
        focusedLeadStateProvider.overrideWith((ref) => ref.watch(_state)),
        focusedLeadTaskDetailProvider.overrideWith(
          (ref, taskId) => const AsyncData(null),
        ),
        leadRequestFnProvider.overrideWithValue(
          (action) async => const LeadOk({}),
        ),
        freshSessionsStateProvider.overrideWithValue(
          SessionsState(
            projectId: testAgentDeviceId,
            sessions: [harnessEntry('s-lead', role: 'lead'), harnessEntry('s-other')],
          ),
        ),
      ],
    );
    await settleShell(tester);
    await body(container);
    // The view lease's requests wait on replies the fake transport never
    // sends; let their timeouts run so no timer outlives the test.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 40));
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

Future<void> _focus(
  WidgetTester tester,
  ProviderContainer c,
  String sessionId,
) async {
  c.read(activeSessionIdProvider.notifier).set(sessionId);
  await settleShell(tester);
}

/// What a tap on a task or a count in the chat calls.
(BuildContext, WidgetRef) _inShell(WidgetTester tester) {
  final state = tester.state(find.byType(WorkspaceShell));
  return (state.context, (state as ConsumerState).ref);
}

Future<void> _openTask(WidgetTester tester, {String taskId = 't1'}) async {
  final (context, ref) = _inShell(tester);
  openLeadTask(context, ref, sessionId: 's-lead', taskId: taskId);
  await settleShell(tester);
}

Future<void> _openList(WidgetTester tester) async {
  final (context, ref) = _inShell(tester);
  openLeadTasks(context, ref, 's-lead');
  await settleShell(tester);
}

/// The open view, as the phone's bar marks it.
WorkspaceView _marked(WidgetTester tester) =>
    tester.widget<MobileBottomNav>(find.byType(MobileBottomNav)).selected;

Finder _tabLabel(String label) => find.descendant(
  of: find.byType(MobileBottomNav),
  matching: find.text(label),
);

void main() {
  testWidgets('phone: opening a task from the chat shows it in the Tasks tab, '
      'and Back returns to the list before leaving the page', (tester) async {
    await _withShell(tester, (c) async {
      await _focus(tester, c, 's-lead');
      expect(find.byType(AgentPanel), findsOneWidget);

      await _openTask(tester);

      expect(find.byType(AgentPanel), findsNothing);
      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.tasks);
      expect(_marked(tester), WorkspaceView.tasks);
      expect(find.byType(LeadTaskPanel).hitTestable(), findsOneWidget);
      // The tab's page, not a sheet over the app: the bar stays under it.
      expect(
        tester.getRect(find.byType(LeadTaskPanel)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(MobileBottomNav)).top),
      );

      await tester.binding.handlePopRoute();
      await settleShell(tester);

      expect(find.byType(LeadTaskPanel), findsNothing);
      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.tasks);
      expect(find.text(kLeadDecisionsTitle).hitTestable(), findsOneWidget);
    });
  });

  testWidgets('phone: a session saved on Tasks shows Files until the tab is '
      'offered, then Tasks', (tester) async {
    await _withShell(tester, (c) async {
      c.read(_state.notifier).set(null);
      c
          .read(sessionWorkspaceStateProvider(_lead).notifier)
          .update(
            (s) => s.copyWith(
              initialized: true,
              selectedView: WorkspaceView.tasks,
              mobilePage: 1,
            ),
          );
      await _focus(tester, c, 's-lead');

      expect(_marked(tester), WorkspaceView.files);
      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.files);
      expect(_tabLabel('Tasks'), findsNothing);

      c.read(_state.notifier).set(leadStateFixture());
      await settleShell(tester);

      expect(_marked(tester), WorkspaceView.tasks);
      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.tasks);
      expect(find.byType(LeadTasksTabView).hitTestable(), findsOneWidget);
    });
  });

  testWidgets('each session keeps its own view across a switch, and Tasks '
      'never becomes the project default', (tester) async {
    await _withShell(tester, (c) async {
      await _focus(tester, c, 's-lead');
      final (_, ref) = _inShell(tester);
      revealWorkspaceView(ref, WorkspaceView.git);
      await settleShell(tester);
      final service = c.read(preferencesServiceProvider);
      expect(service.current.workspaceViewIndex, WorkspaceView.git.index);

      await tester.tap(_tabLabel('Tasks'));
      await settleShell(tester);
      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.tasks);
      expect(service.current.workspaceViewIndex, WorkspaceView.git.index);

      await _focus(tester, c, 's-other');
      // The other session is on its own page, with no Tasks to show.
      expect(c.read(visibleWorkspaceViewProvider), isNot(WorkspaceView.tasks));
      expect(c.read(visibleWorkspaceViewsProvider), isNot(contains(WorkspaceView.tasks)));

      await _focus(tester, c, 's-lead');
      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.tasks);
      expect(_marked(tester), WorkspaceView.tasks);
    });
  });

  testWidgets('phone: closing the Orchestrator while on Tasks falls back to a '
      'marked Files tab', (tester) async {
    await _withShell(tester, (c) async {
      await _focus(tester, c, 's-lead');
      await _openList(tester);
      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.tasks);

      c
          .read(_state.notifier)
          .set(leadStateFixture(lead: leadRunJson(status: 'closed')));
      await settleShell(tester);

      expect(_tabLabel('Tasks'), findsNothing);
      expect(_marked(tester), WorkspaceView.files);
      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.files);
    });
  });

  testWidgets('phone: revealing Tasks from the open drawer closes it', (
    tester,
  ) async {
    await _withShell(tester, (c) async {
      await _focus(tester, c, 's-lead');
      c.read(openDrawerProvider)!();
      await settleShell(tester);
      expect(find.byType(ProjectsDrawer), findsOneWidget);

      await _openList(tester);

      expect(find.byType(ProjectsDrawer), findsNothing);
      expect(find.byType(LeadTasksTabView).hitTestable(), findsOneWidget);
    });
  });

  testWidgets('desktop: a session without the Tasks tab does not build its '
      'lists behind the tab shown', (tester) async {
    await _withShell(phone: false, tester, (c) async {
      final lists = find.byType(LeadTasksBody, skipOffstage: false);
      await _focus(tester, c, 's-lead');
      final (_, ref) = _inShell(tester);
      revealWorkspaceView(ref, WorkspaceView.files);
      await settleShell(tester);
      expect(lists, findsOneWidget);

      await _focus(tester, c, 's-other');
      revealWorkspaceView(ref, WorkspaceView.files);
      await settleShell(tester);
      expect(find.byType(WorkspacePanel), findsOneWidget);
      expect(lists, findsNothing);
    });
  });

  testWidgets('desktop: the Tasks tab docks beside the chat', (tester) async {
    await _withShell(phone: false, tester, (c) async {
      await _focus(tester, c, 's-lead');
      await _openTask(tester);

      expect(c.read(visibleWorkspaceViewProvider), WorkspaceView.tasks);
      expect(
        tester.getRect(find.byType(LeadTaskPanel)).left,
        greaterThanOrEqualTo(tester.getRect(find.byType(AgentPanel)).right),
      );
    });
  });

  for (final (name, ask) in <(String, void Function(ProviderContainer))>[
    (
      'a notification task',
      (c) => c
          .read(pendingLeadTaskProvider.notifier)
          .set(
            const PendingLeadTask(
              entryId: testAgentDeviceId,
              sessionId: 's-lead',
              taskId: 't1',
            ),
          ),
    ),
    (
      "the sidebar's review link",
      (c) => c.read(leadTasksRequestProvider.notifier).set('s-lead'),
    ),
  ]) {
    testWidgets('phone: $name brings the chat forward, once', (tester) async {
      await _withShell(tester, (c) async {
        await _focus(tester, c, 's-lead');
        await _openList(tester);
        expect(find.byType(AgentPanel), findsNothing);

        requestAgentPage(c);
        ask(c);
        await settleShell(tester);
        expect(find.byType(AgentPanel), findsOneWidget);

        // Whether or not the chat answered it, the user is not held there.
        final (_, ref) = _inShell(tester);
        revealWorkspaceView(ref, WorkspaceView.files);
        await settleShell(tester);
        expect(find.byType(AgentPanel), findsNothing);
      });
    });
  }

  testWidgets('desktop: a request brings the chat back from an expanded panel', (
    tester,
  ) async {
    await _withShell(phone: false, tester, (c) async {
      await _focus(tester, c, 's-lead');
      await _openList(tester);
      tester
          .widget<WorkspacePanel>(find.byType(WorkspacePanel))
          .onToggleExpand!();
      await settleShell(tester);
      expect(find.byType(AgentPanel), findsNothing);

      requestAgentPage(c);
      c.read(leadTasksRequestProvider.notifier).set('s-lead');
      await settleShell(tester);

      expect(find.byType(AgentPanel), findsOneWidget);
    });
  });

  testWidgets('a notification for a closed chat moves the page only once', (
    tester,
  ) async {
    await _withShell(tester, (c) async {
      c
          .read(_state.notifier)
          .set(leadStateFixture(lead: leadRunJson(status: 'closed')));
      await _focus(tester, c, 's-lead');
      requestAgentPage(c);
      c
          .read(pendingLeadTaskProvider.notifier)
          .set(
            const PendingLeadTask(
              entryId: testAgentDeviceId,
              sessionId: 's-lead',
              taskId: 't1',
            ),
          );
      await settleShell(tester);
      final (_, ref) = _inShell(tester);
      revealWorkspaceView(ref, WorkspaceView.files);
      await settleShell(tester);
      expect(find.byType(AgentPanel), findsNothing);

      await _focus(tester, c, 's-other');
      await _focus(tester, c, 's-lead');
      expect(find.byType(AgentPanel), findsNothing);
    });
  });
}
