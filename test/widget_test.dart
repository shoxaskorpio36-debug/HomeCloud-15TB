import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:homecloud15tb/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Home Cloud starts and shows the main navigation', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const HomeCloudApp());
    await tester.pumpAndSettle();

    expect(find.text('Главная'), findsOneWidget);
    expect(find.text('Файлы'), findsOneWidget);
    expect(find.text('Фото'), findsOneWidget);
  });
  group('active storage selection', () {
    test('restores a valid saved index and clamps stale indexes', () {
      expect(StorageProfileSelection.restoreIndex(savedIndex: 1, profileCount: 3), 1);
      expect(StorageProfileSelection.restoreIndex(savedIndex: 8, profileCount: 3), 2);
      expect(StorageProfileSelection.restoreIndex(savedIndex: -4, profileCount: 3), 0);
      expect(StorageProfileSelection.restoreIndex(savedIndex: 0, profileCount: 0), -1);
    });

    test('keeps the selected profile when an earlier profile is deleted', () {
      expect(StorageProfileSelection.afterDeletion(
        selectedIndex: 2, deletedIndex: 0, remainingCount: 2,
      ), 1);
    });

    test('selects the next available profile when active one is deleted', () {
      expect(StorageProfileSelection.afterDeletion(
        selectedIndex: 1, deletedIndex: 1, remainingCount: 2,
      ), 1);
    });

    test('selects the previous last profile when deleting the final active profile', () {
      expect(StorageProfileSelection.afterDeletion(
        selectedIndex: 2, deletedIndex: 2, remainingCount: 2,
      ), 1);
    });

    test('clears selection when the last profile is deleted', () {
      expect(StorageProfileSelection.afterDeletion(
        selectedIndex: 0, deletedIndex: 0, remainingCount: 0,
      ), -1);
    });
  });

}
