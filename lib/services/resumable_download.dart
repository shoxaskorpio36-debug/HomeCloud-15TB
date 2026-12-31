import 'dart:io';

import 'resume_integrity.dart';
import 'transfer_control.dart';

/// App-owned local writer for a resumable remote download.
///
/// The partial file is preserved on read/network errors. A prefix is reused
/// only after it matches the current remote prefix, and the complete result is
/// verified again before it is returned to the caller.
class ResumableDownloadWriter {
  ResumableDownloadWriter._();

  // A logical transfer must have only one writer for its partial file.
  // This in-process guard prevents duplicate queue entries or UI actions from
  // interleaving appends and corrupting the saved byte offset.
  static final Set<String> _activePartialPaths = <String>{};

  static Future<File> download({
    required File partialFile,
    required int remoteSize,
    required RemoteRangeReader readRemote,
    void Function(int received, int? total)? onProgress,
    int chunkSize = ResumeIntegrity.defaultChunkSize,
    TransferControl? control,
  }) async {
    final lockKey = partialFile.absolute.path;
    if (!_activePartialPaths.add(lockKey)) {
      throw StateError(
        'Для этого временного файла уже выполняется другая передача.',
      );
    }

    try {
      if (remoteSize < 0) {
      throw ArgumentError.value(remoteSize, 'remoteSize');
    }
    if (chunkSize <= 0) {
      throw ArgumentError.value(chunkSize, 'chunkSize');
    }

    await partialFile.parent.create(recursive: true);
    if (!await partialFile.exists()) {
      await partialFile.create(exclusive: true);
    }

    var offset = await partialFile.length();
    if (offset > remoteSize) {
      final reset = await partialFile.open(mode: FileMode.write);
      await reset.close();
      offset = 0;
    }

    if (offset > 0) {
      final matches = await ResumeIntegrity.localPrefixMatchesRemote(
        localFile: partialFile,
        readRemote: readRemote,
        length: offset,
        chunkSize: chunkSize,
        checkpoint: control?.throwIfPauseRequested,
      );
      if (!matches) {
        final reset = await partialFile.open(mode: FileMode.write);
        await reset.close();
        offset = 0;
      }
    }

    onProgress?.call(offset, remoteSize);
    final output = await partialFile.open(mode: FileMode.append);
    try {
      var position = offset;
      while (position < remoteSize) {
        control?.throwIfPauseRequested();
        final remaining = remoteSize - position;
        final requestedLength =
            remaining < chunkSize ? remaining : chunkSize;
        final bytes = await readRemote(
          offset: position,
          length: requestedLength,
        );
        if (bytes.isEmpty) {
          throw StateError(
            'Передача остановилась до получения полного файла. Частичная копия сохранена.',
          );
        }
        if (bytes.length > requestedLength) {
          throw StateError(
            'Сервер вернул больше данных, чем запрошено. Частичная копия сохранена.',
          );
        }
        await output.writeFrom(bytes);
        position += bytes.length;
        await output.flush();
        onProgress?.call(position, remoteSize);
        // Finish and persist the received chunk before honoring a pause.
        control?.throwIfPauseRequested();
      }
    } finally {
      await output.close();
    }

    final actualSize = await partialFile.length();
    if (actualSize != remoteSize) {
      throw StateError(
        'Размер временного файла не совпадает с исходным. Частичная копия сохранена.',
      );
    }

    final localHash = await ResumeIntegrity.hashLocalPrefix(
      partialFile,
      remoteSize,
      checkpoint: control?.throwIfPauseRequested,
    );
    final remoteHash = await ResumeIntegrity.hashRemotePrefix(
      readRemote,
      remoteSize,
      chunkSize: chunkSize,
      checkpoint: control?.throwIfPauseRequested,
    );
    if (localHash != remoteHash) {
      throw StateError(
        'Исходный файл изменился во время скачивания или данные не совпали. Результат не принят.',
      );
    }

      return partialFile;
    } finally {
      _activePartialPaths.remove(lockKey);
    }
  }
}
