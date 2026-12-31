/// Strict, bounded FTP protocol primitives shared by the FTP and FTPS client.
///
/// This file deliberately contains no socket or credential handling. Keeping
/// parsing isolated makes malformed server replies testable before the
/// transport implementation is enabled.
class FtpReply {
  final int code;
  final List<String> lines;

  const FtpReply({required this.code, required this.lines});

  String get message => lines.join('\n');

  /// Parses one complete FTP reply, including RFC 959 multiline replies.
  /// Throws [FormatException] for malformed, incomplete or oversized replies.
  static FtpReply parse(
    List<String> input, {
    int maxLines = 50,
    int maxLineLength = 4096,
    int maxTotalLength = 16384,
  }) {
    if (input.isEmpty || input.length > maxLines) {
      throw const FormatException('Invalid FTP reply line count.');
    }
    var totalLength = 0;
    for (final line in input) {
      if (line.length > maxLineLength) {
        throw const FormatException('FTP reply line is too long.');
      }
      totalLength += line.length;
      if (totalLength > maxTotalLength) {
        throw const FormatException('FTP reply is too large.');
      }
    }

    final first = input.first;
    if (first.length < 4 ||
        !_isThreeDigitCode(first.substring(0, 3)) ||
        (first[3] != ' ' && first[3] != '-')) {
      throw const FormatException('Malformed FTP reply status line.');
    }
    final code = int.parse(first.substring(0, 3));
    if (first[3] == '-') {
      final terminator = '$code ';
      final end = input.indexWhere(
        (line) => line.startsWith(terminator),
        1,
      );
      if (end < 0 || end != input.length - 1) {
        throw const FormatException('Incomplete or ambiguous FTP multiline reply.');
      }
    } else if (input.length != 1) {
      throw const FormatException('Unexpected lines after single-line FTP reply.');
    }
    return FtpReply(code: code, lines: List.unmodifiable(input));
  }

  static bool _isThreeDigitCode(String value) =>
      value.length == 3 && value.codeUnits.every((c) => c >= 48 && c <= 57);
}


/// Incremental FTP control-channel reply decoder.
///
/// TCP may split a reply across arbitrary packets or combine several replies
/// into one packet. This decoder emits only complete RFC 959 replies and
/// applies strict memory bounds before handing them to the higher-level client.
class FtpReplyStreamDecoder {
  final int maxLines;
  final int maxLineLength;
  final int maxTotalLength;

  final List<int> _pending = <int>[];
  final List<String> _currentLines = <String>[];
  int? _currentCode;
  int _currentLength = 0;

  FtpReplyStreamDecoder({
    this.maxLines = 50,
    this.maxLineLength = 4096,
    this.maxTotalLength = 16384,
  });

  bool get hasPartialReply =>
      _pending.isNotEmpty || _currentLines.isNotEmpty;

  /// Adds a TCP chunk and returns every complete reply found in it.
  /// Throws [FormatException] and resets the in-progress reply on malformed
  /// framing, invalid status lines, or configured size-limit violations.
  List<FtpReply> add(List<int> chunk) {
    final replies = <FtpReply>[];
    for (final byte in chunk) {
      if (byte == 10) {
        if (_pending.isEmpty || _pending.last != 13) {
          _resetCurrent();
          throw const FormatException('FTP control lines must end with CRLF.');
        }
        _pending.removeLast();
        if (_pending.contains(13)) {
          _resetCurrent();
          throw const FormatException('Unexpected carriage return in FTP line.');
        }
        final line = String.fromCharCodes(_pending);
        _pending.clear();
        if (line.length > maxLineLength) {
          _resetCurrent();
          throw const FormatException('FTP reply line is too long.');
        }
        _currentLength += line.length;
        if (_currentLength > maxTotalLength ||
            _currentLines.length >= maxLines) {
          _resetCurrent();
          throw const FormatException('FTP reply exceeds configured limits.');
        }
        _currentLines.add(line);

        if (_currentLines.length == 1) {
          if (line.length < 4 ||
              !RegExp(r'^[0-9]{3} ||
              (line[3] != ' ' && line[3] != '-')) {
            _resetCurrent();
            throw const FormatException('Malformed FTP reply status line.');
          }
          _currentCode = int.parse(line.substring(0, 3));
          if (line[3] == ' ') {
            replies.add(_finishReply());
          }
        } else if (_currentLines.first[3] == '-') {
          final code = _currentCode!;
          if (line.startsWith('$code ')) {
            replies.add(_finishReply());
          }
        } else {
          _resetCurrent();
          throw const FormatException('Unexpected FTP reply continuation.');
        }
      } else {
        _pending.add(byte);
        if (_pending.length > maxLineLength + 1) {
          _resetCurrent();
          throw const FormatException('FTP reply line is too long.');
        }
      }
    }
    return replies;
  }

  FtpReply _finishReply() {
    final reply = FtpReply.parse(
      List<String>.of(_currentLines),
      maxLines: maxLines,
      maxLineLength: maxLineLength,
      maxTotalLength: maxTotalLength,
    );
    _resetCurrent();
    return reply;
  }

  void _resetCurrent() {
    _pending.clear();
    _currentLines.clear();
    _currentCode = null;
    _currentLength = 0;
  }
}

/// A passive data endpoint. The host always comes from the authenticated
/// control connection, never from an untrusted PASV address in the reply.
/// This prevents classic FTP bounce / server-directed arbitrary-host connects.
class FtpPassiveEndpoint {
  final String host;
  final int port;

  const FtpPassiveEndpoint({required this.host, required this.port});

  static FtpPassiveEndpoint parseEpsv(
    String reply, {
    required String controlHost,
  }) {
    final match = RegExp(r'\((.)(?:\1){2}([0-9]{1,5})\1\)').firstMatch(reply);
    if (match == null) {
      throw const FormatException('Malformed FTP EPSV response.');
    }
    final port = int.parse(match.group(2)!);
    _validatePort(port);
    if (controlHost.trim().isEmpty) {
      throw const FormatException('Missing FTP control host.');
    }
    return FtpPassiveEndpoint(host: controlHost, port: port);
  }

  static FtpPassiveEndpoint parsePasv(
    String reply, {
    required String controlHost,
  }) {
    final match = RegExp(
      r'\(([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3})\)',
    ).firstMatch(reply);
    if (match == null || controlHost.trim().isEmpty) {
      throw const FormatException('Malformed FTP PASV response.');
    }
    final values = List<int>.generate(
      6,
      (index) => int.parse(match.group(index + 1)!),
    );
    if (values.any((value) => value < 0 || value > 255)) {
      throw const FormatException('FTP PASV tuple value is out of range.');
    }
    final port = values[4] * 256 + values[5];
    _validatePort(port);
    // Intentionally ignore values[0..3]. A malicious or misconfigured server
    // must not redirect the client to a different host.
    return FtpPassiveEndpoint(host: controlHost, port: port);
  }

  static void _validatePort(int port) {
    if (port < 1 || port > 65535) {
      throw const FormatException('FTP passive port is out of range.');
    }
  }
}
).hasMatch(line.substring(0, 3)) ||
              (line[3] != ' ' && line[3] != '-')) {
            _resetCurrent();
            throw const FormatException('Malformed FTP reply status line.');
          }
          _currentCode = int.parse(line.substring(0, 3));
          if (line[3] == ' ') {
            replies.add(_finishReply());
          }
        } else if (_currentLines.first[3] == '-') {
          final code = _currentCode!;
          if (line.startsWith('$code ')) {
            replies.add(_finishReply());
          }
        } else {
          _resetCurrent();
          throw const FormatException('Unexpected FTP reply continuation.');
        }
      } else {
        _pending.add(byte);
        if (_pending.length > maxLineLength + 1) {
          _resetCurrent();
          throw const FormatException('FTP reply line is too long.');
        }
      }
    }
    return replies;
  }

  FtpReply _finishReply() {
    final reply = FtpReply.parse(
      List<String>.of(_currentLines),
      maxLines: maxLines,
      maxLineLength: maxLineLength,
      maxTotalLength: maxTotalLength,
    );
    _resetCurrent();
    return reply;
  }

  void _resetCurrent() {
    _pending.clear();
    _currentLines.clear();
    _currentCode = null;
    _currentLength = 0;
  }
}

/// A passive data endpoint. The host always comes from the authenticated
/// control connection, never from an untrusted PASV address in the reply.
/// This prevents classic FTP bounce / server-directed arbitrary-host connects.
class FtpPassiveEndpoint {
  final String host;
  final int port;

  const FtpPassiveEndpoint({required this.host, required this.port});

  static FtpPassiveEndpoint parseEpsv(
    String reply, {
    required String controlHost,
  }) {
    final match = RegExp(r'\((.)(?:\1){2}([0-9]{1,5})\1\)').firstMatch(reply);
    if (match == null) {
      throw const FormatException('Malformed FTP EPSV response.');
    }
    final port = int.parse(match.group(2)!);
    _validatePort(port);
    if (controlHost.trim().isEmpty) {
      throw const FormatException('Missing FTP control host.');
    }
    return FtpPassiveEndpoint(host: controlHost, port: port);
  }

  static FtpPassiveEndpoint parsePasv(
    String reply, {
    required String controlHost,
  }) {
    final match = RegExp(
      r'\(([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3})\)',
    ).firstMatch(reply);
    if (match == null || controlHost.trim().isEmpty) {
      throw const FormatException('Malformed FTP PASV response.');
    }
    final values = List<int>.generate(
      6,
      (index) => int.parse(match.group(index + 1)!),
    );
    if (values.any((value) => value < 0 || value > 255)) {
      throw const FormatException('FTP PASV tuple value is out of range.');
    }
    final port = values[4] * 256 + values[5];
    _validatePort(port);
    // Intentionally ignore values[0..3]. A malicious or misconfigured server
    // must not redirect the client to a different host.
    return FtpPassiveEndpoint(host: controlHost, port: port);
  }

  static void _validatePort(int port) {
    if (port < 1 || port > 65535) {
      throw const FormatException('FTP passive port is out of range.');
    }
  }
}
