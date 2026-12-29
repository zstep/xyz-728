import 'dart:typed_data';

import 'package:dsh_app/workshop/workshop_models.dart';
import 'package:dsh_app/workshop/workshop_preview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart' show workshopError, workshopPng;

void main() {
  test('a small PNG becomes a valid theme cover without upscaling', () async {
    final source = workshopPng(32, 24);
    final png = await workshopReadCover(Stream.value(source));

    final preview = WorkshopPreviewInput.themePng(png);
    expect((preview.width, preview.height), (32, 24));
  });

  test('a large cover is fitted to the preview bound', () async {
    final original = workshopPng(768, 1024);
    final png = await workshopReadCover(Stream.value(original), length: original.length);
    final preview = WorkshopPreviewInput.themePng(png);
    expect((preview.width, preview.height), (384, 512));
    expect(preview.size, lessThanOrEqualTo(workshopPreviewBytes));
  });

  test('a corrupt image reports the cover format error', () async {
    await expectLater(
      workshopReadCover(Stream.value(Uint8List.fromList([1, 2, 3, 4]))),
      workshopError('workshop_preview_png'),
    );
  });

  test('an oversized file is refused without opening its stream', () async {
    var opened = false;
    Stream<List<int>> source() async* {
      opened = true;
      yield [0];
    }

    await expectLater(
      workshopReadCover(source(), length: 32 * 1024 * 1024 + 1),
      workshopError('workshop_preview_size'),
    );
    expect(opened, isFalse);
  });
}
