import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Incrementally hashes byte chunks without retaining the complete file in RAM.
class StreamingSha256Hasher {
  final _SingleDigestSink _sink = _SingleDigestSink();
  late final ByteConversionSink _converter =
      sha256.startChunkedConversion(_sink);
  bool _closed = false;

  void add(List<int> chunk) {
    if (_closed) {
      throw StateError('Cannot add data after SHA-256 has been finalized.');
    }
    _converter.add(chunk);
  }

  Digest close() {
    if (_closed) {
      throw StateError('SHA-256 has already been finalized.');
    }
    _closed = true;
    _converter.close();
    final result = _sink.digest;
    if (result == null) {
      throw StateError('SHA-256 did not produce a digest.');
    }
    return result;
  }
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? digest;
  bool _closed = false;

  @override
  void add(Digest value) {
    if (_closed || digest != null) {
      throw StateError('SHA-256 sink received an unexpected digest.');
    }
    digest = value;
  }

  @override
  void close() {
    _closed = true;
  }
}
