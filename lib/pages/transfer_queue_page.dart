import 'package:flutter/material.dart';

import '../models/transfer_task.dart';
import '../services/transfer_queue_store.dart';

const _queueCyan = Color(0xFF00D9F5);
const _queuePurple = Color(0xFFB44BFF);
const _queuePanel = Color(0xFF071727);

class TransferQueuePage extends StatefulWidget {
  const TransferQueuePage({super.key});

  @override
  State<TransferQueuePage> createState() => _TransferQueuePageState();
}

class _TransferQueuePageState extends State<TransferQueuePage> {
  final TransferQueueStore _store = TransferQueueStore();
  List<TransferTask> _tasks = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tasks = await _store.load();
      var recovered = false;
      final normalized = tasks.map((task) {
        if (task.status == TransferStatus.running) {
          recovered = true;
          return task.copyWith(
            status: TransferStatus.paused,
            error: 'Приложение было закрыто во время передачи. Требуется восстановление.',
          );
        }
        return task;
      }).toList();
      if (recovered) await _store.save(normalized);
      if (mounted) setState(() => _tasks = normalized);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _clearFinished() async {
    try {
      await _store.clearFinished();
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  String _statusLabel(TransferStatus status) => switch (status) {
    TransferStatus.queued => 'В очереди',
    TransferStatus.running => 'Передача',
    TransferStatus.paused => 'Приостановлено',
    TransferStatus.retrying => 'Повтор',
    TransferStatus.completed => 'Завершено',
    TransferStatus.failed => 'Ошибка',
    TransferStatus.skipped => 'Пропущено',
  };

  String _kindLabel(TransferKind kind) => switch (kind) {
    TransferKind.upload => 'Отправка на диск',
    TransferKind.download => 'Загрузка на телефон',
    TransferKind.backupPhoto => 'Резервная копия фото',
    TransferKind.backupVideo => 'Резервная копия видео',
    TransferKind.backupDocument => 'Резервная копия документа',
  };

  @override
  Widget build(BuildContext context) {
    final active = _tasks.where((task) => !task.isTerminal).length;
    return RefreshIndicator(
      onRefresh: _load,
      color: _queueCyan,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Передачи', style: TextStyle(
                  fontSize: 26, fontWeight: FontWeight.w800,
                  color: Colors.white,
                )),
              ),
              IconButton(
                tooltip: 'Обновить',
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh, color: _queueCyan),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _queuePanel,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: _queueCyan.withValues(alpha: .35)),
              boxShadow: [BoxShadow(
                color: _queueCyan.withValues(alpha: .07), blurRadius: 18,
              )],
            ),
            child: Row(
              children: [
                const Icon(Icons.sync_alt, color: _queueCyan, size: 30),
                const SizedBox(width: 14),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Очередь передач', style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w700,
                    )),
                    const SizedBox(height: 4),
                    Text('Активных задач: $active · Всего: ${_tasks.length}',
                      style: const TextStyle(color: Color(0xFF9CB3C8))),
                  ],
                )),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          ],
          const SizedBox(height: 18),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(36),
              child: Center(child: CircularProgressIndicator(color: _queueCyan)),
            )
          else if (_tasks.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 38, horizontal: 20),
              decoration: BoxDecoration(
                color: _queuePanel,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: _queuePurple.withValues(alpha: .3)),
              ),
              child: const Column(
                children: [
                  Icon(Icons.cloud_done_outlined, size: 48, color: _queueCyan),
                  SizedBox(height: 12),
                  Text('Очередь пока пуста', style: TextStyle(
                    color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700,
                  )),
                  SizedBox(height: 6),
                  Text('Задачи появятся здесь, когда будет подключен механизм выполнения передач.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFF9CB3C8))),
                ],
              ),
            )
          else ...[
            ..._tasks.map((task) => _TaskCard(
              task: task,
              statusLabel: _statusLabel(task.status),
              kindLabel: _kindLabel(task.kind),
            )),
            if (_tasks.any((task) => task.isTerminal))
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _clearFinished,
                  icon: const Icon(Icons.cleaning_services_outlined),
                  label: const Text('Очистить завершённые'),
                ),
              ),
          ],
          const SizedBox(height: 12),
          const Text(
            'Сейчас сохраняется состояние очереди. Автоматический запуск и продолжение передачи после обрыва ещё не подключены.',
            style: TextStyle(color: Color(0xFF718BA2), fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _TaskCard extends StatelessWidget {
  final TransferTask task;
  final String statusLabel;
  final String kindLabel;

  const _TaskCard({
    required this.task,
    required this.statusLabel,
    required this.kindLabel,
  });

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: _queuePanel,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: _queuePurple.withValues(alpha: .25)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          const Icon(Icons.insert_drive_file_outlined, color: _queueCyan),
          const SizedBox(width: 10),
          Expanded(child: Text(task.fileName, maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600))),
        ]),
        const SizedBox(height: 8),
        Text(kindLabel, style: const TextStyle(color: Color(0xFF9CB3C8))),
        const SizedBox(height: 8),
        LinearProgressIndicator(
          value: task.progress,
          backgroundColor: const Color(0xFF183047),
          color: _queueCyan,
        ),
        const SizedBox(height: 7),
        Row(children: [
          Expanded(child: Text(statusLabel,
            style: const TextStyle(color: _queueCyan, fontSize: 12))),
          Text('${(task.progress * 100).round()}%',
            style: const TextStyle(color: Colors.white, fontSize: 12)),
        ]),
        if (task.error != null) ...[
          const SizedBox(height: 6),
          Text(task.error!, style: const TextStyle(
            color: Colors.orangeAccent, fontSize: 12)),
        ],
      ],
    ),
  );
}
