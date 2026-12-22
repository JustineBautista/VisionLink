import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionlink_app/glasses_camera.dart';

Uint8List jpeg(int id, int size) => Uint8List.fromList([
      0xFF, 0xD8, // start
      for (var i = 0; i < size; i++) (i * 7 + id) % 0xFE, // never FF, like real JPEG data
      id,
      0xFF, 0xD9, // end
    ]);

void main() {
  final a = jpeg(1, 5000), b = jpeg(2, 3000), c = jpeg(3, 7000);
  final header = '--frame\r\nContent-Type: image/jpeg\r\n\r\n'.codeUnits;
  final stream = <int>[
    for (final f in [a, b, c]) ...[...header, ...f, ...'\r\n'.codeUnits],
  ];

  for (final chunkSize in [1, 2, 3, 7, 100, 4096, stream.length]) {
    test('finds every picture with $chunkSize-byte chunks', () {
      final splitter = MjpegSplitter();
      final out = <Uint8List>[];
      for (var i = 0; i < stream.length; i += chunkSize) {
        out.addAll(splitter.add(stream.sublist(i, (i + chunkSize).clamp(0, stream.length))));
      }
      expect(out, [a, b, c]);
    });
  }

  test('a marker split across two chunks is still found', () {
    final splitter = MjpegSplitter();
    final cut = a.length - 1; // between FF and D9
    expect(splitter.add(a.sublist(0, cut)), isEmpty);
    expect(splitter.add(a.sublist(cut)), [a]);
  });
}
