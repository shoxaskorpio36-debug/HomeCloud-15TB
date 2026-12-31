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
      if (line.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
        throw const FormatException('FTP reply contains a control character.');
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
    if (code < 100 || code > 599) {
      throw const FormatException('FTP reply status code is out of range.');
    }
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
    final parsedReply = FtpReply.parse([reply]);
    if (parsedReply.code != 229) {
      throw const FormatException('Unexpected FTP EPSV reply code.');
    }
    final matches = RegExp(r'\((.)(?:\1){2}([0-9]{1,5})\1\)').allMatches(reply).toList();
    if (matches.length != 1) {
      throw const FormatException('Malformed or ambiguous FTP EPSV response.');
    }
    final delimiter = matches.single.group(1)!;
    if (delimiter.trim().isEmpty || delimiter.codeUnitAt(0) < 33 || delimiter.codeUnitAt(0) > 126) {
      throw const FormatException('Invalid FTP EPSV delimiter.');
    }
    final port = int.parse(matches.single.group(2)!);
    _validatePort(port);
    if (controlHost.trim().isEmpty) {
      throw const FormatException('Missing FTP control host.');
    }
    return FtpPassiveEndpoint(host: controlHost.trim(), port: port);
  }

  static FtpPassiveEndpoint parsePasv(
    String reply, {
    required String controlHost,
  }) {
    final parsedReply = FtpReply.parse([reply]);
    if (parsedReply.code != 227) {
      throw const FormatException('Unexpected FTP PASV reply code.');
    }
    final matches = RegExp(
      r'\(([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3})\)',
    ).allMatches(reply).toList();
    if (matches.length != 1 || controlHost.trim().isEmpty) {
      throw const FormatException('Malformed or ambiguous FTP PASV response.');
    }
    final tuple = matches.single;
    final values = List<int>.generate(
      6,
      (index) => int.parse(tuple.group(index + 1)!),
    );
    if (values.any((value) => value < 0 || value > 255)) {
      throw const FormatException('FTP PASV tuple value is out of range.');
    }
    final port = values[4] * 256 + values[5];
    _validatePort(port);
    // Intentionally ignore values[0..3]. A malicious or misconfigured server
    // must not redirect the client to a different host.
    return FtpPassiveEndpoint(host: controlHost.trim(), port: port);
  }

  static void _validatePort(int port) {
    if (port < 1 || port > 65535) {
      throw const FormatException('FTP passive port is out of range.');
    }
  }
}
