import 'package:antgrid/lead/lead_user_prefix.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const id = '0f8fad5b-d9cb-469f-a165-70867728950e';

  test('strips the prefix line and returns the id', () {
    const text = '[Antgrid · message $id]\nhello';
    expect(leadUserMessageIdOf(text), id);
    expect(stripLeadUserPrefix(text), 'hello');
  });

  test('keeps text without a prefix', () {
    expect(leadUserMessageIdOf('hello'), isNull);
    expect(stripLeadUserPrefix('hello'), 'hello');
  });

  test('accepts the optional suffix', () {
    const text = '[Antgrid · message $id · reply to Rate limit]\nhello';
    expect(leadUserMessageIdOf(text), id);
    expect(stripLeadUserPrefix(text), 'hello');
  });

  test('only a row of answers is split', () {
    const answer = '[Antgrid · message $id · answer to your question 1]\nyes';
    const pasted = '[Antgrid · message $id]\nlook at this:\n\n$answer';
    expect(leadUserMessagesIn('$answer\n\n$answer'), [answer, answer]);
    expect(leadUserMessagesIn(pasted), [pasted]);
    expect(leadUserMessagesIn('hello'), ['hello']);
  });
}
