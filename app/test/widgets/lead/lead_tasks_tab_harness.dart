import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/providers/sessions.dart' show activeSessionIdProvider;
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/widgets/lead/lead_tasks_tab_view.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

typedef LeadTasksTabRig = ({
  ProviderContainer container,
  void Function(LeadStateModel?) frame,
});

/// Mounts the real Tasks tab for [sessionId], under [above] when given. The
/// caller settles it: a loading indicator never lets the tree go idle.
Future<LeadTasksTabRig> pumpLeadTasksTab(
  WidgetTester tester, {
  required LeadStateModel? state,
  required Size size,
  required DateTime now,
  String? sessionId = 's1',
  WorkspaceView visible = WorkspaceView.tasks,
  Future<LeadOutcome> Function(Map<String, Object?> action)? request,
  List<Override> overrides = const [],
  LeadTaskDetailModel? detail,
  Widget? above,
  TransitionBuilder? builder,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final frame = NotifierProvider<LeadTestFrame, LeadStateModel?>(
    () => LeadTestFrame(state),
  );
  final container = ProviderContainer(
    overrides: [
      focusedLeadSupportedProvider.overrideWithValue(true),
      focusedLeadStateProvider.overrideWith((ref) => ref.watch(frame)),
      focusedLeadTaskDetailProvider.overrideWith(
        // The real one answers from the frame, so it has nothing without one.
        (ref, id) => AsyncData(ref.watch(frame) == null ? null : detail),
      ),
      leadRequestFnProvider.overrideWithValue(
        request ?? (_) async => const LeadOk({}),
      ),
      visibleWorkspaceViewsProvider.overrideWithBuild(
        (_, _) => WorkspaceView.values,
      ),
      nowMinuteProvider.overrideWith((ref) => Stream.value(now)),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  container.read(activeSessionIdProvider.notifier).set(sessionId);
  container.read(visibleWorkspaceViewProvider.notifier).set(visible);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: builder,
        home: AbCarbonScope(
          density: size.width < 600
              ? CarbonDensity.touch
              : CarbonDensity.compact,
          child: Scaffold(
            body: Column(
              children: [?above, const Expanded(child: LeadTasksTabView())],
            ),
          ),
        ),
      ),
    ),
  );
  return (container: container, frame: container.read(frame.notifier).set);
}

Finder leadButton(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && (w.label ?? w.semanticLabel) == label,
);
