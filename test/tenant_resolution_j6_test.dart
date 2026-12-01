import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/providers/tenant_provider.dart';
import 'package:school_automation/core/utils/tenant_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory tempDocsDir;

  setUp(() async {
    tempDocsDir = await Directory.systemTemp.createTemp('j6_tenant_test_');
    await DatabaseService.instance.close();
    DatabaseService.instance.setDatabase(null);
    DatabaseService.instance.documentsPathOverride = tempDocsDir.path;
    TenantStorage.resetCacheForTesting();
    BuildConfig.isAilyansEditionOverride = null;
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    await DatabaseService.instance.close();
    DatabaseService.instance.setDatabase(null);
    DatabaseService.instance.documentsPathOverride = null;
    TenantStorage.resetCacheForTesting();
    BuildConfig.isAilyansEditionOverride = null;
    if (await tempDocsDir.exists()) {
      await tempDocsDir.delete(recursive: true);
    }
  });

  group('J-6 — Unified tenant resolution & DB path', () {
    test('fresh Ailyans install seeds school_ailyans.db and never creates school_default.db', () async {
      BuildConfig.isAilyansEditionOverride = true;
      SharedPreferences.setMockInitialValues({});

      final resolvedPath = await DatabaseService.instance.getDatabasePath();
      expect(p.basename(resolvedPath), 'school_ailyans.db');

      final db = await DatabaseService.instance.database;
      expect(db.isOpen, isTrue);

      final byteWaveDir = Directory(p.join(tempDocsDir.path, 'ByteWave'));
      expect(
        await File(p.join(byteWaveDir.path, 'school_ailyans.db')).exists(),
        isTrue,
      );
      expect(
        await File(p.join(byteWaveDir.path, 'school_default.db')).exists(),
        isFalse,
      );

      // Bundled Ailyans seed contains student #4811.
      final rows = await db.query(
        'Stu_Reg',
        where: 'Stu_RegID = ?',
        whereArgs: [4811],
      );
      expect(rows, hasLength(1));
    });

    test('stored "default" or generated "school_x_<ts>" on Ailyans resolves to "ailyans" and school_ailyans.db', () async {
      BuildConfig.isAilyansEditionOverride = true;

      for (final staleValue in [
        'default',
        jsonEncode({'id': 'default', 'schoolName': 'Default'}),
        jsonEncode({
          'id': 'school_ailyans_1700000000',
          'schoolName': 'Ailyans',
        }),
      ]) {
        TenantStorage.resetCacheForTesting();
        SharedPreferences.setMockInitialValues({
          TenantStorage.tenantKey: staleValue,
        });

        expect(await TenantStorage.resolveActiveTenantId(), 'ailyans');
        expect(TenantStorage.resolveActiveTenantIdSync(), 'ailyans');
        final path = await DatabaseService.instance.getDatabasePath();
        expect(p.basename(path), 'school_ailyans.db');
      }
    });

    test('legacy Ailyans school_default.db is renamed once to school_ailyans.db when target is absent, preserving data', () async {
      BuildConfig.isAilyansEditionOverride = true;
      SharedPreferences.setMockInitialValues({
        TenantStorage.tenantKey: jsonEncode({
          'id': 'default',
          'schoolName': 'Ailyans',
          'adminName': 'Admin',
          'adminContact': '',
          'createdAt': '2026-01-01T00:00:00Z',
        }),
      });

      final byteWaveDir = Directory(p.join(tempDocsDir.path, 'ByteWave'));
      await byteWaveDir.create(recursive: true);
      final legacyDefaultPath = p.join(byteWaveDir.path, 'school_default.db');
      final legacyDb = await databaseFactoryFfi.openDatabase(legacyDefaultPath);
      await legacyDb.execute(
        'CREATE TABLE legacy_marker (id INTEGER PRIMARY KEY, note TEXT)',
      );
      await legacyDb.insert('legacy_marker', {
        'id': 1,
        'note': 'preserved_from_default',
      });
      await legacyDb.close();

      final resolvedPath = await DatabaseService.instance.getDatabasePath();
      expect(p.basename(resolvedPath), 'school_ailyans.db');
      expect(await File(resolvedPath).exists(), isTrue);
      expect(await File(legacyDefaultPath).exists(), isFalse);

      // Verify data preserved in school_ailyans.db and prefs updated to 'ailyans'.
      final reopened = await databaseFactoryFfi.openDatabase(resolvedPath);
      final rows = await reopened.query('legacy_marker');
      await reopened.close();
      expect(rows, hasLength(1));
      expect(rows.first['note'], 'preserved_from_default');

      final prefs = await SharedPreferences.getInstance();
      final stored = jsonDecode(
        prefs.getString(TenantStorage.tenantKey)!,
      ) as Map<String, dynamic>;
      expect(stored['id'], 'ailyans');
    });

    test('clean fresh uses school_default.db, and createTenant produces single school_<id>.db prefix (never school_school_)', () async {
      BuildConfig.isAilyansEditionOverride = false;
      SharedPreferences.setMockInitialValues({});

      final freshPath = await DatabaseService.instance.getDatabasePath();
      expect(p.basename(freshPath), 'school_default.db');

      final notifier = TenantNotifier();
      await notifier.createTenant(
        id: '1700000001',
        schoolName: 'Crescent Academy',
        adminName: 'Principal',
        adminContact: 'admin@crescent.pk',
        adminUsername: 'admin',
        adminPassword: 'Password123',
        adminPin: '1234',
      );
      expect(notifier.state?.id, '1700000001');
      final afterRaw = await DatabaseService.instance.getDatabasePath();
      expect(p.basename(afterRaw), 'school_1700000001.db');
      expect(p.basename(afterRaw).startsWith('school_school_'), isFalse);

      // Even if caller passes a leading school_ prefix, it is stripped once.
      await notifier.createTenant(
        id: 'school_crescent_1700000002',
        schoolName: 'Crescent Academy',
        adminName: 'Principal',
        adminContact: 'admin@crescent.pk',
        adminUsername: 'admin',
        adminPassword: 'Password123',
        adminPin: '1234',
      );
      expect(notifier.state?.id, 'crescent_1700000002');
      final afterPrefixed = await DatabaseService.instance.getDatabasePath();
      expect(p.basename(afterPrefixed), 'school_crescent_1700000002.db');
      expect(p.basename(afterPrefixed).startsWith('school_school_'), isFalse);
    });

    test('resolveDbBaseName returns school_ailyans.db on Ailyans edition', () {
      BuildConfig.isAilyansEditionOverride = true;
      expect(TenantStorage.resolveDbBaseName(), 'school_ailyans.db');
    });
  });
}
