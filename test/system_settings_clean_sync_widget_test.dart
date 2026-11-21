import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/system_settings_provider.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/screens/system/system_settings_screen.dart';
import 'package:school_automation/widgets/shell/app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;

  const testMetadata = ShellMetadata(
    branchName: 'Test Academy',
    branchAddress: 'Test Address',
    branchPhone: '03001234567',
    branchPrincipal: 'Principal Test',
    sessionYear: '2024-2025',
    studentCount: 10,
    classCount: 5,
    staffCount: 3,
    pendingVouchers: 0,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({'active_tenant_id': 'test_school'});
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        singleInstance: false,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );
    await SchemaMigrations.migrate(db);
    await DatabaseSeeder.seedIfEmpty(db);

    EditableText.debugDeterministicCursor = true;
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    BuildConfig.resetForTesting();
    EditableText.debugDeterministicCursor = false;
    DatabaseService.instance.setDatabase(null);
    await db.close();
  });

  Widget buildTestScreen({
    int userLevel = 1,
    SystemSettingsNotifier? notifier,
  }) {
    final router = GoRouter(
      initialLocation: '/system/settings',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/system/settings',
              builder: (context, state) => const SystemSettingsScreen(),
            ),
            GoRoute(
              path: '/dashboard',
              builder: (context, state) =>
                  const Scaffold(body: Text('Dashboard Stub')),
            ),
          ],
        ),
      ],
    );

    return ProviderScope(
      overrides: [
        if (notifier != null)
          systemSettingsProvider.overrideWith((ref) => notifier),
        sessionProvider.overrideWith((ref) {
          final session = SessionNotifier();
          session.setSession(
            User(
              id: 1,
              name: 'Admin User',
              password: 'wr',
              userLevel: userLevel,
            ),
            [1, 2, 3, 4, 14, 22, 27],
          );
          return session;
        }),
        shellMetadataProvider.overrideWith((ref) => testMetadata),
      ],
      child: MaterialApp.router(routerConfig: router),
    );
  }

  group('Clean Build Cloud Sync UI (!isAilyansEdition)', () {
    testWidgets(
      'Clean build renders read-only Cloud Sync card with Tenant ID, Sync Now, and NO URL/key fields at 1366x768',
      (tester) async {
        BuildConfig.isAilyansEditionOverride = false;
        BuildConfig.centralSupabaseUrlOverride = 'https://central.supabase.co';
        BuildConfig.centralSupabaseAnonKeyOverride = 'central-anon-key';

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1366, 768);

        final notifier = SystemSettingsNotifier();
        await tester.runAsync(() async {
          await notifier.loadInitialData();
        });
        notifier.setActiveTab(5); // Cloud Sync

        await tester.pumpWidget(
          buildTestScreen(userLevel: 1, notifier: notifier),
        );
        await tester.pumpAndSettle();

        // 1. Verify zero exceptions/overflows
        expect(tester.takeException(), isNull);

        // 2. Verify clean cloud sync content is present
        expect(find.text('CLOUD SYNCHRONIZATION'), findsOneWidget);
        expect(find.text('School Tenant ID'), findsOneWidget);
        expect(find.text('Device Node Block'), findsOneWidget);
        expect(find.text('Pending changes'), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Sync Now'), findsOneWidget);

        // 3. Verify operator URL/key credentials fields are ABSENT
        expect(find.text('SUPABASE CLOUD ENDPOINT'), findsNothing);
        expect(find.text('Supabase URL'), findsNothing);
        expect(find.text('Supabase Anon Key'), findsNothing);
        // Only the AppShell global search bar exists; no cloud settings TextFields exist
        expect(find.byType(TextField), findsOneWidget);

        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
      },
    );

    testWidgets(
      'Clean build renders without layout overflow at 360x800 (mobile portrait)',
      (tester) async {
        BuildConfig.isAilyansEditionOverride = false;
        BuildConfig.centralSupabaseUrlOverride = 'https://central.supabase.co';
        BuildConfig.centralSupabaseAnonKeyOverride = 'central-anon-key';

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(360, 800);

        final notifier = SystemSettingsNotifier();
        await tester.runAsync(() async {
          await notifier.loadInitialData();
        });
        notifier.setActiveTab(5); // Cloud Sync

        await tester.pumpWidget(
          buildTestScreen(userLevel: 1, notifier: notifier),
        );
        await tester.pumpAndSettle();

        // 1. Verify zero exceptions/overflows
        expect(tester.takeException(), isNull);

        // 2. Verify clean cloud sync content is present
        expect(find.text('CLOUD SYNCHRONIZATION'), findsOneWidget);
        expect(find.text('School Tenant ID'), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Sync Now'), findsOneWidget);

        // 3. Verify operator URL/key fields are absent
        expect(find.text('SUPABASE CLOUD ENDPOINT'), findsNothing);
        expect(find.text('Supabase URL'), findsNothing);
        expect(find.text('Supabase Anon Key'), findsNothing);

        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
      },
    );

    testWidgets(
      'Ailyans edition build (isAilyansEdition) retains full editor with URL and Anon Key',
      (tester) async {
        BuildConfig.isAilyansEditionOverride = true;

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1366, 768);

        final notifier = SystemSettingsNotifier();
        await tester.runAsync(() async {
          await notifier.loadInitialData();
        });
        notifier.setActiveTab(5); // Cloud Sync

        await tester.pumpWidget(
          buildTestScreen(userLevel: 1, notifier: notifier),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);

        // Verify full editor fields are present
        expect(find.text('SUPABASE CLOUD ENDPOINT'), findsOneWidget);
        expect(find.text('Supabase URL'), findsOneWidget);
        expect(find.text('Supabase Anon Key'), findsOneWidget);
        expect(find.byType(TextField), findsNWidgets(3));
        expect(find.widgetWithText(FilledButton, 'Sync Now'), findsOneWidget);

        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
      },
    );
  });
}
