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
}
