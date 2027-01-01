import 'dart:io';

import 'ftp_authenticator.dart';
import 'ftp_control_channel.dart';
import 'ftp_data_channel.dart';
import 'ftp_protocol_primitives.dart';

/// Result of an FTP STOU operation. The server-selected path is returned
/// only when its preliminary reply explicitly identifies the unique file.
class FtpUniqueUploadResult {
  const FtpUniqueUploadResult({required this.remotePath, required this.bytes});

  final String remotePath;
  final int bytes;
}

/// Plain-FTP passive transfer orchestration.
///
/// Authentication, TLS/FTPS, active mode, resume and server-specific encoding
/// are intentionally not implemented. Call only after a server session is
/// authenticated by a separately reviewed mechanism.
class FtpTransferSession {
  FtpTransferSession({
    required this.control,
    required this.controlHost,
    this.replyTimeout = const Duration(seconds: 30),
    this.dataConnectTimeout = const Duration(seconds: 10),
    this.idleTimeout = const Duration(seconds: 30),
  });

  final FtpControlChannel control;
  final String controlHost;
  final Duration replyTimeout;
  final Duration dataConnectTimeout;
  final Duration idleTimeout;

  /// Opens plain FTP, authenticates, then returns a ready transfer session.
  /// Credentials are used only for login and are not retained by this session.
  static Future<FtpTransferSession> connectAuthenticated({
    required String host,
    required int port,
    required String username,
    required String password,
    Duration connectTimeout = const Duration(seconds: 10),
    Duration greetingTimeout = const Duration(seconds: 10),
    Duration authenticationTimeout = const Duration(seconds: 30),
    Duration replyTimeout = const Duration(seconds: 30),
    Duration dataConnectTimeout = const Duration(seconds: 10),
    Duration idleTimeout = const Duration(seconds: 30),
  }) async {
    final control = await FtpControlChannel.connect(
      host,
      port,
      timeout: connectTimeout,
      greetingTimeout: greetingTimeout,
    );
    try {
      await FtpAuthenticator.login(
        control: control,
        username: username,
        password: password,
        timeout: authenticationTimeout,
      );
      return FtpTransferSession(
        control: control,
        controlHost: host,
        replyTimeout: replyTimeout,
        dataConnectTimeout: dataConnectTimeout,
        idleTimeout: idleTimeout,
      );
    } catch (_) {
      await control.close();
      rethrow;
    }
  }

  /// Downloads one remote path into [sink] using EPSV + RETR.
  Future<int> download(
    String remotePath,
    IOSink sink, {
    int maxBytes = 1 << 40,
    bool closeSink = false,
  }) => _transfer(
    command: 'RETR',
    path: remotePath,
    maxBytes: maxBytes,
    runData: (data) => data.pipeTo(
      sink,
      maxBytes: maxBytes,
      idleTimeout: idleTimeout,
      closeSink: closeSink,
    ),
  );

  /// Uploads to a server-generated unique name using RFC 959 STOU.
  ///
  /// This avoids STOR's overwrite semantics. Servers that do not return an
  /// explicit "FILE: <name>" preliminary response are rejected; callers must
  /// not assume an upload succeeded when the server-selected path is unknown.
  Future<FtpUniqueUploadResult> uploadUnique({
    required String directory,
    required Stream<List<int>> source,
    int maxBytes = 1 << 40,
  }) => control.withTransaction(() async {
    final requestedDirectory = directory.trim().replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+
    String remotePath,
    Stream<List<int>> source, {
    int maxBytes = 1 << 40,
  }) => _transfer(
    command: 'STOR',
    path: remotePath,
    maxBytes: maxBytes,
    runData: (data) => data.pipeFrom(
      source,
      maxBytes: maxBytes,
      idleTimeout: idleTimeout,
    ),
  );

  Future<int> _transfer({
    required String command,
    required String path,
    required int maxBytes,
    required Future<int> Function(FtpDataChannel data) runData,
  }) => control.withTransaction(() async {
    if (controlHost.trim().isEmpty || path.isEmpty ||
        path.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f) ||
        maxBytes < 0 || replyTimeout <= Duration.zero ||
        dataConnectTimeout <= Duration.zero || idleTimeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP transfer parameters.');
    }

    FtpDataChannel? data;
    try {
      final epsv = await _commandReply('EPSV');
      if (epsv.code != 229) {
        throw FormatException('FTP EPSV was not accepted (received ${epsv.code}).');
      }
      final endpoint = FtpPassiveEndpoint.parseEpsv(
        epsv.lines.single,
        controlHost: controlHost,
      );
      data = await FtpDataChannel.connectPassive(
        controlHost: controlHost,
        endpoint: endpoint,
        timeout: dataConnectTimeout,
      );

      await control.sendCommand('$command $path');
      final preliminary = await control.readReply(timeout: replyTimeout);
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FormatException(
          'FTP $command was not accepted (received ${preliminary.code}).',
        );
      }

      final transferred = await runData(data);
      await data.close();
      data = null;
      final completion = await control.readReply(timeout: replyTimeout);
      if (completion.code != 226 && completion.code != 250) {
        throw FormatException(
          'FTP transfer did not complete successfully (received ${completion.code}).',
        );
      }
      return transferred;
    } catch (_) {
      data?.destroy();
      // After a transfer starts, a missing/failed completion reply makes the
      // control stream ambiguous. Close rather than risk reusing it unsafely.
      await control.close();
      rethrow;
    }
  });

  Future<FtpReply> _commandReply(String command) async {
    await control.sendCommand(command);
    return control.readReply(timeout: replyTimeout);
  }
}
), '');
    if (controlHost.trim().isEmpty || maxBytes < 0 ||
        replyTimeout <= Duration.zero || dataConnectTimeout <= Duration.zero ||
        idleTimeout <= Duration.zero ||
        requestedDirectory.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
      throw ArgumentError('Invalid FTP unique upload parameters.');
    }

    FtpDataChannel? data;
    try {
      final epsv = await _commandReply('EPSV');
      if (epsv.code != 229) {
        throw FormatException('FTP EPSV was not accepted (received ${epsv.code}).');
      }
      final endpoint = FtpPassiveEndpoint.parseEpsv(
        epsv.lines.single,
        controlHost: controlHost,
      );
      data = await FtpDataChannel.connectPassive(
        controlHost: controlHost,
        endpoint: endpoint,
        timeout: dataConnectTimeout,
      );

      final command = requestedDirectory.isEmpty || requestedDirectory == '.'
          ? 'STOU'
          : 'STOU $requestedDirectory';
      await control.sendCommand(command);
      final preliminary = await control.readReply(timeout: replyTimeout);
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FormatException(
          'FTP STOU was not accepted (received ${preliminary.code}).',
        );
      }

      final uniquePath = _uniquePathFromPreliminaryReply(
        preliminary,
        requestedDirectory,
      );
      final transferred = await data.pipeFrom(
        source,
        maxBytes: maxBytes,
        idleTimeout: idleTimeout,
      );
      await data.close();
      data = null;
      final completion = await control.readReply(timeout: replyTimeout);
      if (completion.code != 226 && completion.code != 250) {
        throw FormatException(
          'FTP unique upload did not complete successfully (received ${completion.code}).',
        );
      }
      return FtpUniqueUploadResult(remotePath: uniquePath, bytes: transferred);
    } catch (_) {
      data?.destroy();
      await control.close();
      rethrow;
    }
  });

  String _uniquePathFromPreliminaryReply(
    FtpReply reply,
    String requestedDirectory,
  ) {
    final matches = reply.lines
        .map((line) => RegExp(r'\\bFILE:\\s*(.+)
    String remotePath,
    Stream<List<int>> source, {
    int maxBytes = 1 << 40,
  }) => _transfer(
    command: 'STOR',
    path: remotePath,
    maxBytes: maxBytes,
    runData: (data) => data.pipeFrom(
      source,
      maxBytes: maxBytes,
      idleTimeout: idleTimeout,
    ),
  );

  Future<int> _transfer({
    required String command,
    required String path,
    required int maxBytes,
    required Future<int> Function(FtpDataChannel data) runData,
  }) => control.withTransaction(() async {
    if (controlHost.trim().isEmpty || path.isEmpty ||
        path.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f) ||
        maxBytes < 0 || replyTimeout <= Duration.zero ||
        dataConnectTimeout <= Duration.zero || idleTimeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP transfer parameters.');
    }

    FtpDataChannel? data;
    try {
      final epsv = await _commandReply('EPSV');
      if (epsv.code != 229) {
        throw FormatException('FTP EPSV was not accepted (received ${epsv.code}).');
      }
      final endpoint = FtpPassiveEndpoint.parseEpsv(
        epsv.lines.single,
        controlHost: controlHost,
      );
      data = await FtpDataChannel.connectPassive(
        controlHost: controlHost,
        endpoint: endpoint,
        timeout: dataConnectTimeout,
      );

      await control.sendCommand('$command $path');
      final preliminary = await control.readReply(timeout: replyTimeout);
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FormatException(
          'FTP $command was not accepted (received ${preliminary.code}).',
        );
      }

      final transferred = await runData(data);
      await data.close();
      data = null;
      final completion = await control.readReply(timeout: replyTimeout);
      if (completion.code != 226 && completion.code != 250) {
        throw FormatException(
          'FTP transfer did not complete successfully (received ${completion.code}).',
        );
      }
      return transferred;
    } catch (_) {
      data?.destroy();
      // After a transfer starts, a missing/failed completion reply makes the
      // control stream ambiguous. Close rather than risk reusing it unsafely.
      await control.close();
      rethrow;
    }
  });

  Future<FtpReply> _commandReply(String command) async {
    await control.sendCommand(command);
    return control.readReply(timeout: replyTimeout);
  }
}
, caseSensitive: false)
            .firstMatch(line))
        .whereType<RegExpMatch>()
        .toList();
    if (matches.length != 1) {
      throw const FormatException(
        'FTP server did not identify the unique STOU filename.',
      );
    }
    final reported = matches.single.group(1)!.trim();
    if (reported.isEmpty || reported.codeUnits.any((unit) =>
        unit < 0x20 || unit == 0x7f || unit == 0x5c)) {
      throw const FormatException('FTP server returned an invalid STOU filename.');
    }
    final normalized = reported.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final name = slash < 0 ? normalized : normalized.substring(slash + 1);
    if (name.isEmpty || name == '.' || name == '..') {
      throw const FormatException('FTP server returned an invalid STOU filename.');
    }
    if (slash >= 0) {
      final parent = normalized.substring(0, slash).replaceAll(RegExp(r'/+
    String remotePath,
    Stream<List<int>> source, {
    int maxBytes = 1 << 40,
  }) => _transfer(
    command: 'STOR',
    path: remotePath,
    maxBytes: maxBytes,
    runData: (data) => data.pipeFrom(
      source,
      maxBytes: maxBytes,
      idleTimeout: idleTimeout,
    ),
  );

  Future<int> _transfer({
    required String command,
    required String path,
    required int maxBytes,
    required Future<int> Function(FtpDataChannel data) runData,
  }) => control.withTransaction(() async {
    if (controlHost.trim().isEmpty || path.isEmpty ||
        path.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f) ||
        maxBytes < 0 || replyTimeout <= Duration.zero ||
        dataConnectTimeout <= Duration.zero || idleTimeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP transfer parameters.');
    }

    FtpDataChannel? data;
    try {
      final epsv = await _commandReply('EPSV');
      if (epsv.code != 229) {
        throw FormatException('FTP EPSV was not accepted (received ${epsv.code}).');
      }
      final endpoint = FtpPassiveEndpoint.parseEpsv(
        epsv.lines.single,
        controlHost: controlHost,
      );
      data = await FtpDataChannel.connectPassive(
        controlHost: controlHost,
        endpoint: endpoint,
        timeout: dataConnectTimeout,
      );

      await control.sendCommand('$command $path');
      final preliminary = await control.readReply(timeout: replyTimeout);
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FormatException(
          'FTP $command was not accepted (received ${preliminary.code}).',
        );
      }

      final transferred = await runData(data);
      await data.close();
      data = null;
      final completion = await control.readReply(timeout: replyTimeout);
      if (completion.code != 226 && completion.code != 250) {
        throw FormatException(
          'FTP transfer did not complete successfully (received ${completion.code}).',
        );
      }
      return transferred;
    } catch (_) {
      data?.destroy();
      // After a transfer starts, a missing/failed completion reply makes the
      // control stream ambiguous. Close rather than risk reusing it unsafely.
      await control.close();
      rethrow;
    }
  });

  Future<FtpReply> _commandReply(String command) async {
    await control.sendCommand(command);
    return control.readReply(timeout: replyTimeout);
  }
}
), '');
      final expected = requestedDirectory.replaceAll(RegExp(r'/+
    String remotePath,
    Stream<List<int>> source, {
    int maxBytes = 1 << 40,
  }) => _transfer(
    command: 'STOR',
    path: remotePath,
    maxBytes: maxBytes,
    runData: (data) => data.pipeFrom(
      source,
      maxBytes: maxBytes,
      idleTimeout: idleTimeout,
    ),
  );

  Future<int> _transfer({
    required String command,
    required String path,
    required int maxBytes,
    required Future<int> Function(FtpDataChannel data) runData,
  }) => control.withTransaction(() async {
    if (controlHost.trim().isEmpty || path.isEmpty ||
        path.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f) ||
        maxBytes < 0 || replyTimeout <= Duration.zero ||
        dataConnectTimeout <= Duration.zero || idleTimeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP transfer parameters.');
    }

    FtpDataChannel? data;
    try {
      final epsv = await _commandReply('EPSV');
      if (epsv.code != 229) {
        throw FormatException('FTP EPSV was not accepted (received ${epsv.code}).');
      }
      final endpoint = FtpPassiveEndpoint.parseEpsv(
        epsv.lines.single,
        controlHost: controlHost,
      );
      data = await FtpDataChannel.connectPassive(
        controlHost: controlHost,
        endpoint: endpoint,
        timeout: dataConnectTimeout,
      );

      await control.sendCommand('$command $path');
      final preliminary = await control.readReply(timeout: replyTimeout);
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FormatException(
          'FTP $command was not accepted (received ${preliminary.code}).',
        );
      }

      final transferred = await runData(data);
      await data.close();
      data = null;
      final completion = await control.readReply(timeout: replyTimeout);
      if (completion.code != 226 && completion.code != 250) {
        throw FormatException(
          'FTP transfer did not complete successfully (received ${completion.code}).',
        );
      }
      return transferred;
    } catch (_) {
      data?.destroy();
      // After a transfer starts, a missing/failed completion reply makes the
      // control stream ambiguous. Close rather than risk reusing it unsafely.
      await control.close();
      rethrow;
    }
  });

  Future<FtpReply> _commandReply(String command) async {
    await control.sendCommand(command);
    return control.readReply(timeout: replyTimeout);
  }
}
), '');
      if (parent != expected) {
        throw const FormatException(
          'FTP server returned a unique filename outside the requested directory.',
        );
      }
    }
    return slash < 0 || requestedDirectory.isEmpty || requestedDirectory == '.'
        ? name
        : '$requestedDirectory/$name';
  }

  /// Uploads [source] to one remote path using EPSV + STOR.
  Future<int> upload(
    String remotePath,
    Stream<List<int>> source, {
    int maxBytes = 1 << 40,
  }) => _transfer(
    command: 'STOR',
    path: remotePath,
    maxBytes: maxBytes,
    runData: (data) => data.pipeFrom(
      source,
      maxBytes: maxBytes,
      idleTimeout: idleTimeout,
    ),
  );

  Future<int> _transfer({
    required String command,
    required String path,
    required int maxBytes,
    required Future<int> Function(FtpDataChannel data) runData,
  }) => control.withTransaction(() async {
    if (controlHost.trim().isEmpty || path.isEmpty ||
        path.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f) ||
        maxBytes < 0 || replyTimeout <= Duration.zero ||
        dataConnectTimeout <= Duration.zero || idleTimeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP transfer parameters.');
    }

    FtpDataChannel? data;
    try {
      final epsv = await _commandReply('EPSV');
      if (epsv.code != 229) {
        throw FormatException('FTP EPSV was not accepted (received ${epsv.code}).');
      }
      final endpoint = FtpPassiveEndpoint.parseEpsv(
        epsv.lines.single,
        controlHost: controlHost,
      );
      data = await FtpDataChannel.connectPassive(
        controlHost: controlHost,
        endpoint: endpoint,
        timeout: dataConnectTimeout,
      );

      await control.sendCommand('$command $path');
      final preliminary = await control.readReply(timeout: replyTimeout);
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FormatException(
          'FTP $command was not accepted (received ${preliminary.code}).',
        );
      }

      final transferred = await runData(data);
      await data.close();
      data = null;
      final completion = await control.readReply(timeout: replyTimeout);
      if (completion.code != 226 && completion.code != 250) {
        throw FormatException(
          'FTP transfer did not complete successfully (received ${completion.code}).',
        );
      }
      return transferred;
    } catch (_) {
      data?.destroy();
      // After a transfer starts, a missing/failed completion reply makes the
      // control stream ambiguous. Close rather than risk reusing it unsafely.
      await control.close();
      rethrow;
    }
  });

  Future<FtpReply> _commandReply(String command) async {
    await control.sendCommand(command);
    return control.readReply(timeout: replyTimeout);
  }
}
