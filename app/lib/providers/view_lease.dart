import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/workspace_view.dart';
import '../project/project_session.dart';
import '../project/project_session_registry.dart';
import 'agent_transport.dart' show selectedRegistrationIdProvider;
import 'sessions.dart' show focusedCheckoutIdProvider;
import 'ui_attention_providers.dart' show appLifecycleStateProvider;
import 'visible_surface.dart' show visibleWorkspaceViewProvider;

/// Keep-alive binder: tells every open project's bridge what this client is
/// showing, so the bridge only pays for background git (status polling,
/// reads on watcher and agent events, fetch) on checkouts someone is looking
/// at.
///
/// Only the selected project carries a lease; every other open project is told
/// null, which is how a project switched away from stops being polled. `watch`,
/// not `listen` + `read`, for the same reason as
/// `checkoutActivationBinderProvider`.
final viewLeaseBinderProvider = Provider<void>((ref) {
  final selected = ref.watch(selectedRegistrationIdProvider);
  final checkoutId = ref.watch(focusedCheckoutIdProvider);
  final view = ref.watch(visibleWorkspaceViewProvider);
  final lifecycle = ref.watch(appLifecycleStateProvider);
  // `inactive` still counts: a visible desktop window that lost focus is
  // on screen. Only a window nobody can see releases the lease.
  final onScreen =
      lifecycle == AppLifecycleState.resumed ||
      lifecycle == AppLifecycleState.inactive;

  for (final id in ref.watch(projectSessionRegistryProvider)) {
    final session = ref.watch(projectSessionProvider(id)).value;
    if (session == null) continue;
    final ViewLease? lease = (id == selected && onScreen)
        ? (checkoutId: checkoutId, gitTab: view == WorkspaceView.git)
        : null;
    session.setViewLease(lease);
  }
});
