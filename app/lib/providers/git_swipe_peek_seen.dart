import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/storage_scope.dart';
import 'demo_mode.dart';

/// Public so tests can seed the answer.
final gitSwipePeekSeenKey = scopedStorageKey('antgrid.git_swipe_peek_seen.v1');

/// Whether the one-time swipe hint on the Git list has already played.
///
/// Per install rather than per project: it teaches a gesture, not a fact about
/// a repository. The demo reads as seen so it never peeks and never writes.
class GitSwipePeekSeen extends AsyncNotifier<bool> {
  /// Cacheless [SharedPreferencesAsync] rather than a `WithCache` store: those
  /// are opened in `main()` and injected through a throwing override, which
  /// the GitPanel suites do not install.
  @override
  Future<bool> build() async {
    if (ref.watch(demoModeProvider)) return true;
    return await _prefs().getBool(gitSwipePeekSeenKey) ?? false;
  }

  Future<void> markSeen() async {
    if (ref.read(demoModeProvider) || state.value == true) return;
    state = const AsyncData(true);
    await _prefs().setBool(gitSwipePeekSeenKey, true);
  }

  SharedPreferencesAsync _prefs() =>
      SharedPreferencesAsync(options: desktopSharedPreferencesOptions);
}

final gitSwipePeekSeenProvider =
    AsyncNotifierProvider<GitSwipePeekSeen, bool>(GitSwipePeekSeen.new);
