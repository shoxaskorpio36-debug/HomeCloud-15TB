import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/transfer_task.dart';

/// Durable metadata store for transfer jobs. File bytes remain on their
/// original source/destination; this store only persists queue state.
class TransferQueueStore {
  static const _storageKey = 'home_cloud_transfer_queue_v1';

  Future<List<TransferTask>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty) return <TransferTask>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) {
        throw const FormatException('Корень очереди должен быть списком.');
      }
      final tasks = <TransferTask>[];
      final ids = <String>{};
      for (var index = 0; index < decoded.length; index++) {
        final item = decoded[index];
        if (item is! Map<String, dynamic>) {
          throw FormatException('Запись очереди №${index + 1} имеет неверный формат.');
        }
        final task = TransferTask.fromJson(item);
        if (task.id.trim().isEmpty || !ids.add(task.id)) {
          throw FormatException('Пустой или повторяющийся ID задачи: ${task.id}');
        }
        tasks.add(task);
      }
      tasks.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      return tasks;
    } on Object catch (error) {
      // Never reinterpret a corrupt persisted queue as an empty queue: a later
      // save could otherwise overwrite recoverable task metadata.
      throw StateError(
        'Не удалось прочитать сохранённую очередь передач; '
        'исходные данные оставлены без изменений: $error',
      );
    }
  }

  Future<void> save(List<TransferTask> tasks) async {
    final prefs = await SharedPreferences.getInstance();
    final payload = jsonEncode(tasks.map((task) => task.toJson()).toList());
    final saved = await prefs.setString(_storageKey, payload);
    if (!saved) throw StateError('Не удалось сохранить очередь передач.');
  }

  Future<void> upsert(TransferTask task) async {
    final tasks = await load();
    final index = tasks.indexWhere((item) => item.id == task.id);
    if (index < 0) {
      tasks.add(task);
    } else {
      tasks[index] = task;
    }
    await save(tasks);
  }

  Future<void> remove(String id) async {
    final tasks = await load();
    tasks.removeWhere((task) => task.id == id);
    await save(tasks);
  }

  Future<void> clearFinished() async {
    final tasks = await load();
    tasks.removeWhere((task) => task.isTerminal);
    await save(tasks);
  }
}
