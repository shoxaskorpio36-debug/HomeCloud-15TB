import 'dart:async';

import 'package:flutter/material.dart';

import '../models/transfer_task.dart';
import '../services/transfer_queue_manager.dart';
import '../theme/app_theme.dart';

const _panel = Color(0xFF071727);
const _cyan = Color(0xFF00D9F5);
const _purple = Color(0xFFB44BFF);
const _muted = Color(0xFF9CB3C8);

String _tr(BuildContext context, String ru, String en) =>
    Localizations.localeOf(context).languageCode == 'en' ? en : ru;

class TransferQueuePage extends StatefulWidget {
  final TransferQueueManager queue;
  final Future<void> Function(TransferTask task) onResume;
  final Future<void> Function(TransferTask task) onPause;
  final bool Function(TransferTask task) canPause;
  final bool Function(TransferTask task) canResume;
  const TransferQueuePage({
    super.key,
    required this.queue,
    required this.onResume,
    required this.onPause,
    required this.canPause,
    required this.canResume,
  });

  @override
  State<TransferQueuePage> createState() => _TransferQueuePageState();
}

class _TransferQueuePageState extends State<TransferQueuePage> {
  TransferQueueManager get _queue => widget.queue;
  late Future<List<TransferTask>> _tasks;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _tasks = _queue.list();
    // Keep progress/status current while this page is visible.
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) unawaited(_refresh().catchError((_) {}));
    });
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    final pending = _queue.list();
    setState(() => _tasks = pending);
    await pending;
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  String _status(BuildContext context, TransferStatus status) => switch (status) {
    TransferStatus.queued => _tr(context, 'В очереди', 'Queued'),
    TransferStatus.running => _tr(context, 'Выполняется', 'In progress'),
    TransferStatus.paused => _tr(context, 'Приостановлено', 'Paused'),
    TransferStatus.retrying => _tr(context, 'Ожидает повтора', 'Retry pending'),
    TransferStatus.completed => _tr(context, 'Завершено', 'Completed'),
    TransferStatus.failed => _tr(context, 'Ошибка', 'Failed'),
    TransferStatus.skipped => _tr(context, 'Пропущено', 'Skipped'),
  };

  String _kind(BuildContext context, TransferKind kind) => switch (kind) {
    TransferKind.upload => _tr(context, 'Загрузка на диск', 'Upload to storage'),
    TransferKind.download => _tr(context, 'Скачивание на телефон', 'Download to phone'),
    TransferKind.backupPhoto => _tr(context, 'Резервная копия фото', 'Photo backup'),
    TransferKind.backupVideo => _tr(context, 'Резервная копия видео', 'Video backup'),
    TransferKind.backupDocument => _tr(context, 'Резервная копия документов', 'Document backup'),
  };

  Color _statusColor(BuildContext context, TransferStatus status) {
    final palette = Theme.of(context).extension<AppThemePalette>();
    return switch (status) {
      // Completion/error/pause colors communicate state, not visual theme.
      TransferStatus.completed => const Color(0xFF00E6B8),
      TransferStatus.failed => Colors.redAccent,
      TransferStatus.paused => Colors.orangeAccent,
      // In-progress and pending states follow the selected app theme.
      TransferStatus.running => palette?.primary ?? _cyan,
      TransferStatus.queued || TransferStatus.retrying =>
        palette?.secondary ?? _purple,
      TransferStatus.skipped => palette?.muted ?? _muted,
    };
  }

  String _size(int bytes) {
    if (bytes <= 0) return '—';
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
    Positioned(top: -100, right: -110, child: _QueueGlow(color: Theme.of(context).extension<AppThemePalette>()?.secondary ?? _purple)),
    Positioned(bottom: 80, left: -150, child: _QueueGlow(color: Theme.of(context).extension<AppThemePalette>()?.primary ?? _cyan)),
    FutureBuilder<List<TransferTask>>(
      future: _tasks,
      builder: (context, snapshot) {
        final tasks = snapshot.data ?? const <TransferTask>[];
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
          children: [
            Row(children: [
              Icon(Icons.cloud_sync_rounded, color: Theme.of(context).extension<AppThemePalette>()?.primary ?? _cyan, size: 30),
              const SizedBox(width: 11),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_tr(context, 'Очередь передач', 'Transfer queue'),
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                Text(_tr(context, 'СОСТОЯНИЕ ПЕРЕДАЧ • АВТООБНОВЛЕНИЕ 2 СЕК', 'TRANSFER STATUS • AUTO-REFRESH 2 SEC'),
                    style: TextStyle(color: Theme.of(context).extension<AppThemePalette>()?.muted ?? _muted, fontSize: 9, letterSpacing: 1.1)),
              ])),
              IconButton(
                tooltip: _tr(context, 'Обновить', 'Refresh'),
                onPressed: _refresh,
                icon: Icon(Icons.refresh_rounded, color: Theme.of(context).extension<AppThemePalette>()?.primary ?? _cyan),
              ),
            ]),
            const SizedBox(height: 17),
            if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData)
              Center(child: Padding(
                padding: const EdgeInsets.all(32),
                child: CircularProgressIndicator(color: Theme.of(context).extension<AppThemePalette>()?.primary ?? _cyan),
              ))
            else if (snapshot.hasError)
              _QueuePanel(child: Text(
                _tr(context, 'Не удалось прочитать очередь: ${snapshot.error}',
                    'Could not read the queue: ${snapshot.error}'),
                style: const TextStyle(color: Colors.orangeAccent),
              ))
            else if (tasks.isEmpty)
              _QueuePanel(child: Column(children: [
                Icon(Icons.cloud_done_outlined, color: Theme.of(context).extension<AppThemePalette>()?.primary ?? _cyan, size: 52),
                const SizedBox(height: 12),
                Text(_tr(context, 'Очередь пока пуста', 'The queue is empty'),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 7),
                Text(_tr(context,
                    'Здесь будут отображаться реальные загрузки и скачивания, их прогресс и результат.',
                    'Real uploads and downloads, their progress and results will appear here.'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Theme.of(context).extension<AppThemePalette>()?.muted ?? _muted, height: 1.45)),
              ]))
            else ...[
              _QueuePanel(child: Row(children: [
                Icon(Icons.list_alt_rounded, color: Theme.of(context).extension<AppThemePalette>()?.primary ?? _cyan),
                const SizedBox(width: 9),
                Text(_tr(context, 'Всего задач: ${tasks.length}', 'Total tasks: ${tasks.length}'),
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                const Spacer(),
                Text('${tasks.where((t) => t.status == TransferStatus.completed).length} ${_tr(context, 'готово', 'done')}',
                    style: const TextStyle(color: Color(0xFF00E6B8), fontSize: 12)),
              ])),
              const SizedBox(height: 12),
              ...tasks.reversed.map((task) {
                final color = _statusColor(context, task.status);
                final progress = task.totalBytes > 0 ? task.progress : 0.0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _QueuePanel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(task.kind == TransferKind.upload ? Icons.cloud_upload_outlined : Icons.download_rounded,
                          color: color, size: 22),
                      const SizedBox(width: 9),
                      Expanded(child: Text(task.fileName,
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700))),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(color: color.withValues(alpha: .12),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: color.withValues(alpha: .4))),
                        child: Text(_status(context, task.status),
                            style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold)),
                      ),
                    ]),
                    const SizedBox(height: 8),
                    Text(_kind(context, task.kind), style: TextStyle(color: Theme.of(context).extension<AppThemePalette>()?.muted ?? _muted, fontSize: 12)),
                    const SizedBox(height: 11),
                    ClipRRect(borderRadius: BorderRadius.circular(10), child: LinearProgressIndicator(
                      minHeight: 7,
                      value: task.status == TransferStatus.completed ? 1 : progress,
                      backgroundColor: Colors.white10,
                      valueColor: AlwaysStoppedAnimation<Color>(color),
                    )),
                    const SizedBox(height: 7),
                    Row(children: [
                      Text('${_size(task.transferredBytes)} / ${_size(task.totalBytes)}',
                          style: TextStyle(color: Theme.of(context).extension<AppThemePalette>()?.muted ?? _muted, fontSize: 11)),
                      const Spacer(),
                      Text('${(progress * 100).toStringAsFixed(0)}%',
                          style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12)),
                    ]),
                    if (task.error != null && task.error!.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(task.error!, style: const TextStyle(color: Colors.orangeAccent, fontSize: 11, height: 1.35)),
                    ],
                    if (widget.canResume(task) &&
                        (task.status == TransferStatus.paused ||
                         task.status == TransferStatus.failed ||
                         task.status == TransferStatus.retrying ||
                         task.status == TransferStatus.queued ||
                         task.status == TransferStatus.completed)) ...[
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonalIcon(
                          onPressed: () => widget.onResume(task),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: Text(task.status == TransferStatus.completed
                              ? _tr(context, 'Сохранить на телефон', 'Save to phone')
                              : _tr(context, 'Продолжить скачивание', 'Resume download')),
                        ),
                      ),
                    ],
                    if (task.status == TransferStatus.running &&
                        widget.canPause(task)) ...[
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            await widget.onPause(task);
                            if (mounted) await _refresh();
                          },
                          icon: const Icon(Icons.pause_rounded),
                          label: Text(_tr(context, 'Приостановить', 'Pause')),
                        ),
                      ),
                    ],
                    if (task.status == TransferStatus.paused) ...[
                      const SizedBox(height: 8),
                      Text(_tr(context,
                          task.kind == TransferKind.download
                              ? 'Передача остановлена. Для SMB частичный файл сохраняется; продолжение проверяет уже полученные данные.'
                              : 'Передача остановлена. Повторная загрузка пока требует отдельной проверки безопасности.',
                          task.kind == TransferKind.download
                              ? 'Transfer stopped. For SMB, the partial file is retained; resume validates the existing data.'
                              : 'Transfer stopped. Retrying uploads requires additional safety validation.'),
                          style: TextStyle(color: Theme.of(context).extension<AppThemePalette>()?.muted ?? _muted, fontSize: 11, height: 1.35)),
                    ],
                  ])),
                );
              }),
            ],
          ],
        );
      },
    ),
  ]);
}

class _QueuePanel extends StatelessWidget {
  final Widget child;
  const _QueuePanel({required this.child});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Theme.of(context).extension<AppThemePalette>()?.surface ?? _panel,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(
        color: (Theme.of(context).extension<AppThemePalette>()?.outline ?? _cyan)
            .withValues(alpha: .8),
      ),
      boxShadow: [
        BoxShadow(
          color: (Theme.of(context).extension<AppThemePalette>()?.primary ?? _cyan)
              .withValues(alpha: .035),
          blurRadius: 16,
        ),
      ],
    ),
    child: child,
  );
}

class _QueueGlow extends StatelessWidget {
  final Color color;
  const _QueueGlow({required this.color});
  @override
  Widget build(BuildContext context) => IgnorePointer(child: Container(
    width: 250, height: 250,
    decoration: BoxDecoration(shape: BoxShape.circle,
      gradient: RadialGradient(colors: [color.withValues(alpha: .13), color.withValues(alpha: 0)])),
  ));
}
