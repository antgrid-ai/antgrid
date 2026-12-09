import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/machine_tags.dart';
import 'package:flutter_test/flutter_test.dart';

MachineInfo _machine(String id, String name) =>
    MachineInfo(id: id, name: name, isLocal: false, online: true);

void main() {
  group('shortMachineTag', () {
    test('takes the initials of the first two words', () {
      expect(shortMachineTag('DESKTOP-0LT318M'), 'D0');
      expect(shortMachineTag('Admins-Mac-mini.local'), 'AM');
      expect(shortMachineTag('MacBook Pro'), 'MB');
    });

    test('falls back to the first two letters of a single word', () {
      expect(shortMachineTag('build-box'), 'BB');
      expect(shortMachineTag('studio'), 'ST');
      expect(shortMachineTag('x'), 'X');
    });

    test('an empty name reads as a question mark', () {
      expect(shortMachineTag('  '), '?');
    });
  });

  group('machineShortTags', () {
    test('distinct tags stay as they are', () {
      final tags = machineShortTags([
        _machine('a', 'MacBook Pro'),
        _machine('b', 'build-box'),
      ]);
      expect(tags, {'a': 'MB', 'b': 'BB'});
    });

    test('colliding tags are numbered in directory order', () {
      final tags = machineShortTags([
        _machine('a', 'MacBook Pro'),
        _machine('b', 'MacBook Air'),
        _machine('c', 'build-box'),
      ]);
      expect(tags, {'a': 'M1', 'b': 'M2', 'c': 'BB'});
    });
  });
}
