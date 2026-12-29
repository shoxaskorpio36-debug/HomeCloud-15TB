import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('theme selection persists and restores', () async {
    final store = ThemeSettingsStore();
    await store.save(AppThemeStyle.midnight);
    expect(await store.load(), AppThemeStyle.midnight);
  });

  test('missing or unknown theme safely falls back to Dark Tech', () async {
    final store = ThemeSettingsStore();
    expect(await store.load(), AppThemeStyle.darkTech);

    SharedPreferences.setMockInitialValues({
      AppThemeCatalog.storageKey: 'not-a-real-theme',
    });
    expect(await store.load(), AppThemeStyle.darkTech);
  });

  test('every selectable theme provides a complete dark Material theme', () {
    for (final style in AppThemeStyle.values) {
      final theme = AppThemeCatalog.theme(style);
      expect(theme.brightness, Brightness.dark);
      expect(theme.colorScheme.primary, isNotNull);
      expect(theme.scaffoldBackgroundColor, isNotNull);
      expect(theme.navigationBarTheme.backgroundColor, isNotNull);
    }
  });

  test('semantic palette follows every selectable theme', () {
    final palettes = AppThemeStyle.values.map((style) =>
      AppThemeCatalog.theme(style).extension<AppThemePalette>()).toList();
    expect(palettes, everyElement(isNotNull));
    expect(palettes.map((p) => p!.background).toSet().length, 3);
    expect(palettes.map((p) => p!.primary).toSet().length, 3);
    expect(palettes.map((p) => p!.muted).toSet().length, 3);
    for (final palette in palettes.cast<AppThemePalette>()) {
      expect(palette.surface, isNot(palette.background));
      expect(palette.outline, isNot(palette.surface));
    }
  });

  test('semantic palette supports copy and interpolation', () {
    final first = AppThemeCatalog.theme(AppThemeStyle.darkTech).extension<AppThemePalette>()!;
    final second = AppThemeCatalog.theme(AppThemeStyle.midnight).extension<AppThemePalette>()!;
    expect(first.copyWith(primary: Colors.amber).primary, Colors.amber);
    final atStart = first.lerp(second, 0);
    final atEnd = first.lerp(second, 1);
    expect(atStart.background, first.background);
    expect(atStart.surface, first.surface);
    expect(atStart.primary, first.primary);
    expect(atStart.secondary, first.secondary);
    expect(atStart.outline, first.outline);
    expect(atStart.muted, first.muted);
    expect(atEnd.background, second.background);
    expect(atEnd.surface, second.surface);
    expect(atEnd.primary, second.primary);
    expect(atEnd.secondary, second.secondary);
    expect(atEnd.outline, second.outline);
    expect(atEnd.muted, second.muted);
  });
}
