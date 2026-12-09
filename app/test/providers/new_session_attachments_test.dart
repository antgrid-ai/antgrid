import 'dart:typed_data';

import 'package:antgrid/providers/new_session_attachments.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/new_session_start.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

NewSessionAttachment _att(String name, int size) => NewSessionAttachment(
  id: name,
  fileName: name,
  sizeBytes: size,
  bytes: null,
);

void main() {
  late ProviderContainer container;
  setUp(() {
    container = ProviderContainer();
    addTearDown(container.dispose);
  });

  NewSessionAttachments notifier() =>
      container.read(newSessionAttachmentsProvider.notifier);

  test('an over-cap file reads the same size on the chip and in the message', () {
    const mb = 1024 * 1024;
    final size = 20 * mb + 300 * 1024;
    final label = attachmentSizeLabel(size);
    expect(label, '21 MB');
    expect(attachmentTooLargeMessage(_att('big.bin', size)), contains(label));
    expect(attachmentSizeLabel(20 * mb), '20 MB');
  });

  test('the eleventh file is refused', () {
    for (var i = 0; i < kMaxNewSessionAttachments; i++) {
      expect(notifier().add('f$i', 1, Uint8List(1), null), isTrue);
    }
    expect(notifier().add('extra', 1, Uint8List(1), null), isFalse);
    expect(
      container.read(newSessionAttachmentsProvider),
      hasLength(kMaxNewSessionAttachments),
    );
  });

  test('an oversized file keeps its size but not its bytes', () {
    notifier().add('big.zip', 21 * 1024 * 1024, Uint8List(1), null);

    final a = container.read(newSessionAttachmentsProvider).single;
    expect(a.tooLarge, isTrue);
    expect(a.bytes, isNull);
    expect(container.read(newSessionAttachmentTooLargeProvider), a);
  });

  test('add and remove are no-ops while a start is running', () {
    notifier().add('a', 1, Uint8List(1), null);
    container
        .read(newSessionStartProgressProvider.notifier)
        .begin(
          phase: NewSessionStartPhase.activating,
          targetId: 'p',
          targetName: 'p',
          deviceName: '',
          agentLabel: '',
          isolated: false,
          title: 't',
        );

    expect(notifier().add('b', 1, Uint8List(1), null), isFalse);
    notifier().remove('att-0');

    expect(container.read(newSessionAttachmentsProvider), hasLength(1));
  });

  test('resetNewSessionForm clears attachments; a source change keeps them', () {
    notifier().add('a', 1, Uint8List(1), null);

    container.read(selectedSourceIdProvider.notifier).set('other');
    expect(container.read(newSessionAttachmentsProvider), hasLength(1));

    resetNewSessionForm(container);
    expect(container.read(newSessionAttachmentsProvider), isEmpty);
  });

  test('sizes read in binary units as whole numbers', () {
    expect(attachmentSizeLabel(412 * 1024), '412 KB');
    expect(attachmentSizeLabel(41 * 1024 * 1024), '41 MB');
    expect(attachmentSizeLabel(20 * 1024 * 1024), '20 MB');
  });

  test('the too-large message names the file, its size and the cap', () {
    expect(
      attachmentTooLargeMessage(_att('shot.png', 41 * 1024 * 1024)),
      'shot.png is 41 MB. Files can be up to 20 MB; remove it to start.',
    );
    expect(kAttachmentCapMessage, 'You can attach up to 10 files.');
  });

  test('copy phase label and abort equality', () {
    const p = NewSessionStartProgress(
      phase: NewSessionStartPhase.copying,
      targetId: 't',
      targetName: 'n',
      deviceName: '',
      agentLabel: '',
      isolated: false,
      title: 't',
      copyDone: 2,
      copyTotal: 2,
    );
    expect(phaseLabel(p), 'Copying files, 2 of 2');
    expect(
      const NewSessionStartAbort(
        NewSessionStartAbortReason.copyFailed,
        detail: 'a',
      ),
      isNot(
        const NewSessionStartAbort(
          NewSessionStartAbortReason.copyFailed,
          detail: 'b',
        ),
      ),
    );
  });
}
