import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

import 'package:antgrid/services/upload_service.dart';
import 'package:antgrid/widgets/terminal_upload_button.dart';

class _FakeImagePicker extends ImagePickerPlatform {
  final calls = <({ImageSource source, ImagePickerOptions options})>[];
  Future<XFile?> Function()? result;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) {
    calls.add((source: source, options: options));
    return result?.call() ?? Future<XFile?>.value(null);
  }
}

class _FakeFileSelector extends FileSelectorPlatform {
  int opens = 0;
  XFile? result;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opens++;
    return result;
  }
}

void main() {
  late ImagePickerPlatform originalImagePicker;
  late FileSelectorPlatform originalFileSelector;
  late _FakeImagePicker images;
  late _FakeFileSelector files;

  setUp(() {
    originalImagePicker = ImagePickerPlatform.instance;
    originalFileSelector = FileSelectorPlatform.instance;
    images = _FakeImagePicker();
    files = _FakeFileSelector();
    ImagePickerPlatform.instance = images;
    FileSelectorPlatform.instance = files;
  });

  tearDown(() {
    ImagePickerPlatform.instance = originalImagePicker;
    FileSelectorPlatform.instance = originalFileSelector;
  });

  // fromData ignores `name` on dart:io and derives it from the path, so the
  // path carries the name; length() on a missing file throws, which the
  // pre-check tolerates before reading the in-memory bytes.
  XFile photo(String name, List<int> bytes) =>
      XFile.fromData(Uint8List.fromList(bytes), path: name);

  final android = TargetPlatformVariant.only(TargetPlatform.android);
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets('photos open the gallery and leave the file picker alone', (
    tester,
  ) async {
    images.result = () async => photo('shot.png', [1, 2, 3]);

    final picked = await pickUploadFile(AttachSource.photos);

    expect(images.calls, hasLength(1));
    expect(images.calls.single.source, ImageSource.gallery);
    expect(images.calls.single.options.requestFullMetadata, isFalse);
    expect(files.opens, 0);
    expect(picked?.name, 'shot.png');
    expect(picked?.bytes, [1, 2, 3]);
  }, variant: android);

  testWidgets('files open the file picker and leave the gallery alone', (
    tester,
  ) async {
    files.result = photo('notes.txt', [9, 8]);

    final picked = await pickUploadFile(AttachSource.files);

    expect(files.opens, 1);
    expect(images.calls, isEmpty);
    expect(picked?.name, 'notes.txt');
    expect(picked?.bytes, [9, 8]);
  }, variant: android);

  testWidgets('photos on iOS bound the JPEG re-encode', (tester) async {
    images.result = () async => photo('IMG_1.jpg', [1]);

    await pickUploadFile(AttachSource.photos);

    final options = images.calls.single.options;
    expect(options.imageQuality, 90);
    expect(options.maxWidth, 4096);
    expect(options.maxHeight, 4096);
  }, variant: ios);

  testWidgets('photos on Android pass no quality or size', (tester) async {
    images.result = () async => photo('IMG_1.png', [1]);

    await pickUploadFile(AttachSource.photos);

    final options = images.calls.single.options;
    expect(options.imageQuality, isNull);
    expect(options.maxWidth, isNull);
    expect(options.maxHeight, isNull);
  }, variant: android);

  for (final code in [
    'invalid_image',
    'invalid_source',
    'create_error',
    'no_valid_image_uri',
    'no_valid_media_uri',
  ]) {
    testWidgets('a photo that fails to load after choosing is PHOTO_UNAVAILABLE '
        '($code)', (tester) async {
      images.result = () async => throw PlatformException(code: code);

      await expectLater(
        pickUploadFile(AttachSource.photos),
        throwsA(
          isA<UploadException>().having(
            (e) => e.code,
            'code',
            'PHOTO_UNAVAILABLE',
          ),
        ),
      );
    }, variant: android);
  }

  testWidgets('other platform errors are rethrown unchanged', (tester) async {
    images.result = () async => throw PlatformException(code: 'photo_access_denied');

    await expectLater(
      pickUploadFile(AttachSource.photos),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'photo_access_denied',
        ),
      ),
    );
  }, variant: android);

  testWidgets('a cancelled pick returns null', (tester) async {
    expect(await pickUploadFile(AttachSource.photos), isNull);
    expect(await pickUploadFile(AttachSource.files), isNull);
  }, variant: android);

  testWidgets('an unreadable file is READ_FAILED, named', (tester) async {
    // Neither length() nor readAsBytes() can succeed for a path that does not
    // exist, and neither needs a platform channel.
    files.result = XFile('definitely-missing-dir/missing.png');

    // Real file I/O: its futures never resume inside the fake-async zone.
    await tester.runAsync(
      () => expectLater(
        pickUploadFile(AttachSource.files),
        throwsA(
          isA<UploadException>()
              .having((e) => e.code, 'code', 'READ_FAILED')
              .having((e) => e.message, 'message', endsWith('missing.png')),
        ),
      ),
    );
  }, variant: android);
}
