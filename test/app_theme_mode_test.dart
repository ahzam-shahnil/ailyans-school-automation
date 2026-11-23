import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/app.dart';
import 'package:school_automation/core/providers/system_settings_provider.dart';
import 'package:school_automation/widgets/shell/app_top_bar.dart';

void main() {
  testWidgets(
    'AilyansApp wires MaterialApp.themeMode to systemSettingsProvider.config.darkMode',
    (WidgetTester tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const AilyansApp(),
        ),
      );

      // Initial state: darkMode is false -> ThemeMode.light
      MaterialApp app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.light);

      // Toggle dark mode to true
      container.read(systemSettingsProvider.notifier).setDarkMode(true);
      await tester.pump();

      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);

      // Toggle dark mode back to false
      container.read(systemSettingsProvider.notifier).setDarkMode(false);
      await tester.pump();

      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.light);

      // Advance past splash screen timer so no pending timer remains
      await tester.pumpAndSettle(const Duration(milliseconds: 600));
    },
  );

  testWidgets(
    'AppTopBar renders topbar_theme_toggle and toggles darkMode on tap (desktop & mobile)',
    (WidgetTester tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      // Desktop
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(appBar: AppTopBar(mobile: false)),
          ),
        ),
      );
      await tester.pump();

      final toggleFinder = find.byKey(const ValueKey('topbar_theme_toggle'));
      expect(toggleFinder, findsOneWidget);
      expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);
      expect(
        tester.widget<IconButton>(toggleFinder).tooltip,
        'Switch to Dark Mode',
      );

      // Tap toggle
      await tester.tap(toggleFinder);
      await tester.pump();

      expect(container.read(systemSettingsProvider).config.darkMode, isTrue);
      expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
      expect(
        tester.widget<IconButton>(toggleFinder).tooltip,
        'Switch to Light Mode',
      );

      // Tap toggle again
      await tester.tap(toggleFinder);
      await tester.pump();

      expect(container.read(systemSettingsProvider).config.darkMode, isFalse);
      expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);

      // Mobile
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(appBar: AppTopBar(mobile: true)),
          ),
        ),
      );
      await tester.pump();

      expect(toggleFinder, findsOneWidget);
      expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);

      await tester.tap(toggleFinder);
      await tester.pump();

      expect(container.read(systemSettingsProvider).config.darkMode, isTrue);
      expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
    },
  );
}
