import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/streaming_sha256_hasher.dart';

void main() {
  group('StreamingSha256Hasher', () {
    test('hashes an empty stream', () {
      final hasher = StreamingSha256Hasher();
      expect(
        hasher.close().toString(),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
    });

    test('produces the same digest across arbitrary chunk boundaries', () {
      final hasher = StreamingSha256Hasher();
      hasher.add([0x61]);
      hasher.add([0x62, 0x63]);
      expect(
        hasher.close().toString(),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('rejects data after finalization', () {
      final hasher = StreamingSha256Hasher();
      hasher.add([1, 2, 3]);
      hasher.close();
      expect(() => hasher.add([4]), throwsStateError);
    });

    test('rejects finalization more than once', () {
      final hasher = StreamingSha256Hasher();
      hasher.close();
      expect(() => hasher.close(), throwsStateError);
    });
  });
}
