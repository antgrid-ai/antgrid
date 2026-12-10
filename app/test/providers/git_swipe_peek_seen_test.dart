import 'package:antgrid/config/storage_scope.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/git_swipe_peek_seen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/prefs_test_mock.dart';

Future<bool?> _stored() => SharedPreferencesAsync(
  options: desktopSharedPreferencesOptions,
).getBool(gitSwipePeekSeenKey);

ProviderContainer _container() {
  final c = ProviderContainer();
  addTearDown(c.dispose);
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('defaults to not seen', () async {
    useInMemoryPrefs();
    expect(await _container().read(gitSwipePeekSeenProvider.future), isFalse);
  });

  test('markSeen persists and a fresh container reads true', () async {
    useInMemoryPrefs();
    final first = _container();
    await first.read(gitSwipePeekSeenProvider.future);
    await first.read(gitSwipePeekSeenProvider.notifier).markSeen();

    expect(first.read(gitSwipePeekSeenProvider).value, isTrue);
    expect(await _stored(), isTrue);
    expect(await _container().read(gitSwipePeekSeenProvider.future), isTrue);
  });

  test('a seeded key reads true', () async {
    useInMemoryPrefs({gitSwipePeekSeenKey: true});
    expect(await _container().read(gitSwipePeekSeenProvider.future), isTrue);
  });

  test('the demo reads seen and markSeen writes nothing', () async {
    useInMemoryPrefs();
    final c = _container();
    c.read(demoModeProvider.notifier).set(true);
    expect(await c.read(gitSwipePeekSeenProvider.future), isTrue);

    await c.read(gitSwipePeekSeenProvider.notifier).markSeen();

    expect(await _stored(), isNull);
  });
}
