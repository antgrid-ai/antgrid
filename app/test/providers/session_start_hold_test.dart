import 'package:antgrid/providers/session_start_hold.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a held id reads as held until it is released', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final hold = container.read(sessionStartHoldProvider.notifier);

    expect(hold.isHeld('s1'), isFalse);
    hold.hold('s1');
    expect(hold.isHeld('s1'), isTrue);
    expect(container.read(sessionStartHoldProvider), {'s1'});

    hold.release('s1');
    expect(hold.isHeld('s1'), isFalse);
    expect(container.read(sessionStartHoldProvider), isEmpty);
  });

  test('holds are per id and idempotent', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final hold = container.read(sessionStartHoldProvider.notifier);

    hold
      ..hold('s1')
      ..hold('s1')
      ..hold('s2');
    expect(container.read(sessionStartHoldProvider), {'s1', 's2'});

    hold.release('s1');
    hold.release('never-held');
    expect(container.read(sessionStartHoldProvider), {'s2'});
  });

  test('every change publishes a new set so listeners rebuild', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final seen = <Set<String>>[];
    container.listen(
      sessionStartHoldProvider,
      (_, next) => seen.add(next),
      fireImmediately: false,
    );
    final hold = container.read(sessionStartHoldProvider.notifier);

    hold.hold('s1');
    hold.release('s1');

    expect(seen, [
      {'s1'},
      isEmpty,
    ]);
  });
}
