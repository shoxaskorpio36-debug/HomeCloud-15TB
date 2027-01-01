import 'ftp_control_channel.dart';

/// Performs the FTP USER/PASS login exchange over an existing control channel.
///
/// Credentials are never included in exceptions or diagnostic strings. This
/// class supports only the standard USER/PASS flow; account (ACCT) challenges
/// and TLS/FTPS are deliberately unsupported.
class FtpAuthenticator {
  const FtpAuthenticator._();

  static Future<void> login({
    required FtpControlChannel control,
    required String username,
    required String password,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    _validateCredential(username, 'username');
    _validateCredential(password, 'password');
    if (username.isEmpty || timeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP authentication parameters.');
    }

    await control.withTransaction(() async {
      try {
        await control.sendCommand('USER $username');
        final userReply = await control.readReply(timeout: timeout);
        if (userReply.code == 230) return;
        if (userReply.code != 331) {
          throw FormatException(
            'FTP username was not accepted (reply ${userReply.code}).',
          );
        }

        await control.sendCommand('PASS $password');
        final passwordReply = await control.readReply(timeout: timeout);
        if (passwordReply.code != 230) {
          throw FormatException(
            'FTP password authentication failed (reply ${passwordReply.code}).',
          );
        }
      } catch (_) {
        // Do not reuse a session whose authentication state is uncertain.
        await control.close();
        rethrow;
      }
    });
  }

  static void _validateCredential(String value, String label) {
    if (value.length > 505 ||
        value.codeUnits.any((unit) => unit < 0x20 || unit > 0x7e)) {
      throw ArgumentError('Invalid FTP $label.');
    }
  }
}
