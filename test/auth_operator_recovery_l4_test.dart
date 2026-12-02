import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/repositories/auth_repository.dart';
import 'package:school_automation/screens/login/login_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ThrowingAuthRepository implements AuthRepository {
  @override
  Future<List<String>> getAllUsernames() async =>
      throw StateError('DB read error');

  @override
  Future<User?> authenticate(String username, String password) async => null;

  @override
  Future<bool> changePassword(int userId, String newPassword) async => false;

  @override
  Future<String?> getRememberedUsername() async => null;

  @override
  Future<List<int>> getUserAllowedObjectIds(int userId) async => const [];

  @override
  Future<void> setRememberedUsername(String? username) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('Phase L-4 Commit 1 — Ailyans DB Operator Recovery & Auth', () {
    late Directory tempDocs;

    setUp(() async {
      await DatabaseService.instance.close();
      DatabaseService.instance.setDatabase(null);
      DatabaseService.instance.bundledSeedLoaderOverride = null;
      tempDocs = await Directory.systemTemp.createTemp('l4_auth_recovery_');
      DatabaseService.instance.documentsPathOverride = tempDocs.path;
      BuildConfig.resetForTesting();
      SharedPreferences.setMockInitialValues({});
    });

    tearDown(() async {
      await DatabaseService.instance.close();
      DatabaseService.instance.setDatabase(null);
      DatabaseService.instance.documentsPathOverride = null;
      DatabaseService.instance.bundledSeedLoaderOverride = null;
      BuildConfig.resetForTesting();
      if (await tempDocs.exists()) {
        await tempDocs.delete(recursive: true);
      }
    });

    test('unseeded renamed Ailyans DB closes handle, removes WAL/SHM, and '
        'recovers operators, school_id, and default_session_yr', () async {
      BuildConfig.isAilyansEditionOverride = true;
      final seedFile = File(p.join('assets', 'db', 'seed_school_database.db'));
      final seedBytes = await seedFile.readAsBytes();
      DatabaseService.instance.bundledSeedLoaderOverride = () async =>
          seedBytes;

      final byteWaveDir = Directory(p.join(tempDocs.path, 'ByteWave'));
      await byteWaveDir.create(recursive: true);
      final legacyDefaultPath = p.join(byteWaveDir.path, 'school_default.db');

      // Create an unseeded migrated school_default.db (Users=0, Class=0, Stu_Reg=0, VoucharMas=0).
      final emptyDb = await databaseFactoryFfi.openDatabase(legacyDefaultPath);
      await SchemaMigrations.migrate(emptyDb);
      await emptyDb.close();
      // Create stale WAL/SHM sidecars next to legacyDefaultPath.
      await File('$legacyDefaultPath-wal').writeAsString('stale wal');
      await File('$legacyDefaultPath-shm').writeAsString('stale shm');

      final db = await DatabaseService.instance.database;
      final ailyansPath = p.join(byteWaveDir.path, 'school_ailyans.db');

      expect(await File(ailyansPath).exists(), isTrue);
      // Stale WAL text was purged before overwrite/re-open (any new -wal is SQLite's fresh WAL).
      if (await File('$ailyansPath-wal').exists()) {
        expect(
          await File('$ailyansPath-wal').readAsBytes(),
          isNot('stale wal'.codeUnits),
        );
      }

      final users = await db.query('Users', orderBy: 'ID ASC');
      expect(users.length, greaterThanOrEqualTo(2));
      expect(
        users.map((u) => u['Name']),
        containsAll(['Wazahat Raza Zaidi', 'Ahzam']),
      );

      final cfgRows = await db.query('app_config');
      final cfg = {
        for (final r in cfgRows)
          r['config_key'] as String: r['config_value'] as String?,
      };
      expect(cfg['school_id'], 'ailyans');
      expect(cfg['default_session_yr'], isNotEmpty);

      final usernames = await AuthRepositoryImpl().getAllUsernames();
      expect(usernames, containsAll(['Wazahat Raza Zaidi', 'Ahzam']));
    });

    test('partially populated Ailyans DB (Stu_Reg > 0, Users == 0) seeds '
        'default operators without wiping student data', () async {
      BuildConfig.isAilyansEditionOverride = true;
      final byteWaveDir = Directory(p.join(tempDocs.path, 'ByteWave'));
      await byteWaveDir.create(recursive: true);
      final ailyansPath = p.join(byteWaveDir.path, 'school_ailyans.db');

      final partialDb = await databaseFactoryFfi.openDatabase(ailyansPath);
      await SchemaMigrations.migrate(partialDb);
      await partialDb.insert('Stu_Reg', {
        'Stu_RegID': 9901,
        'NameFirst': 'Existing',
        'NameLast': 'Student',
        'FullDiscount': 0,
      });
      await partialDb.close();

      final db = await DatabaseService.instance.database;
      final students = await db.query(
        'Stu_Reg',
        where: 'Stu_RegID = ?',
        whereArgs: [9901],
      );
      expect(students, hasLength(1));
      expect(students.single['NameFirst'], 'Existing');

      final users = await db.query('Users');
      expect(users, isNotEmpty);
      expect(users.first['Name'], 'Wazahat Raza Zaidi');
    });

    test('clean SaaS edition preserves onboarding flow and does not auto-seed '
        'legacy operators', () async {
      BuildConfig.isAilyansEditionOverride = false;
      final byteWaveDir = Directory(p.join(tempDocs.path, 'ByteWave'));
      await byteWaveDir.create(recursive: true);
      final defaultPath = p.join(byteWaveDir.path, 'school_default.db');

      final cleanDb = await databaseFactoryFfi.openDatabase(defaultPath);
      await SchemaMigrations.migrate(cleanDb);
      await cleanDb.close();

      final db = await DatabaseService.instance.database;
      final users = await db.query('Users');
      expect(users, isEmpty);
    });

    test(
      'getAllUsernames excludes inactive (IsActive = 0) operators',
      () async {
        final db = await databaseFactoryFfi.openDatabase(
          inMemoryDatabasePath,
          options: OpenDatabaseOptions(
            onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
          ),
        );
        await SchemaMigrations.migrate(db);
        await db.insert('Users', {
          'ID': 1,
          'Name': 'Active Admin',
          'Desig': 'Admin',
          'Pwd': 'x',
          'UserLvl': 1,
          'IsActive': 1,
        });
        await db.insert('Users', {
          'ID': 2,
          'Name': 'Inactive Clerk',
          'Desig': 'Clerk',
          'Pwd': 'x',
          'UserLvl': 2,
          'IsActive': 0,
        });
        DatabaseService.instance.setDatabase(db);

        final names = await AuthRepositoryImpl().getAllUsernames();
        expect(names, ['Active Admin']);
        await db.close();
        DatabaseService.instance.setDatabase(null);
      },
    );

    testWidgets(
      'LoginScreen surfaces error banner if loading operators fails',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authRepositoryProvider.overrideWithValue(
                _ThrowingAuthRepository(),
              ),
              shellMetadataProvider.overrideWith(
                (ref) async => ShellMetadata.empty(),
              ),
            ],
            child: const MaterialApp(home: LoginScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Failed to load operator accounts'),
          findsOneWidget,
        );
      },
    );
  });
}
