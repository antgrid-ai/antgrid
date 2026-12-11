import 'package:antgrid/models/session_attention.dart';
import 'package:antgrid/providers/project_work_status.dart';
import 'package:antgrid/providers/session_attention.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _a = SessionAttention(message: 'Which file?', since: 1);
const _b = SessionAttention(since: 2);

void main() {
  late ProviderContainer container;
  late SessionAttentionController attention;

  setUp(() {
    container = ProviderContainer();
    attention = container.read(sessionAttentionProvider.notifier);
  });
  tearDown(() => container.dispose());

  Map<String, SessionAttention> read() =>
      container.read(sessionAttentionProvider);

  group('setMachine', () {
    test('replaces the machine\'s entries and leaves other machines alone', () {
      attention.setMachine('M.', {
        'M.p': {'s1': _a},
        'M.q': {'s2': _b},
      });
      attention.setMachine('N.', {
        'N.p': {'s1': _b},
      });

      attention.setMachine('M.', {
        'M.q': {'s2': _b},
      });

      expect(read(), {
        recentStatusKey('M.q', 's2'): _b,
        recentStatusKey('N.p', 's1'): _b,
      });
    });

    test('an empty advert retires every entry of the machine', () {
      attention.setMachine('M.', {
        'M.p': {'s1': _a},
      });
      attention.setMachine('M.', const {});
      expect(read(), isEmpty);
    });
  });

  group('setLocal', () {
    test('replaces bare-key entries and keeps remote ones', () {
      attention.setMachine('M.', {
        'M.p': {'s1': _a},
      });
      attention.setLocal({
        'p': {'s1': _a},
        'q': {'s1': _b},
      });

      attention.setLocal({
        'q': {'s1': _b},
      });

      expect(read(), {
        recentStatusKey('M.p', 's1'): _a,
        recentStatusKey('q', 's1'): _b,
      });
    });
  });
}
