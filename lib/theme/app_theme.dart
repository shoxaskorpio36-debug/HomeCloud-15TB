import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppThemeStyle { darkTech, midnight, graphite }

extension AppThemeStyleInfo on AppThemeStyle {
  String get storageValue => name;

  String label(String languageCode) => switch (this) {
    AppThemeStyle.darkTech => 'Dark Tech',
    AppThemeStyle.midnight => languageCode == 'en' ? 'Midnight Violet' : 'Полночь',
    AppThemeStyle.graphite => languageCode == 'en' ? 'Graphite' : 'Графит',
  };

  String description(String languageCode) => switch (this) {
    AppThemeStyle.darkTech => languageCode == 'en'
        ? 'Deep navy with cyan and violet accents'
        : 'Тёмно-синий фон, бирюзовые и фиолетовые акценты',
    AppThemeStyle.midnight => languageCode == 'en'
        ? 'Deep purple surfaces with lavender accents'
        : 'Глубокие фиолетовые поверхности и лавандовые акценты',
    AppThemeStyle.graphite => languageCode == 'en'
        ? 'Neutral graphite with cool blue accents'
        : 'Нейтральный графит с холодными голубыми акцентами',
  };
}

/// Semantic app colors for widgets that need to follow the selected visual style.
/// Prefer this over hard-coded color constants when migrating legacy screens.
@immutable
class AppThemePalette extends ThemeExtension<AppThemePalette> {
  const AppThemePalette({
    required this.background,
    required this.surface,
    required this.primary,
    required this.secondary,
    required this.outline,
    required this.muted,
  });

  final Color background;
  final Color surface;
  final Color primary;
  final Color secondary;
  final Color outline;
  final Color muted;

  @override
  AppThemePalette copyWith({Color? background, Color? surface, Color? primary,
    Color? secondary, Color? outline, Color? muted}) => AppThemePalette(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      primary: primary ?? this.primary,
      secondary: secondary ?? this.secondary,
      outline: outline ?? this.outline,
      muted: muted ?? this.muted,
    );

  @override
  AppThemePalette lerp(ThemeExtension<AppThemePalette>? other, double t) {
    if (other is! AppThemePalette) return this;
    return AppThemePalette(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      secondary: Color.lerp(secondary, other.secondary, t)!,
      outline: Color.lerp(outline, other.outline, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
    );
  }
}

class AppThemeCatalog {
  static const defaultStyle = AppThemeStyle.darkTech;
  static const storageKey = 'home_cloud_theme_v1';

  static ThemeData theme(AppThemeStyle style) {
    final (background, surface, primary, secondary, outline, muted) = switch (style) {
      AppThemeStyle.darkTech => (
        const Color(0xFF030912),
        const Color(0xFF071727),
        const Color(0xFF00D9F5),
        const Color(0xFFB44BFF),
        const Color(0xFF17445A),
        const Color(0xFF9CB3C8),
      ),
      AppThemeStyle.midnight => (
        const Color(0xFF100B1C),
        const Color(0xFF1B1230),
        const Color(0xFFC69BFF),
        const Color(0xFF6DDAFF),
        const Color(0xFF493568),
        const Color(0xFFC0B2D8),
      ),
      AppThemeStyle.graphite => (
        const Color(0xFF111418),
        const Color(0xFF20262D),
        const Color(0xFF79B8FF),
        const Color(0xFF75D6C2),
        const Color(0xFF3B4855),
        const Color(0xFFADB9C6),
      ),
    };
    final palette = AppThemePalette(
      background: background, surface: surface, primary: primary,
      secondary: secondary, outline: outline, muted: muted,
    );
    final scheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.dark,
      primary: primary,
      secondary: secondary,
      surface: surface,
    );
    return ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      scaffoldBackgroundColor: background,
      colorScheme: scheme,
      extensions: <ThemeExtension<dynamic>>[palette],
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: primary.withValues(alpha: .16),
        labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
          color: states.contains(WidgetState.selected) ? primary : muted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        )),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: outline),
        ),
      ),
    );
  }
}

class ThemeSettingsStore {
  Future<AppThemeStyle> load() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(AppThemeCatalog.storageKey);
    for (final style in AppThemeStyle.values) {
      if (style.storageValue == value) return style;
    }
    return AppThemeCatalog.defaultStyle;
  }

  Future<void> save(AppThemeStyle style) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      AppThemeCatalog.storageKey,
      style.storageValue,
    );
    if (!saved) throw StateError('Не удалось сохранить тему приложения.');
  }
}
