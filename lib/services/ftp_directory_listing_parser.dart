import '../models/remote_file_entry.dart';

/// Parses RFC 3659 MLSD records without guessing at legacy LIST formats.
///
/// Unsupported entry types and malformed records are ignored. In particular,
/// symbolic links and server pseudo-directories are never exposed as files.
class FtpDirectoryListingParser {
  FtpDirectoryListingParser._();

  static List<RemoteFileEntry> parseMlsd(
    String response, {
    String directory = '',
  }) {
    final safeDirectory = RemotePath.normalizeDirectory(directory);
    final entries = <RemoteFileEntry>[];

    for (final rawLine in response.split(RegExp(r'\r?\n'))) {
      final line = rawLine.endsWith('\r')
          ? rawLine.substring(0, rawLine.length - 1)
          : rawLine;
      if (line.isEmpty) continue;

      final separator = line.indexOf(' ');
      if (separator <= 0 || separator == line.length - 1) continue;

      final factsText = line.substring(0, separator);
      final name = line.substring(separator + 1);
      if (name.isEmpty) continue;

      final facts = <String, String>{};
      var malformed = false;
      for (final fact in factsText.split(';')) {
        if (fact.isEmpty) continue;
        final equals = fact.indexOf('=');
        if (equals <= 0) {
          malformed = true;
          break;
        }
        final key = fact.substring(0, equals).toLowerCase();
        final value = fact.substring(equals + 1);
        if (key.isEmpty || value.isEmpty || facts.containsKey(key)) {
          malformed = true;
          break;
        }
        facts[key] = value;
      }
      if (malformed) continue;

      final type = facts['type']?.toLowerCase();
      final isDirectory = type == 'dir';
      if (type != 'file' && !isDirectory) continue;

      // RemotePath rejects traversal, separators, and NUL in server names.
      late final String path;
      try {
        path = RemotePath.child(safeDirectory, name);
      } on ArgumentError {
        continue;
      }

      final sizeText = facts['size'];
      final size = isDirectory || sizeText == null
          ? null
          : int.tryParse(sizeText);
      if (!isDirectory && sizeText != null &&
          (size == null || size < 0)) {
        continue;
      }

      entries.add(RemoteFileEntry(
        name: name,
        path: path,
        isDirectory: isDirectory,
        sizeBytes: size,
        modifiedAt: _parseModify(facts['modify']),
      ));
    }

    return List<RemoteFileEntry>.unmodifiable(entries);
  }

  static DateTime? _parseModify(String? value) {
    if (value == null) return null;
    final match = RegExp(
      r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\.(\d+))?$',
    ).firstMatch(value);
    if (match == null) return null;

    final parts = List<int>.generate(
      6,
      (index) => int.parse(match.group(index + 1)!),
    );
    final fraction = match.group(7) ?? '';
    final milliseconds = fraction.isEmpty
        ? 0
        : int.parse((fraction + '000').substring(0, 3));
    final result = DateTime.utc(
      parts[0], parts[1], parts[2], parts[3], parts[4], parts[5],
      milliseconds,
    );

    // DateTime.utc normalizes invalid dates; reject rather than misreport them.
    if (result.year != parts[0] || result.month != parts[1] ||
        result.day != parts[2] || result.hour != parts[3] ||
        result.minute != parts[4] || result.second != parts[5]) {
      return null;
    }
    return result;
  }
}
