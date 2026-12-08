import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/app_toast.dart';

/// The app's one toast stack, rendered by the [AppToastHost] that `main.dart`
/// mounts around the Navigator.
///
/// Provider-owned for the same reason `rootNavigatorKeyProvider` is: some
/// callers speak long after their widget is gone and hold a
/// [ProviderContainer] rather than a `BuildContext`. A provider rather than a
/// top-level global so each test container gets its own.
final appToasterProvider = Provider<AppToaster>((ref) {
  final toaster = AppToaster();
  ref.onDispose(toaster.dispose);
  return toaster;
});
