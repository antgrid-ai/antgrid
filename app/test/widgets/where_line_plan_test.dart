import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/widgets/new_session/new_session_composer.dart';

// Widths a desktop where line works with: "on" and "from" with their gaps, the
// gap before the toggle, the bare toggle, its word, the narrowest labelled
// trigger and the narrowest a project or branch is squeezed to.
const _words = 63.0;
const _gap = 8.0;
const _box = 40.0;
const _isoWord = 113.0;
const _fullMin = 128.0;
const _nameFloor = 152.0;
const _foldedMin = _words + _gap + _box + _fullMin + 2 * _nameFloor;

WhereLinePlan _plan({
  required double row,
  double natP = 178,
  double natM = 200,
  double natB = 128,
  bool valid = true,
}) => planWhereLine(
  row: row,
  words: _words,
  gap: _gap,
  box: _box,
  isoWord: _isoWord,
  fullMin: _fullMin,
  nameFloor: _nameFloor,
  natP: natP,
  natM: natM,
  natB: natB,
  onWidth: 25,
  fromPrefix: 50,
  projectValid: valid,
);

void main() {
  test('with plenty of room every picker keeps its natural width and the '
      'toggle its word', () {
    final plan = _plan(row: 900);
    expect(plan.folded, isFalse);
    expect(plan.showWord, isTrue);
    expect([plan.capP, plan.capM, plan.capB], [178, 200, 128]);
  });

  test('the toggle sheds its word before any name shrinks', () {
    final plan = _plan(row: 650);
    expect(plan.showWord, isFalse);
    expect([plan.capP, plan.capM, plan.capB], [178, 200, 128]);
  });

  test('the machine shrinks before the branch and the project', () {
    final plan = _plan(row: 600);
    expect(plan.capM, 183);
    expect(plan.capB, 128);
    expect(plan.capP, 178);
  });

  test('the branch shrinks after the machine is at its floor', () {
    final plan = _plan(row: _words + _gap + _box + 520, natB: 300);
    expect(plan.capM, _fullMin);
    expect(plan.capB, 214);
    expect(plan.capP, 178);
  });

  test('the project shrinks last, down to its floor', () {
    final plan = _plan(row: _words + _gap + _box + 440, natB: 300);
    expect(plan.capM, _fullMin);
    expect(plan.capB, _nameFloor);
    expect(plan.capP, 160);

    final tight = _plan(row: _foldedMin, natB: 300);
    expect(tight.folded, isFalse);
    expect([tight.capP, tight.capM, tight.capB], [152, 128, 152]);
  });

  test('no cap is ever below the narrowest labelled trigger', () {
    for (final row in [_foldedMin, 700.0, 900.0]) {
      final plan = _plan(row: row, natP: 50, natM: 60, natB: 40);
      expect([plan.capP, plan.capM, plan.capB], everyElement(_fullMin));
    }
    final folded = _plan(row: 304, natP: 50, natM: 60, natB: 40);
    expect(folded.folded, isTrue);
    expect([folded.capP, folded.capM, folded.capB], everyElement(_fullMin));
  });

  test('folding is decided by width alone', () {
    for (final row in [_foldedMin - 1, _foldedMin + 1]) {
      final short = _plan(row: row, natP: 50, natM: 60, natB: 40);
      final long = _plan(row: row, natP: 320, natM: 320, natB: 320);
      expect(short.folded, long.folded);
      expect(short.folded, row < _foldedMin);
    }
  });

  test('a folded line shrinks the machine, then the project below its '
      'unfolded floor, and seats the branch beside the toggle', () {
    final plan = _plan(row: 304);
    expect(plan.folded, isTrue);
    expect(plan.capM, _fullMin);
    expect(plan.capP, 304 - 25 - _fullMin);
    expect(plan.showWord, isTrue);
    expect(plan.capB, _fullMin);
  });

  test('a folded line drops the toggle word when the branch leaves no room '
      'for it', () {
    final plan = _plan(row: 304, natB: 320);
    expect(plan.showWord, isFalse);
    expect(plan.capB, 304 - 50 - _gap - _box);
  });

  test('without a valid project the line never folds', () {
    final plan = _plan(row: 100, valid: false);
    expect(plan.folded, isFalse);
    expect(plan.showWord, isFalse);
    expect(plan.capB, 0);
  });

  test('with no target the project and machine never exceed what "on" '
      'leaves', () {
    for (final row in [320.0, 250.0]) {
      final plan = _plan(row: row, valid: false);
      expect(plan.capP + plan.capM, lessThanOrEqualTo(row - 25));
    }
  });

  test('a stale target keeps a branch and its toggle and never folds', () {
    final plan = planWhereLine(
      row: 520,
      words: _words,
      gap: _gap,
      box: _box,
      isoWord: _isoWord,
      fullMin: _fullMin,
      nameFloor: _nameFloor,
      natP: 178,
      natM: 200,
      natB: 128,
      onWidth: 25,
      fromPrefix: 50,
      projectValid: false,
      targetPresent: true,
    );
    expect(plan.folded, isFalse);
    expect(plan.capB, greaterThanOrEqualTo(_box));
    expect(
      plan.capP + plan.capM + plan.capB,
      lessThanOrEqualTo(520 - _words - _gap - _box),
    );
  });

  test('when even the floors do not fit the caps give way to the toggle '
      'box rather than overflow', () {
    final plan = _plan(row: 170, valid: false);
    expect(plan.capP + plan.capM, lessThanOrEqualTo(170 - 25));
    expect([plan.capP, plan.capM], everyElement(greaterThanOrEqualTo(_box)));
  });

  test('a folded line too narrow for a labelled branch sheds it to its glyph '
      'rather than overflow', () {
    final plan = _plan(row: 200);
    expect(plan.folded, isTrue);
    expect(plan.capB, _box);
    expect(50 + plan.capB + _gap + _box, lessThanOrEqualTo(200));
  });

  test('with no target the project gives way before the machine sheds its '
      'name, with no room kept for "from"', () {
    final plan = _plan(row: 300, valid: false);
    expect(plan.capM, _fullMin);
    expect(plan.capP, 300 - 25 - _fullMin);
  });
}
