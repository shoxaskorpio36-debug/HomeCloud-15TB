import 'package:flutter/material.dart';

void main() => runApp(const HomeCloudApp());

class HomeCloudApp extends StatelessWidget {
  const HomeCloudApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'HomeCloud 15TB',
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF36C6B3),
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: const Color(0xFF10151D),
        useMaterial3: true,
      ),
      home: const HomeShell(),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int index = 0;
  final pages = const [
    HomePage(),
    SimplePage(title: 'Файлы', icon: Icons.folder_open, message: 'Подключите хранилище, чтобы увидеть файлы и папки.'),
    SimplePage(title: 'Фото и видео', icon: Icons.photo_library_outlined, message: 'Здесь появятся ваши фотографии и видео.'),
    SimplePage(title: 'Загрузка', icon: Icons.cloud_upload_outlined, message: 'Очередь загрузок пока пуста.'),
    SettingsPage(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(child: pages[index]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (value) => setState(() => index = value),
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
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(22),
      children: [
        const SizedBox(height: 18),
        const Text('HOME CLOUD', style: TextStyle(letterSpacing: 3, color: Color(0xFF36C6B3), fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        const Text('Ваше домашнее облако', style: TextStyle(fontSize: 27, fontWeight: FontWeight.w700)),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            gradient: const LinearGradient(colors: [Color(0xFF183B43), Color(0xFF1B2635)]),
          ),
          child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.cloud_outlined, size: 38, color: Color(0xFF61DCCB)),
            SizedBox(height: 16),
            Text('15 ТБ', style: TextStyle(fontSize: 34, fontWeight: FontWeight.bold)),
            Text('Планируемый объём хранилища', style: TextStyle(color: Colors.white70)),
            SizedBox(height: 18),
            Divider(color: Colors.white24),
            Row(children: [
              Icon(Icons.link_off, color: Color(0xFFFFC46B)),
              SizedBox(width: 9),
              Text('Хранилище не подключено', style: TextStyle(fontWeight: FontWeight.w600)),
            ]),
          ]),
        ),
        const SizedBox(height: 20),
        const Text('Быстрый доступ', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        const Row(children: [
          Expanded(child: QuickCard(icon: Icons.folder, label: 'Мои файлы')),
          SizedBox(width: 12),
          Expanded(child: QuickCard(icon: Icons.backup_outlined, label: 'Резервная копия')),
        ]),
        const SizedBox(height: 18),
        const Text('Сначала настроим подключение к вашему домашнему серверу.', style: TextStyle(color: Colors.white60, height: 1.5)),
      ],
    );
  }
}

class QuickCard extends StatelessWidget {
  final IconData icon;
  final String label;
  const QuickCard({super.key, required this.icon, required this.label});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
    decoration: BoxDecoration(color: const Color(0xFF1A222E), borderRadius: BorderRadius.circular(18)),
    child: Column(children: [
      Icon(icon, size: 27, color: const Color(0xFF61DCCB)),
      const SizedBox(height: 9),
      Text(label, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
    ]),
  );
}

class SimplePage extends StatelessWidget {
  final String title;
  final IconData icon;
  final String message;
  const SimplePage({super.key, required this.title, required this.icon, required this.message});

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 58, color: const Color(0xFF61DCCB)),
        const SizedBox(height: 18),
        Text(title, style: const TextStyle(fontSize: 25, fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60, height: 1.5)),
      ]),
    ),
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(22),
    children: [
      const SizedBox(height: 18),
      const Text('Настройки', style: TextStyle(fontSize: 27, fontWeight: FontWeight.bold)),
      const SizedBox(height: 22),
      const Text('Подключение к серверу', style: TextStyle(color: Color(0xFF61DCCB), fontWeight: FontWeight.w700)),
      const SizedBox(height: 10),
      const TextField(decoration: InputDecoration(labelText: 'Адрес сервера', hintText: 'Например, http://192.168.1.1', border: OutlineInputBorder())),
      const SizedBox(height: 14),
      const TextField(obscureText: true, decoration: InputDecoration(labelText: 'Пароль', border: OutlineInputBorder())),
      const SizedBox(height: 16),
      const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.shield_outlined), title: Text('Защищённое подключение'), subtitle: Text('Будет настроено на следующем этапе')),
      const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.info_outline), title: Text('HomeCloud 15TB'), subtitle: Text('Предварительная версия 0.1')),
    ],
  );
}
