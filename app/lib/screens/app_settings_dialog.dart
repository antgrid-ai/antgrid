import 'package:carbon_flutter/carbon_flutter.dart' show showCarbonModal;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../navigation/nav_controller.dart';
import '../providers/ui_attention_providers.dart';
import 'app_settings_screen.dart';

/// Wraps a root that can show the workbench in [AppSettingsDialogHost] where
/// settings opens as a dialog. Every such root needs it: there the pane never
/// shows appSettings (see [paneSurfaceProvider]), so a root without the host
/// opens nothing at all. The Carbon scope is what the dialog route relays its
/// live theme from.
Widget withAppSettingsDialog(Widget child) => appSettingsOpensAsDialog
    ? AbCarbonScope(child: AppSettingsDialogHost(child: child))
    : child;

/// Keeps one settings dialog route in step with
/// `workbenchSurfaceProvider == WorkbenchSurface.appSettings`.
///
/// The surface stays the single source of truth so deep links, back/forward
/// history and the account footer keep working unchanged; this host only
/// mirrors it onto the navigator.
class AppSettingsDialogHost extends ConsumerStatefulWidget {
  const AppSettingsDialogHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppSettingsDialogHost> createState() =>
      _AppSettingsDialogHostState();
}

class _AppSettingsDialogHostState extends ConsumerState<AppSettingsDialogHost> {
  // The presentation in progress, if any. Callbacks compare by identity, so a
  // closed-then-reopened dialog cannot let the first one's late completion
  // close the second's surface.
  _Presentation? _shown;
  // A closed dialog stays mounted through its exit transition. Opening the
  // next one before it is gone would mount two settings screens at once, and
  // their section keys are global.
  bool _exiting = false;

  @override
  void initState() {
    super.initState();
    _scheduleSync();
  }

  @override
  void dispose() {
    final route = _shown?.route;
    _shown = null;
    if (route != null) {
      // Navigator state is locked while the tree is being torn down.
      WidgetsBinding.instance.addPostFrameCallback((_) => _remove(route));
    }
    super.dispose();
  }

  void _scheduleSync() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _sync();
  });

  void _sync() {
    final wanted =
        ref.read(workbenchSurfaceProvider) == WorkbenchSurface.appSettings;
    if (wanted && _shown == null && !_exiting) {
      _open();
    } else if (!wanted && _shown != null) {
      _close();
    }
  }

  void _open() {
    final shown = _shown = _Presentation();
    final done = showCarbonModal<void>(
      context,
      builder: (ctx) {
        // Also rebuilt during its exit transition, after done.then has let
        // go of it: only a presentation still in progress may claim it.
        if (identical(_shown, shown) && shown.route == null) {
          shown.route = ModalRoute.of<void>(ctx);
          // The surface may have moved on before the route could be captured.
          _scheduleSync();
        }
        return const AppSettingsScreen(
          presentation: AppSettingsPresentation.dialog,
        );
      },
    );
    done.then((_) {
      if (!identical(_shown, shown)) return;
      _shown = null;
      _awaitExit(shown.route);
      if (!mounted) return;
      if (ref.read(workbenchSurfaceProvider) == WorkbenchSurface.appSettings) {
        closeAppSettings(ref.container);
      }
    });
  }

  void _close() {
    final route = _shown?.route;
    // Route not captured yet: the builder schedules another sync once it is.
    if (route == null) return;
    _shown = null;
    _remove(route);
    _awaitExit(route);
  }

  void _awaitExit(Route<void>? route) {
    if (route is! TransitionRoute<void>) return;
    _exiting = true;
    route.completed.whenComplete(() {
      _exiting = false;
      if (mounted) _scheduleSync();
    });
  }

  void _remove(Route<void> route) {
    final navigator = route.navigator;
    if (navigator == null) return;
    // removeRoute, not pop, when something is stacked above the dialog:
    // popping would close that route instead.
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(workbenchSurfaceProvider, (prev, next) => _scheduleSync());
    return widget.child;
  }
}

/// One push of the settings route. showCarbonModal does not hand the route
/// back, so [route] is filled in when its builder first runs.
class _Presentation {
  Route<void>? route;
}
