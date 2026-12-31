import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/field_file_limits.dart';

void main() {
  test(
    'oversized web inputs are rejected before reading any source bytes',
    () async {
      for (final kind in ['This photo', 'This PDF']) {
        var read = false;
        await expectLater(
          readWebFieldFile(
            kind: kind,
            length: () async => maxPortableSourceBytes + 1,
            read: () async {
              read = true;
              return Uint8List(0);
            },
          ),
          throwsA(
            isA<FieldFileTooLarge>().having(
              (e) => e.message,
              'action',
              contains('Choose a smaller copy'),
            ),
          ),
        );
        expect(read, isFalse);
      }
    },
  );

  test(
    'inclusive boundary passes through the original bytes unchanged',
    () async {
      final original = Uint8List.fromList([0, 1, 255]);
      for (final length in [original.length, maxPortableSourceBytes]) {
        final result = await readWebFieldFile(
          kind: 'This PDF',
          length: () async => length,
          read: () async => original,
        );
        expect(identical(result, original), isTrue);
      }
    },
  );
}
