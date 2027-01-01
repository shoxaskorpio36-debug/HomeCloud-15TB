/// Incremental, bounded CRLF line framing for an FTP control stream.
class FtpControlLineBuffer {
  FtpControlLineBuffer({this.maxLineLength = 4096})
      : assert(maxLineLength > 0);

  final int maxLineLength;
  final List<int> _pending = <int>[];
  bool _sawCarriageReturn = false;
  bool _finished = false;

  /// Accepts arbitrary network chunks and emits complete CRLF-terminated lines.
  List<String> add(List<int> bytes) {
    if (_finished) {
      throw StateError('FTP control line buffer is already finished.');
    }
    final lines = <String>[];
    for (final byte in bytes) {
      if (byte < 0 || byte > 255) {
        throw const FormatException('FTP stream contains an invalid byte.');
      }
      if (_sawCarriageReturn) {
        if (byte != 0x0a) {
          throw const FormatException('FTP line contains a malformed CRLF.');
        }
        lines.add(String.fromCharCodes(_pending));
        _pending.clear();
        _sawCarriageReturn = false;
        continue;
      }
      if (byte == 0x0d) {
        _sawCarriageReturn = true;
        continue;
      }
      if (byte == 0x0a) {
        throw const FormatException('FTP line contains a bare LF.');
      }
      if (byte < 0x20 || byte == 0x7f) {
        throw const FormatException('FTP line contains a control byte.');
      }
      if (_pending.length >= maxLineLength) {
        throw const FormatException('FTP control line is too long.');
      }
      _pending.add(byte);
    }
    return lines;
  }

  /// Rejects a stream that closes in the middle of a line.
  void finish() {
    if (_finished) return;
    _finished = true;
    if (_sawCarriageReturn || _pending.isNotEmpty) {
      throw const FormatException('FTP stream ended inside a line.');
    }
  }
}
