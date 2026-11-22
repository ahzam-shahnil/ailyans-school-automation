import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/app.dart';
import 'package:school_automation/core/providers/system_settings_provider.dart';

void main() {
  testWidgets('AilyansApp wires MaterialApp.themeMode to systemSettingsProvider.config.darkMode', (
    WidgetTester tester,
  ) async {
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
  });
}
