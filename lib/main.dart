import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'cloud_storage_service.dart';
import 'models/remote_file_entry.dart';
import 'models/transfer_task.dart';
import 'pages/transfer_queue_page.dart';
import 'models/upload_category.dart';
import 'services/transfer_queue_manager.dart';
import 'services/backup_transfer_queue_worker.dart';
import 'services/backup_transfer_executor.dart';
import 'services/backup_manifest_store.dart';
import 'services/transfer_dispatcher.dart';
import 'services/transfer_control.dart';
import 'services/disposable_cache.dart';
import 'services/ssdp_discovery.dart';
import 'services/ws_discovery.dart';
import 'services/mdns_discovery.dart';
import 'services/tcp_endpoint_probe.dart';
import 'theme/app_theme.dart';

const _bg = Color(0xFF030912);
const _cyan = Color(0xFF00D9F5);
const _purple = Color(0xFFB44BFF);
const _muted = Color(0xFF9CB3C8);
// One app-scoped queue manager: all screens and startup recovery share
// the same serialized state lane and persistence store.
final TransferQueueManager _transferQueue = TransferQueueManager();
final TransferDispatcher _transferDispatcher =
    TransferDispatcher(queue: _transferQueue);

String _credentialKey(StorageProfile p) => 'hc_password_${p.protocol.name}_${p.host}_${p.port}_${p.share}_${p.username}';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Recover persisted transfers before the UI can start a new operation.
  // This prevents a fresh transfer from racing startup recovery.
  try {
    await _transferQueue.recoverInterruptedTasks();
    try {
      await _attachPendingBackupTransfers();
    } catch (error, stackTrace) {
      // A backup profile or credential may be temporarily unavailable.
      // Keep the app usable; queued backup jobs remain persisted for retry.
      debugPrint('Home Cloud backup worker startup failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
    runApp(const HomeCloudApp());
  } catch (error, stackTrace) {
    debugPrint('Home Cloud transfer queue recovery failed: $error');
    debugPrintStack(stackTrace: stackTrace);
    runApp(QueueRecoveryFailureApp(error: error.toString()));
  }
}

Future<void> _attachPendingBackupTransfers() async {
  final pending = await _transferQueue.list();
  final hasPendingBackup = pending.any((task) =>
      (task.kind == TransferKind.backupPhoto ||
       task.kind == TransferKind.backupVideo ||
       task.kind == TransferKind.backupDocument) &&
      (task.status == TransferStatus.queued ||
       task.status == TransferStatus.retrying));
  if (!hasPendingBackup) return;

  final prefs = await SharedPreferences.getInstance();
  final rawProfiles = prefs.getString('storage_profiles');
  if (rawProfiles == null) {
    throw StateError('Не найдены сохранённые профили хранилища для резервных копий.');
  }
  final decodedProfiles = jsonDecode(rawProfiles);
  if (decodedProfiles is! List) {
    throw StateError('Список профилей хранилища имеет неверный формат.');
  }
  final profiles = decodedProfiles
      .map((item) => StorageProfile.fromJson(
            Map<String, dynamic>.from(item as Map),
          ))
      .toList();
  const secure = FlutterSecureStorage();
  final manifest = await BackupManifestStore.open();
  final gateway = CloudStorageBackupUploadGateway(
    storage: CloudStorageService(),
    resolveConnection: (profileId) async {
      StorageProfile? profile;
      for (final candidate in profiles) {
        final key = '${candidate.protocol.name}|${candidate.host}|${candidate.port}|${candidate.share}|${candidate.username}';
        if (key == profileId) {
          profile = candidate;
          break;
        }
      }
      if (profile == null) {
        throw StateError('Профиль хранилища для задачи резервного копирования не найден.');
      }
      final password = await secure.read(key: _credentialKey(profile));
      if (password == null) {
        throw StateError('Пароль профиля не найден в защищённом хранилище.');
      }
      return CloudConnection(
        protocol: CloudProtocol.values.byName(profile.protocol.name),
        host: profile.host,
        port: int.tryParse(profile.port) ?? profile.protocol.defaultPort,
        username: profile.username,
        password: password,
        path: profile.share,
        expectedHostFingerprint: profile.hostFingerprint,
      );
    },
  );
  final worker = BackupTransferQueueWorker(
    queue: _transferQueue,
    dispatcher: _transferDispatcher,
    executor: BackupTransferExecutor(
      gateway: gateway,
      manifest: manifest,
    ),
    onTaskError: (task, error, stackTrace) {
      debugPrint('Home Cloud backup task ${task.id} failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    },
  );
  await worker.attachPendingBackups();
}

String _tr(BuildContext context, String ru, String en) =>
    Localizations.localeOf(context).languageCode == 'en' ? en : ru;

Future<void> _resumeSavedDownload(
  BuildContext context,
  TransferTask task,
  List<StorageProfile> profiles,
) async {
  final profileId = '${task.profileId}';
  StorageProfile? profile;
  for (final candidate in profiles) {
    final key = '${candidate.protocol.name}|${candidate.host}|${candidate.port}|${candidate.share}|${candidate.username}';
    if (key == profileId) {
      profile = candidate;
      break;
    }
  }
  if (profile == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Профиль подключения для этой задачи не найден.')),
    );
    return;
  }
  if (task.kind != TransferKind.download ||
      !CloudStorageService.capabilitiesFor(
        CloudProtocol.values.byName(profile.protocol.name),
      ).resumableDownload) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Возобновление этой задачи пока не поддерживается.')),
    );
    return;
  }

  final messenger = ScaffoldMessenger.of(context);
  try {
    final support = await getApplicationSupportDirectory();
    final resumeKey = sha256.convert(utf8.encode(
      '${profileId}|${task.remotePath}',
    )).toString();
    final partial = File('${support.path}/homecloud-resume/$resumeKey.part');
    await partial.parent.create(recursive: true);

    // Completed transfers may retain a partial file when the save dialog was
    // cancelled. Saving it again is a local operation; no network is started.
    if (task.status == TransferStatus.completed) {
      if (!await partial.exists()) {
        throw StateError('Временная копия отсутствует: возможно, файл уже сохранён на телефон.');
      }
      final saved = await FilePicker.saveFileFromStream(
        fileName: task.fileName,
        data: partial.openRead().map((chunk) => Uint8List.fromList(chunk)),
        mimeType: 'application/octet-stream',
        dialogTitle: 'Сохранить файл на телефон',
      );
      if (saved != null && await partial.exists()) {
        await partial.delete();
        messenger.showSnackBar(SnackBar(content: Text('Файл «${task.fileName}» сохранён на телефон.')));
      } else {
        messenger.showSnackBar(const SnackBar(content: Text('Сохранение отменено. Временная копия оставлена.')));
      }
      return;
    }

    if (task.status == TransferStatus.paused || task.status == TransferStatus.failed) {
      await _transferQueue.retry(task.id);
    } else if (task.status != TransferStatus.queued &&
               task.status != TransferStatus.retrying) {
      throw StateError('Задача больше не ожидает возобновления.');
    }

    const secure = FlutterSecureStorage();
    final password = await secure.read(key: _credentialKey(profile));
    if (password == null) {
      throw StateError('Пароль профиля не найден в защищённом хранилище.');
    }

    final connection = CloudConnection(
      protocol: CloudProtocol.values.byName(profile.protocol.name),
      host: profile.host,
      port: int.tryParse(profile.port) ?? profile.protocol.defaultPort,
      username: profile.username,
      password: password,
      path: profile.share,
      expectedHostFingerprint: profile.hostFingerprint,
    );

    await _transferDispatcher.attachControlled(
      task.id,
      execute: (runningTask, reportProgress, control) async {
        await CloudStorageService().downloadFile(
          connection,
          remotePath: runningTask.remotePath,
          destinationPath: partial.path,
          expectedSizeBytes: runningTask.totalBytes > 0 ? runningTask.totalBytes : null,
          resumeFilePath: partial.path,
          onProgress: (received, total) => reportProgress(received),
          control: control,
        );
      },
    );

    final resumedTasks = (await _transferQueue.list())
        .where((item) => item.id == task.id)
        .toList();
    if (resumedTasks.isNotEmpty &&
        resumedTasks.first.status == TransferStatus.paused) {
      messenger.showSnackBar(const SnackBar(
        content: Text('Скачивание приостановлено. Полученные данные сохранены.'),
      ));
      return;
    }
    if (!await partial.exists()) {
      throw StateError('После завершения не найден локальный файл.');
    }
    final saved = await FilePicker.saveFileFromStream(
      fileName: task.fileName,
      data: partial.openRead().map((chunk) => Uint8List.fromList(chunk)),
      mimeType: 'application/octet-stream',
      dialogTitle: 'Сохранить файл на телефон',
    );
    if (saved != null && await partial.exists()) {
      await partial.delete();
      messenger.showSnackBar(SnackBar(content: Text('Файл «${task.fileName}» сохранён на телефон.')));
    } else {
      messenger.showSnackBar(const SnackBar(content: Text('Сохранение отменено. Готовая копия оставлена для повторного сохранения.')));
    }
  } catch (error) {
    messenger.showSnackBar(SnackBar(
      content: Text('Не удалось возобновить передачу: ${error.toString().replaceFirst('Bad state: ', '')}'),
    ));
  }
}

class QueueRecoveryFailureApp extends StatefulWidget {
  final String error;
  const QueueRecoveryFailureApp({super.key, required this.error});

  @override
  State<QueueRecoveryFailureApp> createState() => _QueueRecoveryFailureAppState();
}

class _QueueRecoveryFailureAppState extends State<QueueRecoveryFailureApp> {
  bool checking = false;
  String? retryError;

  Future<void> _retry() async {
    if (checking) return;
    setState(() { checking = true; retryError = null; });
    try {
      await _transferQueue.recoverInterruptedTasks();
      if (!mounted) return;
      runApp(const HomeCloudApp());
    } catch (error) {
      if (mounted) setState(() => retryError = error.toString());
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: _bg),
    home: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.warning_amber_rounded, color: Colors.orangeAccent, size: 56),
                const SizedBox(height: 18),
                const Text(
                  'Не удалось восстановить очередь передач',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Чтобы не потерять сохранённые задачи, приложение временно заблокировано. Данные очереди не очищены и не перезаписаны.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                SelectableText(widget.error, textAlign: TextAlign.center),
                if (retryError != null) ...[
                  const SizedBox(height: 10),
                  SelectableText(retryError!, textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.orangeAccent)),
                ],
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: checking ? null : _retry,
                  icon: checking
                    ? const SizedBox(width: 18, height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh),
                  label: Text(checking ? 'Проверяем…' : 'Повторить проверку'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class HomeCloudApp extends StatefulWidget {
  const HomeCloudApp({super.key});
  @override
  State<HomeCloudApp> createState() => _HomeCloudAppState();
}

class _HomeCloudAppState extends State<HomeCloudApp> {
  Locale _locale = const Locale('ru');
  AppThemeStyle _themeStyle = AppThemeCatalog.defaultStyle;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final savedLanguage = prefs.getString('app_language') ?? 'ru';
    final language = savedLanguage == 'en' ? 'en' : 'ru';
    final style = await ThemeSettingsStore().load();
    if (mounted) {
      setState(() {
        _locale = Locale(language);
        _themeStyle = style;
      });
    }
  }

  Future<void> _setLocale(String language) async {
    setState(() => _locale = Locale(language));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_language', language);
  }

  Future<void> _setTheme(AppThemeStyle style) async {
    final previous = _themeStyle;
    setState(() => _themeStyle = style);
    try {
      await ThemeSettingsStore().save(style);
    } catch (_) {
      if (mounted) setState(() => _themeStyle = previous);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: _locale,
    supportedLocales: const [Locale('ru'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    title: 'Home Cloud',
    theme: AppThemeCatalog.theme(_themeStyle),
    home: HomeShell(
      onLanguageChanged: _setLocale,
      themeStyle: _themeStyle,
      onThemeChanged: _setTheme,
    ),
  );
}

enum StorageProtocol { smb, webdav, sftp, ftp, ftps }
extension ProtocolInfo on StorageProtocol {
  String get label => switch (this) {
    StorageProtocol.smb => 'SMB 2/3', StorageProtocol.webdav => 'WebDAV',
    StorageProtocol.sftp => 'SFTP', StorageProtocol.ftp => 'FTP', StorageProtocol.ftps => 'FTPS',
  };
  int get defaultPort => switch (this) {
    StorageProtocol.smb => 445, StorageProtocol.webdav => 80,
    StorageProtocol.sftp => 22, StorageProtocol.ftp => 21, StorageProtocol.ftps => 990,
  };
  IconData get icon => switch (this) {
    StorageProtocol.smb => Icons.folder_shared_outlined, StorageProtocol.webdav => Icons.language,
    StorageProtocol.sftp => Icons.lock_outline, StorageProtocol.ftp => Icons.swap_horiz,
    StorageProtocol.ftps => Icons.verified_user_outlined,
  };
}

class StorageProfile {
  final String name, host, port, share, username, hostFingerprint;
  final StorageProtocol protocol;
  const StorageProfile({required this.name, required this.host, required this.port, required this.share, required this.username, required this.protocol, this.hostFingerprint = ''});
  Map<String, dynamic> toJson() => {'name': name, 'host': host, 'port': port, 'share': share, 'username': username, 'protocol': protocol.name, 'hostFingerprint': hostFingerprint};
  factory StorageProfile.fromJson(Map<String, dynamic> j) => StorageProfile(
    name: j['name'] ?? 'Хранилище', host: j['host'] ?? '', port: j['port'] ?? '445',
    share: j['share'] ?? '', username: j['username'] ?? '', hostFingerprint: j['hostFingerprint'] ?? '',
    protocol: StorageProtocol.values.firstWhere((p) => p.name == j['protocol'], orElse: () => StorageProtocol.smb),
  );
}

class StorageProfileSelection {
  static int restoreIndex({required int savedIndex, required int profileCount}) {
    if (profileCount <= 0) return -1;
    return savedIndex.clamp(0, profileCount - 1).toInt();
  }

  static int afterDeletion({
    required int selectedIndex,
    required int deletedIndex,
    required int remainingCount,
  }) {
    if (remainingCount <= 0) return -1;
    if (selectedIndex > deletedIndex) return selectedIndex - 1;
    if (selectedIndex == deletedIndex) {
      return deletedIndex.clamp(0, remainingCount - 1).toInt();
    }
    return selectedIndex.clamp(0, remainingCount - 1).toInt();
  }
}

class HomeShell extends StatefulWidget {
  final ValueChanged<String> onLanguageChanged;
  final AppThemeStyle themeStyle;
  final ValueChanged<AppThemeStyle> onThemeChanged;
  const HomeShell({
    super.key,
    required this.onLanguageChanged,
    required this.themeStyle,
    required this.onThemeChanged,
  });
  @override
  State<HomeShell> createState() => _HomeShellState();
}
class _HomeShellState extends State<HomeShell> {
  int index = 0;
  int selectedProfileIndex = -1;
  List<StorageProfile> profiles = [];
  @override
  void initState() { super.initState(); _loadProfiles(); }
  Future<void> _loadProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('storage_profiles');
    if (raw != null) {
      try { profiles = (jsonDecode(raw) as List).map((e) => StorageProfile.fromJson(e)).toList(); } catch (_) {}
    }
    final savedIndex = prefs.getInt('active_storage_profile_index') ?? -1;
    selectedProfileIndex = StorageProfileSelection.restoreIndex(savedIndex: savedIndex, profileCount: profiles.length);
    if (mounted) setState(() {});
  }
  StorageProfile? get activeProfile =>
      selectedProfileIndex >= 0 && selectedProfileIndex < profiles.length
          ? profiles[selectedProfileIndex]
          : null;
  Future<void> _saveProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('storage_profiles', jsonEncode(profiles.map((e) => e.toJson()).toList()));
    await prefs.setInt('active_storage_profile_index', selectedProfileIndex);
  }
  Future<void> _selectProfile(int value) async {
    if (value < 0 || value >= profiles.length) return;
    setState(() => selectedProfileIndex = value);
    await _saveProfiles();
  }
  Future<void> _deleteProfile(int value) async {
    if (value < 0 || value >= profiles.length) return;
    setState(() {
      profiles.removeAt(value);
      selectedProfileIndex = StorageProfileSelection.afterDeletion(
        selectedIndex: selectedProfileIndex,
        deletedIndex: value,
        remainingCount: profiles.length,
      );
    });
    await _saveProfiles();
  }
  Future<void> _openDiscovery() async {
    final profile = await Navigator.push<StorageProfile>(
      context,
      MaterialPageRoute(builder: (_) => const NetworkDiscoveryPage()),
    );
    if (profile != null && mounted) {
      setState(() {
        profiles.add(profile);
        selectedProfileIndex = profiles.length - 1;
      });
      await _saveProfiles();
    }
  }
  Future<void> _addProfile() async {
    final profile = await Navigator.push<StorageProfile>(context, MaterialPageRoute(builder: (_) => const AddConnectionPage()));
    if (profile != null) {
      setState(() {
        profiles.add(profile);
        selectedProfileIndex = profiles.length - 1;
      });
      await _saveProfiles();
    }
  }
  @override
  Widget build(BuildContext context) {
    final pages = [
      HomePage(profile: activeProfile),
      FileManagerPage(profile: activeProfile),
      SimplePage(title: _tr(context, 'Фото и видео', 'Photos & videos'), icon: Icons.photo_library_outlined, message: _tr(context, 'Автоматическое резервное копирование фото и видео будет доступно после подключения фоновых заданий.', 'Automatic photo and video backup will be available after background tasks are connected.')),
      TransferQueuePage(
        queue: _transferQueue,
        onResume: (task) => _resumeSavedDownload(context, task, profiles),
        canResume: (task) => task.kind == TransferKind.download &&
            profiles.any((profile) =>
                '${profile.protocol.name}|${profile.host}|${profile.port}|${profile.share}|${profile.username}' ==
                    task.profileId &&
                CloudStorageService.capabilitiesFor(
                  CloudProtocol.values.byName(profile.protocol.name),
                ).resumableDownload),
        canPause: (task) => task.kind == TransferKind.download &&
            profiles.any((profile) =>
                '${profile.protocol.name}|${profile.host}|${profile.port}|${profile.share}|${profile.username}' ==
                    task.profileId &&
                CloudStorageService.capabilitiesFor(
                  CloudProtocol.values.byName(profile.protocol.name),
                ).resumableDownload),
        onPause: (task) async {
          try {
            await _transferDispatcher.pause(task.id);
          } catch (error) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text('Не удалось приостановить передачу: ${error.toString().replaceFirst('Bad state: ', '')}'),
              ));
            }
          }
        },
      ),
      SettingsPage(
        profiles: profiles,
        selectedProfileIndex: selectedProfileIndex,
        onSelectProfile: _selectProfile,
        onAdd: _addProfile,
        onDiscover: _openDiscovery,
        onDelete: _deleteProfile,
        onLanguageChanged: widget.onLanguageChanged,
        themeStyle: widget.themeStyle,
        onThemeChanged: widget.onThemeChanged,
      ),
    ];
    return Scaffold(
      body: SafeArea(child: pages[index]),
      bottomNavigationBar: NavigationBar(
        height: 72, selectedIndex: index, onDestinationSelected: (v) => setState(() => index = v),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.home_outlined), selectedIcon: const Icon(Icons.home_rounded), label: _tr(context, 'Главная', 'Home')),
          NavigationDestination(icon: const Icon(Icons.folder_outlined), selectedIcon: const Icon(Icons.folder_rounded), label: _tr(context, 'Файлы', 'Files')),
          NavigationDestination(icon: const Icon(Icons.photo_outlined), selectedIcon: const Icon(Icons.photo_rounded), label: _tr(context, 'Фото', 'Photos')),
          NavigationDestination(icon: const Icon(Icons.cloud_upload_outlined), selectedIcon: const Icon(Icons.cloud_upload_rounded), label: _tr(context, 'Загрузка', 'Transfers')),
          NavigationDestination(icon: const Icon(Icons.settings_outlined), selectedIcon: const Icon(Icons.settings_rounded), label: _tr(context, 'Настройки', 'Settings')),
        ],
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  final StorageProfile? profile;
  const HomePage({super.key, this.profile});
  @override
  State<HomePage> createState() => _HomePageState();
}
class _HomePageState extends State<HomePage> {
  static const _secure = FlutterSecureStorage();
  StorageCapacity? capacity;
  bool loadingCapacity = false;
  String? capacityError;
  StorageProfile? get profile => widget.profile;

  @override
  void initState() { super.initState(); _refreshCapacity(); }
  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile != widget.profile) _refreshCapacity();
  }
  Future<void> _refreshCapacity() async {
    final p = profile;
    if (p == null) { if (mounted) setState(() { capacity = null; capacityError = null; }); return; }
    setState(() { loadingCapacity = true; capacityError = null; });
    try {
      final key = _credentialKey(p);
      final password = await _secure.read(key: key);
      if (password == null) throw StateError(_tr(context, 'Пароль не сохранён. Удалите профиль и добавьте подключение заново.', 'Password is not saved. Remove this profile and add the connection again.'));
      final result = await CloudStorageService().getCapacity(CloudConnection(
        protocol: CloudProtocol.values.byName(p.protocol.name),
        host: p.host, port: int.tryParse(p.port) ?? p.protocol.defaultPort,
        username: p.username, password: password, path: p.share,
        expectedHostFingerprint: p.hostFingerprint,
      )).timeout(const Duration(seconds: 25));
      if (mounted) setState(() { capacity = result; capacityError = null; });
    } catch (e) {
      if (mounted) setState(() { capacity = null; capacityError = e.toString().replaceFirst('Bad state: ', ''); });
    } finally { if (mounted) setState(() => loadingCapacity = false); }
  }
  String _formatBytes(BuildContext context, int bytes) {
    final units = Localizations.localeOf(context).languageCode == 'en' ? ['B', 'KB', 'MB', 'GB', 'TB', 'PB'] : ['Б', 'КБ', 'МБ', 'ГБ', 'ТБ', 'ПБ'];
    double value = bytes.toDouble(); int unit = 0;
    while (value >= 1024 && unit < units.length - 1) { value /= 1024; unit++; }
    return '${value.toStringAsFixed(unit >= 3 ? 2 : 0)} ${units[unit]}';
  }
  @override
  Widget build(BuildContext context) {
    final connectedProfile = profile;
    return Stack(children: [
      const Positioned(top: -110, right: -100, child: _GlowOrb(color: _purple, size: 260)),
      const Positioned(top: 190, left: -150, child: _GlowOrb(color: _cyan, size: 260)),
      ListView(padding: const EdgeInsets.fromLTRB(20, 14, 20, 26), children: [
        Row(children: [
          const Icon(Icons.menu_rounded, color: Colors.white70, size: 28),
          const Spacer(),
          const Icon(Icons.notifications_none_rounded, color: Colors.white, size: 25),
          const SizedBox(width: 18),
          const Icon(Icons.settings_outlined, color: Colors.white, size: 25),
        ]),
        const SizedBox(height: 12),
        Center(child: Column(children: [
          ShaderMask(shaderCallback: (r) => const LinearGradient(colors: [_cyan, _purple]).createShader(r),
            child: const Icon(Icons.cloud_done_rounded, size: 66, color: Colors.white)),
          const SizedBox(height: 2),
          ShaderMask(shaderCallback: (r) => const LinearGradient(colors: [_cyan, _purple]).createShader(r),
            child: const Text('Home Cloud', style: TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: .5))),
          Text(_tr(context, 'Ваше домашнее облако', 'Your personal cloud'), style: const TextStyle(color: Colors.white70, fontSize: 14)),
        ])),
        const SizedBox(height: 24),
        _NeonPanel(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.storage_rounded, color: _cyan, size: 28),
              const SizedBox(width: 10),
              Text(_tr(context, 'ХРАНИЛИЩЕ', 'STORAGE'), style: const TextStyle(color: _muted, letterSpacing: 1.6, fontWeight: FontWeight.bold)),
              const Spacer(),
              Icon(Icons.circle, size: 10, color: connectedProfile == null ? Colors.orangeAccent : Colors.greenAccent),
              const SizedBox(width: 7),
              Text(connectedProfile == null ? _tr(context, 'Не подключено', 'Not connected') : _tr(context, 'Профиль сохранён', 'Profile saved'), style: TextStyle(color: connectedProfile == null ? Colors.orangeAccent : Colors.greenAccent, fontWeight: FontWeight.w700)),
            ]),
            const SizedBox(height: 18),
            if (connectedProfile == null) ...[
              Text(_tr(context, 'Подключите домашний диск', 'Connect your home drive'), style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(_tr(context, 'Реальная ёмкость, занятое и свободное место появятся после подключения и получения данных от сервера.', 'Actual capacity, used space and free space will appear after connecting to the server.'), style: const TextStyle(color: _muted, height: 1.5)),
              const SizedBox(height: 14),
              _InfoPill(icon: Icons.info_outline, text: _tr(context, 'Планируемый объём не отображается', 'Planned capacity is not displayed')),
            ] else ...[
              Text(connectedProfile.name, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
              const SizedBox(height: 5),
              Text('${connectedProfile.protocol.label}  •  ${connectedProfile.host}:${connectedProfile.port}', style: const TextStyle(color: _muted)),
              const SizedBox(height: 14),
              if (capacity != null) ...[
                Text(_formatBytes(context, capacity!.totalBytes), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: _cyan)),
                Text(_tr(context, 'ФАКТИЧЕСКАЯ ЁМКОСТЬ', 'ACTUAL CAPACITY'), style: const TextStyle(color: _muted, letterSpacing: 1.1, fontSize: 10)),
                const SizedBox(height: 12),
                ClipRRect(borderRadius: BorderRadius.circular(20), child: LinearProgressIndicator(
                  minHeight: 11,
                  value: capacity!.totalBytes == 0 ? 0 : (capacity!.usedBytes / capacity!.totalBytes).clamp(0.0, 1.0),
                  backgroundColor: Colors.white10, valueColor: const AlwaysStoppedAnimation<Color>(_purple),
                )),
                const SizedBox(height: 9),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('${_tr(context, 'Занято', 'Used')}: ${_formatBytes(context, capacity!.usedBytes)}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  Text('${_tr(context, 'Свободно', 'Free')}: ${_formatBytes(context, capacity!.freeBytes)}', style: const TextStyle(color: _cyan, fontSize: 12)),
                ]),
              ] else
                _InfoPill(icon: loadingCapacity ? Icons.sync : Icons.info_outline,
                  text: loadingCapacity ? _tr(context, 'Получаем данные непосредственно с диска…', 'Reading capacity from the drive…') : (capacityError ?? _tr(context, 'Ёмкость пока недоступна', 'Capacity is not available yet'))),
              const SizedBox(height: 12),
              Align(alignment: Alignment.centerRight, child: TextButton.icon(
                onPressed: loadingCapacity ? null : _refreshCapacity,
                icon: const Icon(Icons.refresh_rounded), label: Text(_tr(context, 'Обновить данные', 'Refresh data')),
              )),
            ],
          ]),
        ),
        const SizedBox(height: 24),
        Text(_tr(context, 'БЫСТРЫЙ ДОСТУП', 'QUICK ACCESS'), style: const TextStyle(color: _muted, fontWeight: FontWeight.bold, letterSpacing: 1.5)),
        const SizedBox(height: 13),
        Row(children: [
          Expanded(child: _ActionTile(icon: Icons.folder_open_rounded, title: _tr(context, 'Мои файлы', 'My files'), color: _cyan)),
          SizedBox(width: 12),
          Expanded(child: _ActionTile(icon: Icons.cloud_upload_rounded, title: _tr(context, 'Загрузить', 'Upload'), color: _purple)),
          SizedBox(width: 12),
          Expanded(child: _ActionTile(icon: Icons.backup_rounded, title: _tr(context, 'Резервные копии', 'Backups'), color: Color(0xFF00E6B8))),
        ]),
        const SizedBox(height: 13),
        Row(children: [
          Expanded(child: _ActionTile(icon: Icons.photo_library_outlined, title: _tr(context, 'Фото и видео', 'Photos & videos'), color: _purple)),
          SizedBox(width: 12),
          Expanded(child: _ActionTile(icon: Icons.calendar_month_rounded, title: _tr(context, 'Расписание', 'Schedule'), color: _cyan)),
          SizedBox(width: 12),
          Expanded(child: _ActionTile(icon: Icons.monitor_heart_outlined, title: _tr(context, 'Мониторинг', 'Monitoring'), color: Color(0xFF00E6B8))),
        ]),
        const SizedBox(height: 22),
        _NeonPanel(child: Row(children: [
          const Icon(Icons.shield_outlined, color: Color(0xFF00E6B8), size: 30),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_tr(context, 'Состояние системы', 'System status'), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 3),
            Text(_tr(context, 'Ожидает проверки подключения', 'Waiting for connection check'), style: const TextStyle(color: _muted, fontSize: 12)),
          ])),
          const Icon(Icons.equalizer_rounded, color: _purple, size: 30),
        ])),
      ]),
    ]);
  }
}

class _GlowOrb extends StatelessWidget {
  final Color color; final double size;
  const _GlowOrb({required this.color, required this.size});
  @override
  Widget build(BuildContext context) => IgnorePointer(child: Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [color.withValues(alpha: .16), color.withValues(alpha: 0)]))));
}
class _NeonPanel extends StatelessWidget {
  final Widget child;
  const _NeonPanel({required this.child});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(23),
      gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF0B2438), Color(0xFF071321), Color(0xFF111126)]),
      border: Border.all(color: _cyan.withValues(alpha: .55), width: 1.1),
      boxShadow: [BoxShadow(color: _cyan.withValues(alpha: .08), blurRadius: 22, spreadRadius: 1), BoxShadow(color: _purple.withValues(alpha: .07), blurRadius: 24, offset: const Offset(8, 8))],
    ), child: child,
  );
}
class _InfoPill extends StatelessWidget {
  final IconData icon; final String text;
  const _InfoPill({required this.icon, required this.text});
  @override
  Widget build(BuildContext context) => Container(padding: const EdgeInsets.all(11), decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(13)), child: Row(children: [Icon(icon, color: Colors.orangeAccent, size: 19), const SizedBox(width: 9), Expanded(child: Text(text, style: const TextStyle(color: Colors.white70, fontSize: 12)))]));
}
class _ActionTile extends StatelessWidget {
  final IconData icon; final String title; final Color color;
  const _ActionTile({required this.icon, required this.title, required this.color});
  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 112),
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
    decoration: BoxDecoration(color: const Color(0xFF081827), borderRadius: BorderRadius.circular(17), border: Border.all(color: color.withValues(alpha: .48)), boxShadow: [BoxShadow(color: color.withValues(alpha: .07), blurRadius: 14)]),
    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Icon(icon, size: 29, color: color), const SizedBox(height: 9),
      Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, height: 1.2)),
    ]),
  );
}
class SimplePage extends StatelessWidget {
  final String title; final IconData icon; final String message;
  const SimplePage({super.key, required this.title, required this.icon, required this.message});
  @override
  Widget build(BuildContext context) => Center(child: Padding(padding: const EdgeInsets.all(28), child: _NeonPanel(child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 58, color: _cyan), const SizedBox(height: 18), Text(title, style: const TextStyle(fontSize: 25, fontWeight: FontWeight.bold)), const SizedBox(height: 10), Text(message, textAlign: TextAlign.center, style: const TextStyle(color: _muted, height: 1.5))]))));
}


class FileManagerPage extends StatefulWidget {
  final StorageProfile? profile;
  const FileManagerPage({super.key, required this.profile});
  @override
  State<FileManagerPage> createState() => _FileManagerPageState();
}

class _FileManagerPageState extends State<FileManagerPage> {
  static const _secure = FlutterSecureStorage();
  final _service = CloudStorageService();
  List<RemoteFileEntry> entries = [];
  String currentDirectory = '';
  String searchQuery = '';
  String sortMode = 'name';
  bool sortDescending = false;
  bool showHiddenEntries = false;
  bool loading = false;
  String? error;
  String? downloadingPath;
  int downloadReceived = 0;
  int? downloadTotal;
  bool uploading = false;
  int uploadSent = 0;
  int? uploadTotal;
  int _loadRequestId = 0;
  DisposableCache? _listingCache;
  bool showingCachedListing = false;
  DateTime? cachedListingAt;

  Future<DisposableCache> _getListingCache() async {
    if (_listingCache != null) return _listingCache!;
    final temp = await getTemporaryDirectory();
    final cache = DisposableCache(
      cacheDirectory: Directory('${temp.path}/home_cloud_disposable_cache'),
    );
    await cache.initialize();
    _listingCache = cache;
    return cache;
  }

  String _listingCacheKey(StorageProfile profile, String directory) =>
      // A changed pinned host identity must not reuse snapshots from the old host.
      '${_profileKey(profile)}|host-key:${profile.hostFingerprint}|$directory';

  String _profileKey(StorageProfile p) =>
      '${p.protocol.name}|${p.host}|${p.port}|${p.share}|${p.username}';
  String? _keyOf(StorageProfile? p) => p == null ? null : _profileKey(p);

  @override
  void initState() { super.initState(); _loadDirectory(); }

  @override
  void didUpdateWidget(covariant FileManagerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A changed pinned SFTP host key is a connection identity change even
    // when the visible profile fields stay identical. Invalidate in-flight
    // listings and reload instead of retaining data from the old trust state.
    if (_keyOf(oldWidget.profile) != _keyOf(widget.profile) ||
        oldWidget.profile?.hostFingerprint != widget.profile?.hostFingerprint) {
      currentDirectory = '';
      searchQuery = '';
      entries = [];
      error = null;
      showingCachedListing = false;
      cachedListingAt = null;
      _loadDirectory();
    }
  }

  Future<void> _loadDirectory({String? directory}) async {
    final requestId = ++_loadRequestId;
    final previousDirectory = currentDirectory;
    var loadedCachedSnapshot = false;
    final p = widget.profile;
    if (p == null) {
      if (mounted) setState(() {
        entries = [];
        error = _tr(context, 'Сначала добавьте сетевое подключение в настройках.', 'First add a network connection in Settings.');
        loading = false;
      });
      return;
    }
    final target = RemotePath.normalizeDirectory(directory ?? currentDirectory);
    if (target != currentDirectory) searchQuery = '';
    setState(() { loading = true; error = null; });
    // Show a cached snapshot immediately, but label it as potentially stale.
    try {
      final cache = await _getListingCache();
      final cached = await cache.getListing(_listingCacheKey(p, target));
      if (!mounted || requestId != _loadRequestId) return;
      if (cached != null) {
        loadedCachedSnapshot = true;
        setState(() {
          currentDirectory = target;
          entries = RemoteFileEntry.sortForDisplay(cached.entries);
          showingCachedListing = true;
          cachedListingAt = cached.fetchedAt;
        });
      } else if (target != previousDirectory) {
        setState(() {
          currentDirectory = target;
          entries = [];
          showingCachedListing = false;
          cachedListingAt = null;
        });
      }
    } catch (cacheError) {
      debugPrint('Home Cloud listing cache read failed: $cacheError');
    }
    try {
      final password = await _secure.read(key: _credentialKey(p));
      if (password == null) {
        throw StateError(_tr(context, 'Пароль профиля не найден. Проверьте сохранённое подключение в настройках.', 'Profile password not found. Check the saved connection in Settings.'));
      }
      final result = await _service.listDirectory(
        CloudConnection(
          protocol: CloudProtocol.values.byName(p.protocol.name),
          host: p.host,
          port: int.tryParse(p.port) ?? p.protocol.defaultPort,
          username: p.username,
          password: password,
          path: p.share,
          expectedHostFingerprint: p.hostFingerprint,
        ),
        directory: target,
      ).timeout(const Duration(seconds: 30));
      if (!mounted || requestId != _loadRequestId) return;
      setState(() {
        currentDirectory = target;
        entries = RemoteFileEntry.sortForDisplay(result);
        showingCachedListing = false;
        cachedListingAt = DateTime.now();
        error = null;
      });
      try {
        final cache = await _getListingCache();
        await cache.putListing(_listingCacheKey(p, target), result);
      } catch (cacheError) {
        debugPrint('Home Cloud listing cache write failed: $cacheError');
      }
    } catch (e) {
      if (!mounted || requestId != _loadRequestId) return;
      setState(() {
        error = e.toString().replaceFirst('Bad state: ', '');
        // Only a snapshot loaded for this exact directory may be shown as stale.
        showingCachedListing = loadedCachedSnapshot ||
            (entries.isNotEmpty && previousDirectory == target);
      });
    } finally {
      if (mounted && requestId == _loadRequestId) setState(() => loading = false);
    }
  }



  Future<void> _uploadFile() async {
    final p = widget.profile;
    if (p == null || uploading || downloadingPath != null) return;
    final capabilities = CloudStorageService.capabilitiesFor(
      CloudProtocol.values.byName(p.protocol.name),
    );
    if (!capabilities.safeNewFileUpload) {
      _showUploadMessage(_tr(context,
        'Безопасная загрузка без перезаписи пока не поддерживается этим протоколом.',
        'Safe no-overwrite uploads are not currently supported by this protocol.'));
      return;
    }

    final selected = await FilePicker.pickFile(type: FileType.any);
    if (!mounted || selected == null) return;
    final selectedSize = await selected.length();
    if (selectedSize == null) {
      _showUploadMessage(_tr(context,
        'Не удалось определить размер выбранного файла.',
        'Could not determine the selected file size.'));
      return;
    }
    if (!capabilities.allowsSafeNewFileUploadOf(selectedSize)) {
      _showUploadMessage(_tr(context,
        'Размер файла превышает подтверждённый безопасный предел для этого протокола.',
        'The file exceeds the verified safe upload limit for this protocol.'));
      return;
    }

    setState(() {
      uploading = true;
      uploadSent = 0;
      uploadTotal = selectedSize;
    });

    File? stagedFile;
    String? activeTaskId;
    Future<void> progressWrites = Future<void>.value();
    final queue = _transferQueue;
    try {
      File? localFile = selected.path == null ? null : File(selected.path!);
      if (localFile == null || !await localFile.exists()) {
        final tempDirectory = await getTemporaryDirectory();
        final safeName = selected.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        final staged = File('${tempDirectory.path}/homecloud-upload-${DateTime.now().microsecondsSinceEpoch}-$safeName');
        final bytes = await selected.readAsBytes();
        if (bytes.length != selectedSize) {
          throw StateError('Размер выбранного файла изменился во время чтения.');
        }
        await staged.writeAsBytes(bytes, flush: true);
        stagedFile = staged;
        localFile = staged;
      }
      final password = await _secure.read(key: _credentialKey(p));
      if (password == null) {
        throw StateError(_tr(context,
          'Пароль профиля не найден. Проверьте подключение в настройках.',
          'Profile password not found. Check the connection in Settings.'));
      }
      final connection = CloudConnection(
        protocol: CloudProtocol.values.byName(p.protocol.name),
        host: p.host,
        port: int.tryParse(p.port) ?? p.protocol.defaultPort,
        username: p.username,
        password: password,
        path: p.share,
        expectedHostFingerprint: p.hostFingerprint,
      );

      final category = UploadCategoryClassifier.classify(selected.name);
      final rootEntries = await _service.listDirectory(connection)
          .timeout(const Duration(seconds: 30));
      final folderName = UploadCategoryClassifier.findExistingFolder(
        rootEntries.where((entry) => entry.isDirectory).map((entry) => entry.name).toList(),
        category,
      );
      if (folderName == null) {
        throw StateError(_tr(context,
          'На диске нет подходящей папки «${category.folderNames[0]}». Приложение не будет создавать папки.',
          'The required folder "${category.folderNames[1]}" does not exist. The app will not create folders.'));
      }
      final targetFolder = rootEntries.firstWhere(
        (entry) => entry.isDirectory && entry.name == folderName,
      );
      final targetEntries = await _service.listDirectory(
        connection,
        directory: targetFolder.path,
      ).timeout(const Duration(seconds: 30));
      if (targetEntries.any((entry) =>
          entry.name.toLowerCase() == selected.name.toLowerCase())) {
        throw StateError(_tr(context,
          'В папке уже есть файл с таким именем. Переименуйте файл на телефоне.',
          'A file with this name already exists. Rename the file on your phone.'));
      }

      final taskId = sha256.convert(utf8.encode(
        'upload|${_profileKey(p)}|${targetFolder.path}/${selected.name}|${DateTime.now().microsecondsSinceEpoch}',
      )).toString();
      activeTaskId = taskId;
      await queue.enqueue(TransferTask(
        id: taskId, profileId: _profileKey(p), sourcePath: localFile.path,
        remotePath: '${targetFolder.path}/${selected.name}', fileName: selected.name,
        kind: TransferKind.upload, status: TransferStatus.queued,
        totalBytes: selectedSize, createdAt: DateTime.now(), updatedAt: DateTime.now(),
      ));
      await _transferDispatcher.attach(
        taskId,
        execute: (task, reportProgress) async {
          await _service.uploadNewFile(
            connection,
            localFile: localFile!,
            remoteFileName: selected.name,
            remoteDirectory: targetFolder.path,
            onProgress: (sent, total) {
              progressWrites = progressWrites.then(
                (_) => reportProgress(sent),
              );
              if (!mounted) return;
              setState(() {
                uploadSent = sent;
                uploadTotal = total;
              });
            },
          ).timeout(const Duration(minutes: 31));
          // Flush all measured offsets before the dispatcher completes the task.
          await progressWrites;
        },
      );

      if (!mounted) return;
      _showUploadMessage(_tr(context,
        'Файл «${selected.name}» загружен в «$folderName».',
        'File "${selected.name}" uploaded to "$folderName".'));
      await _loadDirectory();
    } catch (e) {
      if (activeTaskId != null) {
        try { await queue.fail(activeTaskId, e.toString()); } catch (_) {}
      }
      if (!mounted) return;
      _showUploadMessage('${_tr(context, 'Загрузка не выполнена: ', 'Upload failed: ')}${e.toString().replaceFirst('Bad state: ', '')}');
    } finally {
      if (stagedFile != null && await stagedFile.exists()) {
        await stagedFile.delete();
      }
      if (mounted) {
        setState(() {
          uploading = false;
          uploadSent = 0;
          uploadTotal = null;
        });
      }
    }
  }

  void _showUploadMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _downloadEntry(RemoteFileEntry entry) async {
    if (showingCachedListing) {
      _showUploadMessage(_tr(context,
        'Список устарел. Обновите его перед скачиванием.',
        'This listing is stale. Refresh it before downloading.'));
      return;
    }
    final p = widget.profile;
    if (p == null || entry.isDirectory || downloadingPath != null) return;
    final capabilities = CloudStorageService.capabilitiesFor(
      CloudProtocol.values.byName(p.protocol.name),
    );
    setState(() {
      downloadingPath = entry.path;
      downloadReceived = 0;
      downloadTotal = entry.sizeBytes;
    });
    File? temporary;
    String? activeTaskId;
    // Serialize persisted progress writes so completion cannot overtake the
    // final byte-offset update when the app is interrupted.
    Future<void> progressWrites = Future<void>.value();
    final queue = _transferQueue;
    try {
      final password = await _secure.read(key: _credentialKey(p));
      if (password == null) {
        throw StateError(_tr(context, 'Пароль профиля не найден. Проверьте подключение в настройках.', 'Profile password not found. Check the connection in Settings.'));
      }
      if (capabilities.resumableDownload) {
        final supportDirectory = await getApplicationSupportDirectory();
        final resumeDirectory = Directory('${supportDirectory.path}/homecloud-resume');
        await resumeDirectory.create(recursive: true);
        final resumeKey = sha256.convert(utf8.encode(
          '${_profileKey(p)}|${entry.path}',
        )).toString();
        temporary = File('${resumeDirectory.path}/$resumeKey.part');
      } else {
        final tempDirectory = await getTemporaryDirectory();
        temporary = File('${tempDirectory.path}/homecloud-${DateTime.now().microsecondsSinceEpoch}.download');
      }
      final taskId = sha256.convert(utf8.encode(
        'download|${_profileKey(p)}|${entry.path}',
      )).toString();
      activeTaskId = taskId;
      TransferTask? existingTask;
      for (final task in await queue.list()) {
        if (task.id == taskId) { existingTask = task; break; }
      }
      if (existingTask == null) {
        await queue.enqueue(TransferTask(
          id: taskId, profileId: _profileKey(p), sourcePath: entry.path,
          remotePath: entry.path, fileName: entry.name, kind: TransferKind.download,
          status: TransferStatus.queued, totalBytes: entry.sizeBytes ?? 0,
          createdAt: DateTime.now(), updatedAt: DateTime.now(),
        ));
      } else if (existingTask.status == TransferStatus.completed) {
        await queue.remove(taskId);
        await queue.enqueue(TransferTask(
          id: activeTaskId, profileId: _profileKey(p), sourcePath: entry.path,
          remotePath: entry.path, fileName: entry.name, kind: TransferKind.download,
          status: TransferStatus.queued, totalBytes: entry.sizeBytes ?? 0,
          createdAt: DateTime.now(), updatedAt: DateTime.now(),
        ));
      } else if (existingTask.status == TransferStatus.paused || existingTask.status == TransferStatus.failed) {
        await queue.retry(taskId);
      }
      Future<void> executeDownload(
        TransferTask task,
        Future<void> Function(int) reportProgress, {
        TransferControl? control,
      }) async {
        await _service.downloadFile(
          CloudConnection(
            protocol: CloudProtocol.values.byName(p.protocol.name),
            host: p.host,
            port: int.tryParse(p.port) ?? p.protocol.defaultPort,
            username: p.username,
            password: password,
            path: p.share,
            expectedHostFingerprint: p.hostFingerprint,
          ),
          remotePath: entry.path,
          destinationPath: temporary!.path,
          expectedSizeBytes: entry.sizeBytes,
          resumeFilePath: capabilities.resumableDownload ? temporary.path : null,
          onProgress: (received, total) {
            // Persist every measured offset even if this screen is disposed.
            // Transfer execution belongs to the app-scoped dispatcher, not
            // to this widget's visual lifecycle.
            progressWrites = progressWrites.then(
              (_) => reportProgress(received),
            );
            if (!mounted) return;
            setState(() {
              downloadReceived = received;
              downloadTotal = total;
            });
          },
          control: control,
        );
        await progressWrites;
      }

      if (capabilities.resumableDownload) {
        await _transferDispatcher.attachControlled(
          taskId,
          execute: (task, reportProgress, control) =>
              executeDownload(task, reportProgress, control: control),
        );
      } else {
        await _transferDispatcher.attach(
          taskId,
          execute: (task, reportProgress) =>
              executeDownload(task, reportProgress),
        );
      }

      final finishedTasks = (await queue.list())
          .where((item) => item.id == taskId)
          .toList();
      if (finishedTasks.isNotEmpty &&
          finishedTasks.first.status == TransferStatus.paused) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_tr(context,
              'Скачивание приостановлено. Полученные данные сохранены.',
              'Download paused. Received data has been saved.')),
          ));
        }
        return;
      }
      if (!mounted) return;
      final savedUri = await FilePicker.saveFileFromStream(
        fileName: entry.name,
        data: temporary.openRead().map((chunk) => Uint8List.fromList(chunk)),
        mimeType: 'application/octet-stream',
        dialogTitle: _tr(context, 'Сохранить файл на телефон', 'Save file to phone'),
      );
      if (savedUri != null && capabilities.resumableDownload &&
          await temporary.exists()) {
        await temporary.delete();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(savedUri == null
              ? _tr(context, 'Сохранение отменено. Готовая копия сохранена для следующего раза.', 'Save cancelled. The completed copy is kept for next time.')
              : _tr(context, 'Файл «${entry.name}» сохранён на телефон.', 'File “${entry.name}” saved to phone.')),
        ),
      );
    } catch (e) {
      if (activeTaskId != null) {
        try { await queue.fail(activeTaskId, e.toString()); } catch (_) {}
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${_tr(context, 'Не удалось скачать файл: ', 'Download failed: ')}${e.toString().replaceFirst('Bad state: ', '')}')),
      );
    } finally {
      if (temporary != null && await temporary.exists() &&
          !(widget.profile != null &&
              CloudStorageService.capabilitiesFor(
                CloudProtocol.values.byName(widget.profile!.protocol.name),
              ).resumableDownload)) {
        await temporary.delete();
      }
      if (mounted) {
        setState(() {
          downloadingPath = null;
          downloadReceived = 0;
          downloadTotal = null;
        });
      }
    }
  }

  String _formatSize(BuildContext context, int? bytes) {
    if (bytes == null) return _tr(context, 'Размер не указан', 'Size unavailable');
    final units = Localizations.localeOf(context).languageCode == 'en' ? ['B', 'KB', 'MB', 'GB', 'TB'] : ['Б', 'КБ', 'МБ', 'ГБ', 'ТБ'];
    double value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) { value /= 1024; unit++; }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
  }

  String _formatModifiedAt(BuildContext context, DateTime? value) {
    if (value == null) return _tr(context, 'Дата неизвестна', 'Date unavailable');
    final date = value.toLocal();
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    final year = date.year.toString().padLeft(4, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return Localizations.localeOf(context).languageCode == 'en'
        ? '$month/$day/$year $hour:$minute'
        : '$day.$month.$year $hour:$minute';
  }


  void _openFolder(RemoteFileEntry entry) {
    if (showingCachedListing) {
      _showUploadMessage(_tr(context,
        'Список устарел. Обновите его перед переходом в папку.',
        'This listing is stale. Refresh it before opening a folder.'));
      return;
    }
    if (entry.isDirectory) _loadDirectory(directory: entry.path);
  }
  void _goUp() {
    if (currentDirectory.isEmpty) return;
    final parts = currentDirectory.split('/');
    parts.removeLast();
    _loadDirectory(directory: parts.join('/'));
  }

  Widget _buildBreadcrumbs(BuildContext context, AppThemePalette palette) {
    final parts = currentDirectory
        .split('/')
        .where((part) => part.isNotEmpty)
        .toList();
    final crumbs = <Widget>[
      TextButton(
        onPressed: loading || currentDirectory.isEmpty
            ? null
            : () => _loadDirectory(directory: ''),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          minimumSize: const Size(0, 32),
        ),
        child: Text(
          _tr(context, 'Корень', 'Root'),
          style: TextStyle(
            color: parts.isEmpty ? palette.primary : palette.muted,
            fontWeight: parts.isEmpty ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    ];
    var path = '';
    for (var index = 0; index < parts.length; index++) {
      path = path.isEmpty ? parts[index] : '$path/${parts[index]}';
      final target = path;
      crumbs.add(Icon(Icons.chevron_right_rounded,
          size: 17, color: palette.muted));
      crumbs.add(TextButton(
        onPressed: loading || index == parts.length - 1
            ? null
            : () => _loadDirectory(directory: target),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          minimumSize: const Size(0, 32),
        ),
        child: Text(
          parts[index],
          style: TextStyle(
            color: index == parts.length - 1
                ? palette.primary
                : palette.muted,
            fontWeight: index == parts.length - 1
                ? FontWeight.bold
                : FontWeight.normal,
          ),
        ),
      ));
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(mainAxisSize: MainAxisSize.min, children: crumbs),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppThemePalette>()!;
    final p = widget.profile;
    final capabilities = p == null
        ? StorageProtocolCapabilities.unsupported
        : CloudStorageService.capabilitiesFor(
            CloudProtocol.values.byName(p.protocol.name),
          );
    final canUpload = capabilities.safeNewFileUpload;
    final normalizedSearch = searchQuery.trim().toLowerCase();
    final entriesWithVisibility = RemoteFileEntry.filterHidden(
      entries, showHidden: showHiddenEntries,
    );
    final filteredEntries = normalizedSearch.isEmpty
        ? entriesWithVisibility
        : entriesWithVisibility.where(
            (entry) => entry.name.toLowerCase().contains(normalizedSearch),
          );
    final visibleEntries = RemoteFileEntry.sortForFileManager(
      filteredEntries, mode: sortMode, descending: sortDescending,
    );
    final categoryNameIndex = Localizations.localeOf(context).languageCode == 'en' ? 1 : 0;
    final photoFolder = UploadCategoryClassifier.classify('sample.jpg').folderNames[categoryNameIndex];
    final videoFolder = UploadCategoryClassifier.classify('sample.mp4').folderNames[categoryNameIndex];
    final documentFolder = UploadCategoryClassifier.classify('sample.pdf').folderNames[categoryNameIndex];
    return Stack(children: [
      Positioned(top: -100, right: -110, child: _GlowOrb(color: palette.secondary, size: 250)),
      Positioned(bottom: 80, left: -150, child: _GlowOrb(color: palette.primary, size: 250)),
      ListView(padding: const EdgeInsets.fromLTRB(20, 18, 20, 28), children: [
        Row(children: [
          Icon(Icons.folder_special_rounded, color: palette.primary, size: 30),
          const SizedBox(width: 11),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_tr(context, 'Файловый менеджер', 'File manager'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
            Text(_tr(context, 'БЕЗОПАСНЫЙ ДОСТУП К ХРАНИЛИЩУ', 'SECURE STORAGE ACCESS'), style: TextStyle(color: palette.muted, fontSize: 9, letterSpacing: 1.1)),
          ])),
          IconButton(
            tooltip: _tr(context, 'Обновить список', 'Refresh list'),
            onPressed: loading || p == null ? null : () => _loadDirectory(),
            icon: Icon(Icons.refresh_rounded, color: palette.primary),
          ),
        ]),
        const SizedBox(height: 17),
        _NeonPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.storage_rounded, color: palette.primary, size: 25),
            const SizedBox(width: 10),
            Expanded(child: Text(p?.name ?? _tr(context, 'Хранилище не выбрано', 'No storage selected'),
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
            if (loading) SizedBox(width: 18, height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: palette.primary)),
          ]),
          const SizedBox(height: 5),
          Text(p == null ? _tr(context, 'Добавьте сетевое подключение в настройках.', 'Add a network connection in Settings.')
              : '${p.protocol.label}  •  ${p.host}:${p.port}',
            style: TextStyle(color: palette.muted, fontSize: 12)),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.primary.withValues(alpha: .25))),
            child: Row(children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: _tr(context, 'На уровень выше', 'Go up one level'),
                onPressed: loading || currentDirectory.isEmpty ? null : _goUp,
                icon: Icon(Icons.arrow_back_rounded, color: palette.primary, size: 19),
              ),
              const SizedBox(width: 5),
              Icon(Icons.folder_open_rounded, color: palette.primary, size: 18),
              const SizedBox(width: 8),
              Expanded(child: _buildBreadcrumbs(context, palette)),
            ]),
          ),
        ])),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            onChanged: (value) => setState(() => searchQuery = value),
            decoration: InputDecoration(
              hintText: _tr(context, 'Поиск в текущей папке', 'Search this folder'),
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: searchQuery.isEmpty ? null : IconButton(
                tooltip: _tr(context, 'Очистить поиск', 'Clear search'),
                onPressed: () => setState(() => searchQuery = ''),
                icon: const Icon(Icons.close_rounded),
              ),
              filled: true,
              fillColor: Colors.black26,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
            ),
          ),
        ),
        if (showingCachedListing)
          _NeonPanel(child: Row(children: [
            Icon(Icons.history_rounded, color: Colors.orangeAccent),
            const SizedBox(width: 9),
            Expanded(child: Text(
              _tr(context,
                'Показан сохранённый список. Он может не отражать текущее состояние диска.',
                'Showing a cached listing. It may not reflect the current state of the drive.'),
              style: TextStyle(color: Colors.orangeAccent, fontSize: 12))),
            if (cachedListingAt != null)
              Text(
                '${cachedListingAt!.toLocal().hour.toString().padLeft(2, '0')}:${cachedListingAt!.toLocal().minute.toString().padLeft(2, '0')}',
                style: TextStyle(color: palette.muted, fontSize: 11)),
          ])),
        if (error != null && entries.isNotEmpty)
          _NeonPanel(child: Text(
            '${_tr(context, 'Нет связи с сервером: ', 'Server unavailable: ')}$error',
            style: TextStyle(color: Colors.orangeAccent, fontSize: 12))),
        if (error != null && entries.isEmpty)
          _NeonPanel(child: Column(children: [
            Icon(Icons.cloud_off_rounded, color: Colors.orangeAccent, size: 34),
            const SizedBox(height: 9),
            Text(_tr(context, 'Не удалось получить список', 'Could not load directory'), style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 7),
            Text(error!, textAlign: TextAlign.center,
              style: TextStyle(color: palette.muted, fontSize: 12, height: 1.45)),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: loading || p == null ? null : () => _loadDirectory(),
              icon: Icon(Icons.refresh_rounded), label: Text(_tr(context, 'Повторить', 'Retry')),
            ),
          ]))
        else if (loading && entries.isEmpty)
          _NeonPanel(child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(children: [
              CircularProgressIndicator(color: palette.primary),
              const SizedBox(height: 13),
              Text(_tr(context, 'Получаем список файлов…', 'Loading files…'), style: TextStyle(color: palette.muted)),
            ]),
          ))
        else if (entries.isEmpty)
          _NeonPanel(child: Column(children: [
            Icon(Icons.folder_open_rounded, size: 54, color: palette.primary),
            const SizedBox(height: 12),
            Text(p == null ? _tr(context, 'Нет подключённого хранилища', 'No storage connected') : _tr(context, 'Папка пуста', 'Folder is empty'),
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            const SizedBox(height: 7),
            Text(_tr(context, 'Здесь будут отображаться реальные папки и файлы сетевого диска.', 'Real folders and files from your network drive will appear here.'),
              textAlign: TextAlign.center, style: TextStyle(color: palette.muted, fontSize: 12, height: 1.45)),
          ]))
        else
          _NeonPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Builder(builder: (context) {
              final summary = RemoteDirectorySummary.fromEntries(visibleEntries);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(spacing: 12, runSpacing: 4, children: [
                  Text(_tr(context, '${summary.directoryCount} папок', '${summary.directoryCount} folders'),
                    style: TextStyle(color: palette.muted, fontSize: 10)),
                  Text(_tr(context, '${summary.fileCount} файлов', '${summary.fileCount} files'),
                    style: TextStyle(color: palette.muted, fontSize: 10)),
                  Text(_tr(context, 'Известный размер: ${_formatSize(context, summary.knownSizeBytes)}', 'Known size: ${_formatSize(context, summary.knownSizeBytes)}'),
                    style: TextStyle(color: palette.muted, fontSize: 10)),
                  if (summary.filesWithUnknownSize > 0)
                    Text(_tr(context, 'Размер неизвестен: ${summary.filesWithUnknownSize}', 'Unknown size: ${summary.filesWithUnknownSize}'),
                      style: TextStyle(color: palette.muted, fontSize: 10)),
                ]),
              );
            }),
            Row(children: [
              Text(_tr(context, 'СОДЕРЖИМОЕ ПАПКИ', 'FOLDER CONTENTS'), style: TextStyle(color: palette.muted, fontWeight: FontWeight.bold, letterSpacing: 1.1, fontSize: 10)),
              const Spacer(),
              PopupMenuButton<String>(
                tooltip: _tr(context, 'Сортировка', 'Sort'),
                onSelected: (value) => setState(() => sortMode = value),
                icon: Icon(Icons.sort_rounded, color: palette.primary, size: 20),
                itemBuilder: (context) => [
                  PopupMenuItem(value: 'name', child: Row(children: [
                    Expanded(child: Text(_tr(context, 'По имени', 'By name'))),
                    if (sortMode == 'name') Icon(Icons.check_rounded, size: 18, color: palette.primary),
                  ])),
                  PopupMenuItem(value: 'size', child: Row(children: [
                    Expanded(child: Text(_tr(context, 'По размеру', 'By size'))),
                    if (sortMode == 'size') Icon(Icons.check_rounded, size: 18, color: palette.primary),
                  ])),
                  PopupMenuItem(value: 'date', child: Row(children: [
                    Expanded(child: Text(_tr(context, 'По дате изменения', 'By modified date'))),
                    if (sortMode == 'date') Icon(Icons.check_rounded, size: 18, color: palette.primary),
                  ])),
                  PopupMenuItem(value: 'type', child: Row(children: [
                    Expanded(child: Text(_tr(context, 'По типу', 'By type'))),
                    if (sortMode == 'type') Icon(Icons.check_rounded, size: 18, color: palette.primary),
                  ])),
                  PopupMenuItem(value: 'extension', child: Row(children: [
                    Expanded(child: Text(_tr(context, 'По расширению', 'By extension'))),
                    if (sortMode == 'extension') Icon(Icons.check_rounded, size: 18, color: palette.primary),
                  ])),
                ],
              ),
              IconButton(
                tooltip: showHiddenEntries
                    ? _tr(context, 'Скрыть скрытые файлы', 'Hide hidden files')
                    : _tr(context, 'Показать скрытые файлы', 'Show hidden files'),
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(
                  () => showHiddenEntries = !showHiddenEntries,
                ),
                icon: Icon(
                  showHiddenEntries ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                  color: palette.primary,
                  size: 18,
                ),
              ),
              IconButton(
                tooltip: sortDescending
                    ? _tr(context, 'По убыванию', 'Descending')
                    : _tr(context, 'По возрастанию', 'Ascending'),
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => sortDescending = !sortDescending),
                icon: Icon(sortDescending ? Icons.south_rounded : Icons.north_rounded,
                    color: palette.primary, size: 18),
              ),
              Text('${visibleEntries.length} ${_tr(context, 'элементов', 'items')}', style: TextStyle(color: palette.primary, fontSize: 10)),
            ]),
            const SizedBox(height: 8),
            if (visibleEntries.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 22),
                child: Center(child: Text(
                  _tr(context, 'Ничего не найдено в этой папке.', 'No matching items in this folder.'),
                  style: TextStyle(color: palette.muted, fontSize: 12),
                )),
              )
            else
            ...visibleEntries.map((entry) => InkWell(
              onTap: entry.isDirectory ? () => _openFolder(entry) : null,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 5),
                child: Row(children: [
                  Icon(
                    entry.isDirectory ? Icons.folder_rounded : switch (entry.kind) {
                      RemoteFileKind.image => Icons.image_outlined,
                      RemoteFileKind.video => Icons.video_file_outlined,
                      RemoteFileKind.audio => Icons.audio_file_outlined,
                      RemoteFileKind.document => Icons.description_outlined,
                      RemoteFileKind.archive => Icons.folder_zip_outlined,
                      RemoteFileKind.other => Icons.insert_drive_file_outlined,
                    },
                    color: entry.isDirectory ? palette.primary : palette.secondary,
                    size: 25,
                  ),
                  const SizedBox(width: 11),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    const SizedBox(height: 3),
                    Text(
                      entry.isDirectory
                          ? '${_tr(context, 'Папка', 'Folder')}${entry.modifiedAt == null ? '' : '  •  ${_formatModifiedAt(context, entry.modifiedAt)}'}'
                          : '${_formatSize(context, entry.sizeBytes)}  •  ${_formatModifiedAt(context, entry.modifiedAt)}',
                      style: TextStyle(color: palette.muted, fontSize: 10),
                    ),
                  ])),
                  if (entry.isDirectory)
                    Icon(Icons.chevron_right_rounded, color: palette.muted)
                  else
                    IconButton(
                      tooltip: _tr(context, 'Скачать файл на телефон', 'Download to phone'),
                      onPressed: downloadingPath == null ? () => _downloadEntry(entry) : null,
                      icon: downloadingPath == entry.path
                          ? SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2, color: palette.primary))
                          : Icon(Icons.download_rounded, color: palette.primary),
                    ),
                ]),
              ),
            )),
          ])),
        const SizedBox(height: 16),
        if (uploading) ...[
          _NeonPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_tr(context, 'ЗАГРУЗКА НА СЕТЕВОЙ ДИСК', 'UPLOADING TO NETWORK DRIVE'),
              style: TextStyle(color: palette.secondary, fontWeight: FontWeight.bold, fontSize: 10, letterSpacing: 1)),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: uploadTotal != null && uploadTotal! > 0
                  ? (uploadSent / uploadTotal!).clamp(0.0, 1.0) : null,
              color: palette.secondary,
              backgroundColor: Colors.white12,
            ),
            const SizedBox(height: 6),
            Text(uploadTotal == null
                ? '${_tr(context, 'Отправлено', 'Sent')} $uploadSent ${_tr(context, 'байт', 'bytes')}'
                : '$uploadSent / $uploadTotal ${_tr(context, 'байт', 'bytes')}',
              style: TextStyle(color: palette.muted, fontSize: 11)),
          ])),
        ],
        if (downloadingPath != null) ...[
          const SizedBox(height: 8),
          _NeonPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_tr(context, 'СКАЧИВАНИЕ ФАЙЛА', 'DOWNLOADING FILE'), style: TextStyle(color: palette.primary, fontWeight: FontWeight.bold, fontSize: 10, letterSpacing: 1)),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: downloadTotal != null && downloadTotal! > 0
                  ? (downloadReceived / downloadTotal!).clamp(0.0, 1.0)
                  : null,
              color: palette.primary,
              backgroundColor: Colors.white12,
            ),
            const SizedBox(height: 6),
            Text(downloadTotal == null
                ? '${_tr(context, 'Получено', 'Received')} ${downloadReceived} ${_tr(context, 'байт', 'bytes')}'
                : '${downloadReceived} / ${downloadTotal} ${_tr(context, 'байт', 'bytes')}',
              style: TextStyle(color: palette.muted, fontSize: 11)),
          ])),
        ],
        const SizedBox(height: 14),
        _InfoPill(icon: Icons.download_done_rounded,
          text: _tr(context, 'Чтобы скачать файл, нажмите значок стрелки справа от его строки. Сетевые оригиналы не изменяются.', 'To download a file, tap the arrow beside it. Files on the network drive are never modified.')),
        const SizedBox(height: 10),
        InkWell(
          onTap: !canUpload || uploading || downloadingPath != null
              ? null
              : _uploadFile,
          borderRadius: BorderRadius.circular(17),
          child: _FileActionCard(
            icon: canUpload ? Icons.upload_rounded : Icons.lock_outline_rounded,
            label: canUpload
                ? _tr(context, 'Добавить файл', 'Add file')
                : _tr(context, 'Загрузка недоступна', 'Uploads unavailable'),
            tint: canUpload ? palette.secondary : palette.muted,
          ),
        ),
        const SizedBox(height: 10),
        _InfoPill(
          icon: Icons.auto_awesome_rounded,
          text: _tr(
            context,
            canUpload
                ? 'Безопасная загрузка: до ${_formatSize(context, capabilities.maxSafeNewFileUploadBytes)}. Фото → $photoFolder, видео → $videoFolder, документы → $documentFolder. Используются только существующие папки.'
                : 'Безопасная загрузка без перезаписи для этого протокола пока не подтверждена и отключена.',
            canUpload
                ? 'Safe uploads: up to ${_formatSize(context, capabilities.maxSafeNewFileUploadBytes)}. Photos → $photoFolder, videos → $videoFolder, documents → $documentFolder. Existing folders only.'
                : 'Safe no-overwrite uploads are not yet verified for this protocol and are disabled.',
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: palette.surface, borderRadius: BorderRadius.circular(16),
            border: Border.all(color: palette.secondary.withValues(alpha: .35))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.shield_rounded, color: palette.secondary, size: 22),
            SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_tr(context, 'Защита оригиналов', 'Originals protection'), style: TextStyle(fontWeight: FontWeight.bold)),
              SizedBox(height: 4),
              Text(_tr(context, 'Нет удаления, переименования, перемещения или перезаписи существующих файлов.', 'Deleting, renaming, moving or overwriting existing files is disabled.'),
                style: TextStyle(color: palette.muted, fontSize: 11, height: 1.45)),
            ])),
          ]),
        ),
      ]),
    ]);
  }
}

class _FileActionCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color tint;
  const _FileActionCard({required this.icon, required this.label, required this.tint});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 16),
    decoration: BoxDecoration(
      color: const Color(0xFF081827), borderRadius: BorderRadius.circular(17),
      border: Border.all(color: tint.withValues(alpha: .48)),
      boxShadow: [BoxShadow(color: tint.withValues(alpha: .06), blurRadius: 14)],
    ),
    child: Column(children: [
      Icon(icon, color: tint, size: 27),
      const SizedBox(height: 7),
      Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
      const SizedBox(height: 3),
      Text(_tr(context, 'НАЖМИТЕ ДЛЯ ВЫБОРА', 'TAP TO CHOOSE'), style: const TextStyle(color: _muted, fontSize: 8, letterSpacing: .7)),
    ]),
  );
}

class NetworkDiscoveryPage extends StatefulWidget {
  const NetworkDiscoveryPage({super.key});

  @override
  State<NetworkDiscoveryPage> createState() => _NetworkDiscoveryPageState();
}

class _NetworkDiscoveryPageState extends State<NetworkDiscoveryPage> {
  bool scanning = false;
  String? error;
  List<SsdpDiscoveredDevice> devices = const [];
  List<WsDiscoveredDevice> wsDevices = const [];
  List<MdnsDiscoveredService> mdnsServices = const [];

  Future<void> _scan() async {
    if (scanning) return;
    setState(() {
      scanning = true;
      error = null;
      devices = const [];
      wsDevices = const [];
      mdnsServices = const [];
    });
    final results = await Future.wait([
      SsdpDiscovery().discover().then<Object>((value) => value)
          .catchError((Object e) => e),
      WsDiscovery().discover().then<Object>((value) => value)
          .catchError((Object e) => e),
      MdnsDiscovery().discover().then<Object>((value) => value)
          .catchError((Object e) => e),
    ]);
    if (!mounted) return;
    final ssdpResult = results[0];
    final wsResult = results[1];
    final mdnsResult = results[2];
    setState(() {
      if (ssdpResult is List<SsdpDiscoveredDevice>) devices = ssdpResult;
      if (wsResult is List<WsDiscoveredDevice>) wsDevices = wsResult;
      if (mdnsResult is List<MdnsDiscoveredService>) mdnsServices = mdnsResult;
      final errors = <String>[];
      if (ssdpResult is! List<SsdpDiscoveredDevice>) {
        errors.add('UPnP/SSDP: $ssdpResult');
      }
      if (wsResult is! List<WsDiscoveredDevice>) {
        errors.add('WS-Discovery: $wsResult');
      }
      if (mdnsResult is! List<MdnsDiscoveredService>) {
        errors.add('mDNS / Bonjour: $mdnsResult');
      }
      if (errors.isNotEmpty) error = errors.join('\n');
    });
    setState(() => scanning = false);
  }

  Future<void> _addService(MdnsDiscoveredService service) async {
    final reachable = await TcpEndpointProbe.isReachable(
      service.host,
      service.port,
    );
    if (!mounted) return;
    if (!reachable) {
      final continueAnyway = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(_tr(context, 'Устройство не отвечает', 'Device is not responding')),
          content: Text(_tr(
            context,
            'Служба была обнаружена, но порт ${service.port} сейчас не отвечает. Устройство могло отключиться или блокировать проверку. Всё равно открыть настройки подключения?',
            'The service was discovered, but port ${service.port} is not responding now. The device may be offline or blocking the probe. Open connection settings anyway?',
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(_tr(context, 'Отмена', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(_tr(context, 'Продолжить', 'Continue')),
            ),
          ],
        ),
      );
      if (continueAnyway != true || !mounted) return;
    }
    final suggested = service.suggestedProtocolName;
    final protocol = suggested == null ? null : StorageProtocol.values.byName(suggested);
    final profile = await Navigator.push<StorageProfile>(
      context,
      MaterialPageRoute(
        builder: (_) => AddConnectionPage(
          initialHost: service.host,
          initialPort: protocol == null ? null : service.port,
          initialProtocol: protocol,
        ),
      ),
    );
    if (profile != null && mounted) Navigator.pop(context, profile);
  }

  Future<void> _addHost(String host) async {
    final profile = await Navigator.push<StorageProfile>(
      context,
      MaterialPageRoute(
        builder: (_) => AddConnectionPage(initialHost: host),
      ),
    );
    if (profile != null && mounted) Navigator.pop(context, profile);
  }

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).extension<AppThemePalette>()!;
    return Scaffold(
      appBar: AppBar(
        title: Text(_tr(context, 'Поиск устройств', 'Device discovery')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            _tr(
              context,
              'Ищем устройства через UPnP/SSDP, WS-Discovery и mDNS/Bonjour. Найденный адрес и служба — только подсказка для подключения: совместимость файлового протокола проверяется отдельно.',
              'Search using UPnP/SSDP, WS-Discovery and mDNS/Bonjour. A discovered address or service is only a connection hint; file-protocol compatibility is checked separately.',
            ),
            style: TextStyle(color: palette.muted, height: 1.4),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: scanning ? null : _scan,
            icon: scanning
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.wifi_find),
            label: Text(scanning
                ? _tr(context, 'Поиск…', 'Searching…')
                : _tr(context, 'Сканировать локальную сеть', 'Scan local network')),
          ),
          if (error != null) ...[
            const SizedBox(height: 12),
            Text(error!, style: const TextStyle(color: Colors.orangeAccent)),
          ],
          if (!scanning && devices.isEmpty && wsDevices.isEmpty && mdnsServices.isEmpty && error == null) ...[
            const SizedBox(height: 18),
            Text(
              _tr(context, 'Нажмите «Сканировать». Поиск не гарантирует обнаружение всех NAS и компьютеров: часть устройств не поддерживает эти механизмы или блокирует multicast.', 'Tap Scan. Discovery cannot find every NAS or computer; some devices do not support these methods or block multicast.'),
              style: TextStyle(color: palette.muted),
            ),
          ],
          const SizedBox(height: 12),
          if (devices.isNotEmpty) ...[
            Text('UPnP / SSDP', style: TextStyle(color: palette.primary, fontWeight: FontWeight.w700)),
            ...devices.map((device) => Card(
              color: palette.surface,
              child: ListTile(
                leading: Icon(Icons.devices_other, color: palette.primary),
                title: Text(device.displayName),
                subtitle: Text('${device.host} • ${device.serviceType ?? 'UPnP'}'),
                trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                onTap: () => _addHost(device.host),
              ),
            )),
          ],
          if (wsDevices.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('WS-Discovery', style: TextStyle(color: palette.primary, fontWeight: FontWeight.w700)),
            ...wsDevices.map((device) => Card(
              color: palette.surface,
              child: ListTile(
                leading: Icon(Icons.computer, color: palette.primary),
                title: Text(device.displayName ?? 'Сетевое устройство'),
                subtitle: Text('${device.host} • ${device.address.scheme.toUpperCase()}'),
                trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                onTap: () => _addHost(device.host),
              ),
            )),
          ],
          if (mdnsServices.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('mDNS / Bonjour', style: TextStyle(color: palette.primary, fontWeight: FontWeight.w700)),
            ...mdnsServices.map((service) => Card(
              color: palette.surface,
              child: ListTile(
                leading: Icon(Icons.wifi_tethering, color: palette.primary),
                title: Text(service.name),
                subtitle: Text('${service.host}:${service.port} • ${service.description}'),
                trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                onTap: () => _addService(service),
              ),
            )),
          ],
        ],
      ),
    );
  }
}

class SettingsPage extends StatelessWidget {
  final List<StorageProfile> profiles;
  final int selectedProfileIndex;
  final ValueChanged<int> onSelectProfile;
  final VoidCallback onAdd;
  final VoidCallback onDiscover;
  final ValueChanged<int> onDelete;
  final ValueChanged<String> onLanguageChanged;
  final AppThemeStyle themeStyle;
  final ValueChanged<AppThemeStyle> onThemeChanged;
  const SettingsPage({
    super.key,
    required this.profiles,
    required this.selectedProfileIndex,
    required this.onSelectProfile,
    required this.onAdd,
    required this.onDiscover,
    required this.onDelete,
    required this.onLanguageChanged,
    required this.themeStyle,
    required this.onThemeChanged,
  });
  @override
  Widget build(BuildContext context) {
    final language = Localizations.localeOf(context).languageCode;
    final palette = Theme.of(context).extension<AppThemePalette>()!;
    return ListView(padding: const EdgeInsets.all(20), children: [
      const SizedBox(height: 12),
      Text(_tr(context, 'Настройки', 'Settings'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
      const SizedBox(height: 22),
      Text(_tr(context, 'ЯЗЫК ПРИЛОЖЕНИЯ', 'APP LANGUAGE'), style: TextStyle(color: palette.primary, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
      const SizedBox(height: 8),
      DropdownButtonFormField<String>(
        value: language == 'en' ? 'en' : 'ru',
        decoration: InputDecoration(labelText: _tr(context, 'Выберите язык', 'Choose language')),
        items: const [
          DropdownMenuItem(value: 'ru', child: Text('Русский')),
          DropdownMenuItem(value: 'en', child: Text('English')),
        ],
        onChanged: (value) { if (value != null) onLanguageChanged(value); },
      ),
      const SizedBox(height: 22),
      Text(_tr(context, 'ТЕМА ОФОРМЛЕНИЯ', 'APP THEME'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
      const SizedBox(height: 8),
      DropdownButtonFormField<AppThemeStyle>(
        value: themeStyle,
        decoration: InputDecoration(labelText: _tr(context, 'Стиль приложения', 'Application style')),
        items: AppThemeStyle.values.map((style) => DropdownMenuItem(
          value: style,
          child: Text(style.label(language)),
        )).toList(),
        onChanged: (style) {
          if (style != null) onThemeChanged(style);
        },
      ),
      const SizedBox(height: 8),
      Text(themeStyle.description(language), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const SizedBox(height: 22),
      Text(_tr(context, 'СЕТЕВЫЕ ПОДКЛЮЧЕНИЯ', 'NETWORK CONNECTIONS'), style: TextStyle(color: palette.primary, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
      const SizedBox(height: 8),
      Text(_tr(context, 'Добавляйте несколько серверов и выбирайте подходящий протокол.', 'Add multiple servers and choose the connection you need.'), style: TextStyle(color: palette.muted)),
      const SizedBox(height: 14),
      if (profiles.isNotEmpty) ...[
        DropdownButtonFormField<int>(
          value: selectedProfileIndex >= 0 && selectedProfileIndex < profiles.length
              ? selectedProfileIndex
              : 0,
          decoration: InputDecoration(
            labelText: _tr(context, 'Активное хранилище', 'Active storage'),
          ),
          items: profiles.asMap().entries.map((entry) => DropdownMenuItem(
            value: entry.key,
            child: Text(entry.value.name, overflow: TextOverflow.ellipsis),
          )).toList(),
          onChanged: (value) {
            if (value != null) onSelectProfile(value);
          },
        ),
        const SizedBox(height: 10),
      ],
      ...profiles.asMap().entries.map((e) => Card(color: palette.surface, child: ListTile(
        leading: Icon(e.value.protocol.icon, color: palette.primary),
        title: Text(e.value.name),
        subtitle: Text('${e.value.protocol.label} • ${e.value.host}:${e.value.port}'),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (e.key == selectedProfileIndex)
            Icon(Icons.check_circle, color: palette.primary),
          IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => onDelete(e.key)),
        ]),
        onTap: () => onSelectProfile(e.key),
      ))),
      OutlinedButton.icon(
        onPressed: onDiscover,
        icon: const Icon(Icons.wifi_find),
        label: Text(_tr(context, 'Найти устройства в сети', 'Discover devices on network')),
      ),
      const SizedBox(height: 8),
      FilledButton.tonalIcon(onPressed: onAdd, icon: const Icon(Icons.add), label: Text(_tr(context, 'Добавить вручную', 'Add manually'))),
      const SizedBox(height: 20),
      ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.shield_outlined, color: palette.primary), title: Text(_tr(context, 'Безопасность', 'Security')), subtitle: Text(_tr(context, 'Пароли хранятся в защищённом хранилище Android.', 'Passwords are stored in Android secure storage.'))),
      ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.info_outline, color: palette.secondary), title: const Text('Home Cloud'), subtitle: Text('${themeStyle.label(language)} • ${_tr(context, 'предварительная версия', 'preview version')}')),
    ]);
  }
}

class AddConnectionPage extends StatefulWidget {
  final String? initialHost;
  final int? initialPort;
  final StorageProtocol? initialProtocol;
  const AddConnectionPage({super.key, this.initialHost, this.initialPort, this.initialProtocol});
  @override
  State<AddConnectionPage> createState() => _AddConnectionPageState();
}
class _AddConnectionPageState extends State<AddConnectionPage> {
  final formKey = GlobalKey<FormState>();
  late final TextEditingController name;
  final host = TextEditingController();
  final port = TextEditingController(text: '445');
  final share = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();
  final hostFingerprint = TextEditingController();
  StorageProtocol protocol = StorageProtocol.smb;
  bool testing = false;
  @override
  void initState() {
    super.initState();
    name = TextEditingController(text: _tr(context, 'Домашний диск', 'Home drive'));
    host.text = widget.initialHost ?? '';
    if (widget.initialProtocol != null) protocol = widget.initialProtocol!;
    port.text = (widget.initialPort ?? protocol.defaultPort).toString();
  }
  @override
  void dispose() { name.dispose(); host.dispose(); port.dispose(); share.dispose(); username.dispose(); password.dispose(); hostFingerprint.dispose(); super.dispose(); }
  void changeProtocol(StorageProtocol? p) { if (p == null) return; setState(() { protocol = p; port.text = p.defaultPort.toString(); }); }
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_tr(context, 'Новое подключение', 'New connection'))),
    body: Form(key: formKey, child: ListView(padding: const EdgeInsets.all(20), children: [
      Text(_tr(context, 'Протокол', 'Protocol'), style: const TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      DropdownButtonFormField<StorageProtocol>(initialValue: protocol, decoration: InputDecoration(labelText: _tr(context, 'Протокол', 'Protocol')), items: StorageProtocol.values.map((p) => DropdownMenuItem(value: p, child: Row(children: [Icon(p.icon, size: 20), const SizedBox(width: 10), Text(p.label)]))).toList(), onChanged: changeProtocol),
      const SizedBox(height: 14),
      _field(name, _tr(context, 'Название подключения', 'Connection name')), _field(host, _tr(context, 'Адрес сервера / IP', 'Server address / IP'), hint: 'e.g. 192.168.31.1'),
      _field(port, _tr(context, 'Порт', 'Port'), keyboard: TextInputType.number),
      if (protocol == StorageProtocol.smb) _field(share, _tr(context, 'Общая папка / Share', 'Shared folder / Share'), hint: _tr(context, 'Имя SMB-ресурса', 'SMB share name')),
      if (protocol != StorageProtocol.smb) _field(share, _tr(context, 'Путь / каталог', 'Path / directory'), hint: 'e.g. / or /remote.php/webdav'),
      _field(username, _tr(context, 'Имя пользователя', 'Username'), required: false),
      if (protocol == StorageProtocol.sftp) ...[
        const SizedBox(height: 14),
        TextFormField(controller: hostFingerprint, decoration: InputDecoration(labelText: _tr(context, 'SHA256 fingerprint сервера', 'Server SHA256 fingerprint'), hintText: 'SHA256:…'), autocorrect: false, enableSuggestions: false),
        const SizedBox(height: 8),
        Text(_tr(context, 'Сверьте отпечаток ключа SFTP независимо с администратором или самим сервером. Не принимайте неизвестный ключ автоматически.', 'Verify the SFTP host key fingerprint independently with the administrator or server. Never trust an unknown key automatically.'), style: const TextStyle(color: Colors.orangeAccent, height: 1.45)),
      ],
      TextField(controller: password, obscureText: true, decoration: InputDecoration(labelText: _tr(context, 'Пароль (используется для проверки)', 'Password (used for connection test)'))),
      const SizedBox(height: 14),
      OutlinedButton.icon(
        onPressed: testing ? null : () async {
          if (!formKey.currentState!.validate()) return;
          setState(() => testing = true);
          try {
            final files = await CloudStorageService().testAndList(CloudConnection(
              protocol: CloudProtocol.values.byName(protocol.name), host: host.text.trim(),
              port: int.tryParse(port.text.trim()) ?? protocol.defaultPort, username: username.text.trim(),
              password: password.text, path: share.text.trim(), expectedHostFingerprint: hostFingerprint.text.trim(),
            ));
            if (!mounted) return;
            await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
              title: Text(_tr(context, 'Подключение успешно', 'Connection successful')),
              content: SizedBox(width: double.maxFinite, child: files.isEmpty
                ? Text(_tr(context, 'Соединение установлено. Папка пуста.', 'Connected successfully. The folder is empty.'))
                : ListView(shrinkWrap: true, children: files.take(40).map((x) => ListTile(dense: true, leading: const Icon(Icons.insert_drive_file_outlined), title: Text(x))).toList())),
              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_tr(context, 'Закрыть', 'Close')))],
            ));
          } catch (e) {
            if (!mounted) return;
            await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
              title: Text(_tr(context, 'Не удалось подключиться', 'Connection failed')), content: Text(e.toString()),
              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_tr(context, 'Понятно', 'OK')))],
            ));
          } finally { if (mounted) setState(() => testing = false); }
        },
        icon: testing ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.wifi_tethering),
        label: Text(testing ? _tr(context, 'Проверяем соединение…', 'Testing connection…') : _tr(context, 'Проверить подключение и открыть папку', 'Test connection and open folder')),
      ),
      const SizedBox(height: 18),
      FilledButton.icon(onPressed: () async {
        if (!formKey.currentState!.validate()) return;
        final profile = StorageProfile(name: name.text.trim(), host: host.text.trim(), port: port.text.trim(), share: share.text.trim(), username: username.text.trim(), protocol: protocol, hostFingerprint: hostFingerprint.text.trim());
        await const FlutterSecureStorage().write(key: _credentialKey(profile), value: password.text);
        if (!mounted) return;
        Navigator.pop(context, profile);
      }, icon: const Icon(Icons.save_outlined), label: Text(_tr(context, 'Сохранить профиль', 'Save profile'))),
      const SizedBox(height: 12),
      Text(_tr(context, 'Сейчас проверяется соединение и читается список папки. Передача файлов и получение реальной ёмкости диска будут отдельными этапами.', 'The connection and folder listing are tested now. File transfers and actual drive capacity are being added in separate stages.'), style: const TextStyle(color: Colors.orangeAccent, height: 1.5)),
    ])),
  );
  Widget _field(TextEditingController c, String label, {String? hint, TextInputType? keyboard, bool required = true}) => Padding(padding: const EdgeInsets.only(top: 14), child: TextFormField(controller: c, keyboardType: keyboard, decoration: InputDecoration(labelText: label, hintText: hint), validator: required ? (v) => v == null || v.trim().isEmpty ? _tr(context, 'Заполните это поле', 'This field is required') : null : null));
}
