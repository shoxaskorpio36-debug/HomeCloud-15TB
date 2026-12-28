import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'cloud_storage_service.dart';

void main() => runApp(const HomeCloudApp());

class HomeCloudApp extends StatelessWidget {
  const HomeCloudApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Home Cloud',
    theme: ThemeData(
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF36C6B3), brightness: Brightness.dark),
      scaffoldBackgroundColor: const Color(0xFF10151D),
      useMaterial3: true,
    ),
    home: const HomeShell(),
  );
}

enum StorageProtocol { smb, webdav, sftp, ftp, ftps }

extension ProtocolInfo on StorageProtocol {
  String get label => switch (this) {
    StorageProtocol.smb => 'SMB 2/3',
    StorageProtocol.webdav => 'WebDAV',
    StorageProtocol.sftp => 'SFTP',
    StorageProtocol.ftp => 'FTP',
    StorageProtocol.ftps => 'FTPS',
  };
  int get defaultPort => switch (this) {
    StorageProtocol.smb => 445,
    StorageProtocol.webdav => 80,
    StorageProtocol.sftp => 22,
    StorageProtocol.ftp => 21,
    StorageProtocol.ftps => 990,
  };
  IconData get icon => switch (this) {
    StorageProtocol.smb => Icons.folder_shared_outlined,
    StorageProtocol.webdav => Icons.language,
    StorageProtocol.sftp => Icons.lock_outline,
    StorageProtocol.ftp => Icons.swap_horiz,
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

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}
class _HomeShellState extends State<HomeShell> {
  int index = 0;
  List<StorageProfile> profiles = [];
  @override
  void initState() { super.initState(); _loadProfiles(); }
  Future<void> _loadProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('storage_profiles');
    if (raw != null) {
      try { profiles = (jsonDecode(raw) as List).map((e) => StorageProfile.fromJson(e)).toList(); } catch (_) {}
      if (mounted) setState(() {});
    }
  }
  Future<void> _saveProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('storage_profiles', jsonEncode(profiles.map((e) => e.toJson()).toList()));
  }
  Future<void> _addProfile() async {
    final profile = await Navigator.push<StorageProfile>(context, MaterialPageRoute(builder: (_) => const AddConnectionPage()));
    if (profile != null) { setState(() => profiles.add(profile)); await _saveProfiles(); }
  }
  @override
  Widget build(BuildContext context) {
    final pages = [
      const HomePage(),
      SimplePage(title: 'Файлы', icon: Icons.folder_open, message: profiles.isEmpty ? 'Сначала добавьте сетевое хранилище в настройках.' : 'Профили подключений сохранены. Доступ к файлам появится после подключения сетевых протоколов.'),
      const SimplePage(title: 'Фото и видео', icon: Icons.photo_library_outlined, message: 'Здесь появятся фотографии и видео из подключённых хранилищ.'),
      const SimplePage(title: 'Загрузка', icon: Icons.cloud_upload_outlined, message: 'Очередь загрузок пока пуста.'),
      SettingsPage(profiles: profiles, onAdd: _addProfile, onDelete: (i) async { setState(() => profiles.removeAt(i)); await _saveProfiles(); }),
    ];
    return Scaffold(
      body: SafeArea(child: pages[index]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: index, onDestinationSelected: (v) => setState(() => index = v),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Главная'),
          NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder), label: 'Файлы'),
          NavigationDestination(icon: Icon(Icons.photo_outlined), selectedIcon: Icon(Icons.photo), label: 'Фото'),
          NavigationDestination(icon: Icon(Icons.cloud_upload_outlined), selectedIcon: Icon(Icons.cloud_upload), label: 'Загрузка'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Настройки'),
        ],
      ),
    );
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(22), children: [
    const SizedBox(height: 18),
    const Text('HOME CLOUD', style: TextStyle(letterSpacing: 3, color: Color(0xFF36C6B3), fontWeight: FontWeight.bold)),
    const SizedBox(height: 8),
    const Text('Ваше домашнее облако', style: TextStyle(fontSize: 27, fontWeight: FontWeight.w700)),
    const SizedBox(height: 24),
    Container(padding: const EdgeInsets.all(20), decoration: BoxDecoration(borderRadius: BorderRadius.circular(22), gradient: const LinearGradient(colors: [Color(0xFF183B43), Color(0xFF1B2635)])),
      child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.cloud_outlined, size: 38, color: Color(0xFF61DCCB)), SizedBox(height: 16),
        Text('15 ТБ', style: TextStyle(fontSize: 34, fontWeight: FontWeight.bold)),
        Text('Планируемый объём хранилища', style: TextStyle(color: Colors.white70)),
        SizedBox(height: 18), Divider(color: Colors.white24),
        Row(children: [Icon(Icons.link_off, color: Color(0xFFFFC46B)), SizedBox(width: 9), Text('Подключение ещё не проверено', style: TextStyle(fontWeight: FontWeight.w600))]),
      ])),
    const SizedBox(height: 20), const Text('Быстрый доступ', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
    const SizedBox(height: 12), const Row(children: [Expanded(child: QuickCard(icon: Icons.folder, label: 'Мои файлы')), SizedBox(width: 12), Expanded(child: QuickCard(icon: Icons.backup_outlined, label: 'Резервная копия'))]),
    const SizedBox(height: 18), const Text('Добавьте сетевое хранилище в настройках, чтобы подготовить подключение.', style: TextStyle(color: Colors.white60, height: 1.5)),
  ]);
}
class QuickCard extends StatelessWidget {
  final IconData icon; final String label;
  const QuickCard({super.key, required this.icon, required this.label});
  @override
  Widget build(BuildContext context) => Container(padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12), decoration: BoxDecoration(color: const Color(0xFF1A222E), borderRadius: BorderRadius.circular(18)), child: Column(children: [Icon(icon, size: 27, color: const Color(0xFF61DCCB)), const SizedBox(height: 9), Text(label, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600))]));
}
class SimplePage extends StatelessWidget {
  final String title; final IconData icon; final String message;
  const SimplePage({super.key, required this.title, required this.icon, required this.message});
  @override
  Widget build(BuildContext context) => Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 58, color: const Color(0xFF61DCCB)), const SizedBox(height: 18), Text(title, style: const TextStyle(fontSize: 25, fontWeight: FontWeight.bold)), const SizedBox(height: 10), Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60, height: 1.5))])));
}

class SettingsPage extends StatelessWidget {
  final List<StorageProfile> profiles; final VoidCallback onAdd; final ValueChanged<int> onDelete;
  const SettingsPage({super.key, required this.profiles, required this.onAdd, required this.onDelete});
  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(22), children: [
    const SizedBox(height: 18), const Text('Настройки', style: TextStyle(fontSize: 27, fontWeight: FontWeight.bold)),
    const SizedBox(height: 22), const Text('Сетевые подключения', style: TextStyle(color: Color(0xFF61DCCB), fontWeight: FontWeight.w700)),
    const SizedBox(height: 8), const Text('Добавляйте несколько серверов и выбирайте подходящий протокол.', style: TextStyle(color: Colors.white60)),
    const SizedBox(height: 14),
    ...profiles.asMap().entries.map((e) => Card(color: const Color(0xFF1A222E), child: ListTile(leading: Icon(e.value.protocol.icon, color: const Color(0xFF61DCCB)), title: Text(e.value.name), subtitle: Text('${e.value.protocol.label} • ${e.value.host}:${e.value.port}'), trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => onDelete(e.key))))),
    OutlinedButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Добавить подключение')),
    const SizedBox(height: 20), const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.shield_outlined), title: Text('Безопасность'), subtitle: Text('Пароли пока не сохраняются; поля авторизации будут подключены к защищённому хранилищу.')),
    const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.info_outline), title: Text('Home Cloud'), subtitle: Text('Менеджер подключений • предварительная версия')),
  ]);
}

class AddConnectionPage extends StatefulWidget {
  const AddConnectionPage({super.key});
  @override
  State<AddConnectionPage> createState() => _AddConnectionPageState();
}
class _AddConnectionPageState extends State<AddConnectionPage> {
  final formKey = GlobalKey<FormState>();
  final name = TextEditingController(text: 'Домашний диск');
  final host = TextEditingController(text: '192.168.31.1');
  final port = TextEditingController(text: '445');
  final share = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();
  final hostFingerprint = TextEditingController();
  StorageProtocol protocol = StorageProtocol.smb;
  bool testing = false;
  @override
  void dispose() { name.dispose(); host.dispose(); port.dispose(); share.dispose(); username.dispose(); password.dispose(); hostFingerprint.dispose(); super.dispose(); }
  void changeProtocol(StorageProtocol? p) { if (p == null) return; setState(() { protocol = p; port.text = p.defaultPort.toString(); }); }
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Новое подключение')),
    body: Form(key: formKey, child: ListView(padding: const EdgeInsets.all(20), children: [
      const Text('Протокол', style: TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      DropdownButtonFormField<StorageProtocol>(value: protocol, decoration: const InputDecoration(border: OutlineInputBorder()), items: StorageProtocol.values.map((p) => DropdownMenuItem(value: p, child: Row(children: [Icon(p.icon, size: 20), const SizedBox(width: 10), Text(p.label)]))).toList(), onChanged: changeProtocol),
      const SizedBox(height: 14),
      _field(name, 'Название подключения'), _field(host, 'Адрес сервера / IP', hint: 'Например, 192.168.31.1'),
      _field(port, 'Порт', keyboard: TextInputType.number),
      if (protocol == StorageProtocol.smb) _field(share, 'Общая папка / Share', hint: 'Имя SMB-ресурса'),
      if (protocol != StorageProtocol.smb) _field(share, 'Путь / каталог', hint: 'Например, / или /remote.php/webdav'),
      _field(username, 'Имя пользователя', required: false),
      if (protocol == StorageProtocol.sftp) ...[
        const SizedBox(height: 14),
        TextFormField(controller: hostFingerprint, decoration: const InputDecoration(labelText: 'SHA256 fingerprint сервера', hintText: 'SHA256:…', border: OutlineInputBorder()), autocorrect: false, enableSuggestions: false),
        const SizedBox(height: 8),
        const Text('Защита SFTP: при первом подключении приложение покажет отпечаток ключа и отклонит соединение. Сверьте его с отпечатком, полученным независимо от администратора или самого сервера. Только после проверки вставьте SHA256 fingerprint сюда. При изменении ключа соединение будет заблокировано.', style: TextStyle(color: Colors.orangeAccent, height: 1.45)),
      ],
      TextField(controller: password, obscureText: true, decoration: const InputDecoration(labelText: 'Пароль (используется для проверки)', border: OutlineInputBorder())),
      const SizedBox(height: 14),
      OutlinedButton.icon(
        onPressed: testing ? null : () async {
          if (!formKey.currentState!.validate()) return;
          setState(() => testing = true);
          try {
            final files = await CloudStorageService().testAndList(CloudConnection(
              protocol: CloudProtocol.values.byName(protocol.name),
              host: host.text.trim(),
              port: int.tryParse(port.text.trim()) ?? protocol.defaultPort,
              username: username.text.trim(),
              password: password.text,
              path: share.text.trim(),
              expectedHostFingerprint: hostFingerprint.text.trim(),
            ));
            if (!mounted) return;
            await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
              title: const Text('Подключение успешно'),
              content: SizedBox(width: double.maxFinite, child: files.isEmpty
                ? const Text('Соединение установлено. Папка пуста.')
                : ListView(shrinkWrap: true, children: files.take(40).map((x) => ListTile(dense: true, leading: const Icon(Icons.insert_drive_file_outlined), title: Text(x))).toList())),
              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
            ));
          } catch (e) {
            if (!mounted) return;
            await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
              title: const Text('Не удалось подключиться'),
              content: Text(e.toString()),
              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Понятно'))],
            ));
          } finally {
            if (mounted) setState(() => testing = false);
          }
        },
        icon: testing ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.wifi_tethering),
        label: Text(testing ? 'Проверяем соединение…' : 'Проверить подключение и открыть папку'),
      ),
      const SizedBox(height: 18),
      FilledButton.icon(onPressed: () {
        if (!formKey.currentState!.validate()) return;
        Navigator.pop(context, StorageProfile(name: name.text.trim(), host: host.text.trim(), port: port.text.trim(), share: share.text.trim(), username: username.text.trim(), protocol: protocol, hostFingerprint: hostFingerprint.text.trim()));
      }, icon: const Icon(Icons.save_outlined), label: const Text('Сохранить профиль')),
      const SizedBox(height: 12),
      const Text('На этом этапе сохраняются параметры подключения. Кнопка проверки выполняет реальное подключение и чтение списка папки. Передача файлов и постоянный файловый менеджер будут следующим этапом.', style: TextStyle(color: Colors.orangeAccent, height: 1.5)),
    ])),
  );
  Widget _field(TextEditingController c, String label, {String? hint, TextInputType? keyboard, bool required = true}) => Padding(padding: const EdgeInsets.only(top: 14), child: TextFormField(controller: c, keyboardType: keyboard, decoration: InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder()), validator: required ? (v) => v == null || v.trim().isEmpty ? 'Заполните это поле' : null : null));
}
