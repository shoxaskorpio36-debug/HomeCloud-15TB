import 'dart:io';
import 'package:crypto/crypto.dart';

/// Reads an exact byte range from a remote file. Short reads are allowed;
/// the verifier requests the remaining range until the requested prefix ends.
typedef RemoteRangeReader = Future<List<int>> Function({
  required int offset,
  required int length,
});

/// Streaming integrity checks used before resuming a partial download.
class ResumeIntegrity {
  ResumeIntegrity._();

  static const int defaultChunkSize = 1024 * 1024;

  static Future<String> hashLocalPrefix(
    File file,
    int length, {
    void Function()? checkpoint,
  }) async {
    if (length < 0) throw ArgumentError.value(length, 'length');
    final sink = _DigestSink();
    final converter = sha256.startChunkedConversion(sink);
    var count = 0;
    try {
      await for (final chunk in file.openRead(0, length)) {
        checkpoint?.call();
        converter.add(chunk);
        count += chunk.length;
      }
    } finally {
      converter.close();
    }
    if (count != length) {
      throw StateError('Локальная частичная копия неожиданно изменилась.');
    }
    return sink.digest.toString();
  }

  static Future<String> hashRemotePrefix(
    RemoteRangeReader readRange,
    int length, {
    int chunkSize = defaultChunkSize,
    void Function()? checkpoint,
  }) async {
    if (length < 0) throw ArgumentError.value(length, 'length');
    if (chunkSize <= 0) throw ArgumentError.value(chunkSize, 'chunkSize');

    final sink = _DigestSink();
    final converter = sha256.startChunkedConversion(sink);
    var position = 0;
    try {
      while (position < length) {
        checkpoint?.call();
        final remaining = length - position;
        final requestedLength = remaining < chunkSize ? remaining : chunkSize;
        final bytes = await readRange(
          offset: position,
          length: requestedLength,
        );
        if (bytes.isEmpty) {
          throw StateError('Не удалось проверить уже скачанную часть файла.');
        }
        if (bytes.length > requestedLength) {
          throw StateError(
            'Сервер вернул лишние данные при проверке целостности файла.',
          );
        }
        converter.add(bytes);
        position += bytes.length;
      }
    } finally {
      converter.close();
    }
    return sink.digest.toString();
  }

  static Future<bool> localPrefixMatchesRemote({
    required File localFile,
    required RemoteRangeReader readRemote,
    required int length,
    int chunkSize = defaultChunkSize,
    void Function()? checkpoint,
  }) async {
    final localHash = await hashLocalPrefix(
      localFile, length, checkpoint: checkpoint,
    );
    final remoteHash = await hashRemotePrefix(
      readRemote,
      length,
      chunkSize: chunkSize,
      checkpoint: checkpoint,
    );
    return localHash == remoteHash;
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;

  Digest get digest =>
      _value ?? (throw StateError('Хеш не был рассчитан.'));

  @override
  void add(Digest value) => _value = value;

  @override
  void close() {}
}
