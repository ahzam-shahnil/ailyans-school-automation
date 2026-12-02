import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:school_automation/core/config/build_config.dart';
import 'package:school_automation/core/sync/node_id_allocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' as mobile; // native Android/iOS
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'migrations.dart';
import 'seed_data.dart';
import '../utils/tenant_storage.dart';

/// Singleton DatabaseService providing access to the application's SQLite database.
class DatabaseService {
  /// SharedPreferences key holding the active tenant JSON blob. Shared with
  /// `TenantNotifier` (core/providers/tenant_provider.dart) — G-10 Shot 2.
  static const String tenantKey = 'bytewave_tenant';

  DatabaseService._internal();

  static final DatabaseService instance = DatabaseService._internal();

  factory DatabaseService() => instance;

  Database? _database;

  /// Returns true if an active database instance is currently open.
  bool get isOpen => _database != null && _database!.isOpen;

  /// Exposes the open and fully migrated SQLite Database instance.
  Future<Database> get database async {
    if (_database != null && _database!.isOpen) {
      return _database!;
    }
    _database = await _initDatabase();
    return _database!;
  }

  /// Sets an explicit database instance for testing.
  @visibleForTesting
  void setDatabase(Database? db) {
    _database = db;
  }

  /// Overrides the resolved Documents/ directory in unit tests.
  @visibleForTesting
  String? documentsPathOverride;

  /// Optional test hook overriding `rootBundle.load('assets/db/seed_school_database.db')`.
  @visibleForTesting
  Future<Uint8List?> Function()? bundledSeedLoaderOverride;

  void _deleteWalSidecars(String dbPath) {
    for (final suffix in const ['-wal', '-shm']) {
      final sidecar = File('$dbPath$suffix');
      if (sidecar.existsSync()) {
        sidecar.deleteSync();
      }
    }
  }

  Future<Database> _openAndMigrate(String dbPath) async {
    final db = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        onConfigure: (db) async {
          // Enable foreign keys
          await db.rawQuery('PRAGMA foreign_keys = ON');
          // Use WAL journaling where the engine supports it.
          try {
            await db.rawQuery('PRAGMA journal_mode = WAL');
          } catch (_) {}
        },
      ),
    );
    await SchemaMigrations.migrate(db);
    return db;
  }

  Future<int> _tableCount(Database db, String table) async {
    final rows = await db.rawQuery('SELECT COUNT(*) AS cnt FROM $table');
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  Future<Database> _initDatabase() async {
    if (Platform.isAndroid || Platform.isIOS) {
      // Native sqflite (Java/Kotlin plugin). No sqfliteFfiInit needed.
      databaseFactory = mobile.databaseFactorySqflitePlugin;
    } else {
      // Desktop: FFI factory backed by sqlite3_flutter_libs.
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    final dbPath = await _getDatabasePath();

    // G-10 Shot 3: detect whether this is the first open of the tenant
    // database, before any bootstrap asset is copied to the path.
    final dbFile = File(dbPath);
    final databaseWasNew = !await dbFile.exists() || await dbFile.length() == 0;

    // Phase G-9.7a / G-10 Shot 3: fresh Ailyans installs bootstrap from the
    // bundled sanitized production snapshot (assets/db/seed_school_database.db).
    if (BuildConfig.isAilyansEdition) {
      await _bootstrapFromBundledSeed(dbPath);
    }

    var db = await _openAndMigrate(dbPath);

    // G-10 Shot 3: edition-aware first-open provisioning.
    if (databaseWasNew) {
      if (BuildConfig.isAilyansEdition) {
        // Ailyans Edition: the bundled production snapshot carries the full
        // dataset; seedIfEmpty only fills gaps if the asset bootstrap failed.
        await DatabaseSeeder.seedIfEmpty(db);
      } else {
        // Clean SaaS edition: seed canonical fee parameters + default fee
        // tariffs only — no synthetic students, no legacy users. The
        // onboarding wizard's admin account is the sole operator.
        await DatabaseSeeder.ensureCanonicalFeeParameters(db);
        await DatabaseSeeder.seedFeeTariffsIfEmpty(db);
        await DatabaseSeeder.seedAnnualChargesDefaultsIfMissing(db);
      }
    }

    // L-4 Hotfix: recover Ailyans databases whose Users table is empty (e.g. an
    // empty clean school_default.db renamed to school_ailyans.db during J-6).
    if (BuildConfig.isAilyansEdition) {
      final usersCount = await _tableCount(db, 'Users');
      if (usersCount == 0) {
        final classCount = await _tableCount(db, 'Class');
        final stuCount = await _tableCount(db, 'Stu_Reg');
        final voucherCount = await _tableCount(db, 'VoucharMas');

        if (classCount == 0 && stuCount == 0 && voucherCount == 0) {
          // Completely unseeded DB shell: close handle cleanly (Windows lock
          // safety), remove stale WAL/SHM sidecars, write seed DB, and re-open
          // through the full migration + provisioning path.
          await db.close();
          _deleteWalSidecars(dbPath);
          final copied = await _bootstrapFromBundledSeed(
            dbPath,
            forceOverwrite: true,
          );
          db = await _openAndMigrate(dbPath);
          if (!copied) {
            await DatabaseSeeder.seedIfEmpty(db);
          }
          await db.insert('app_config', {
            'config_key': 'school_id',
            'config_value': 'ailyans',
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          await db.insert('app_config', {
            'config_key': 'default_session_yr',
            'config_value': getCurrentSessionYr(),
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        } else {
          // Existing school data is present: seed only default operators/rights.
          await DatabaseSeeder.ensureDefaultOperators(db);
        }
      }
    }

    // Ensure canonical fee parameters exist on existing DBs too (0-write
    // pre-check when already present -> zero outbox sync churn).
    await DatabaseSeeder.ensureCanonicalFeeParameters(db);

    // Provision the setup-wizard admin account. Idempotent and re-checked on
    // every open: `main.dart` opens the database before the wizard runs, so
    // the credentials only appear in SharedPreferences afterwards — the
    // next open (post-setup) completes the insertion. See _insertAdminUser.
    await _insertAdminUser(db);

    // Phase F-3a: ensure per-device block allocator state.
    // node_id comes from app_config; default 'windows'. Idempotent.
    final cfg = await db.query(
      'app_config',
      columns: ['config_value'],
      where: "config_key = 'node_id'",
    );
    final nodeId = cfg.isEmpty
        ? 'windows'
        : (cfg.first['config_value'] as String);
    await NodeIdAllocator(openDb: () async => db).configureNodeBlock(nodeId);

    // Startup log message
    debugPrint('Database opened at: $dbPath');

    return db;
  }

  /// Copies the bundled sanitized production snapshot to [dbPath] when the
  /// on-disk database file does not exist yet (or is 0 bytes), or when
  /// [forceOverwrite] is true for unseeded Ailyans recovery.
  ///
  /// Returns `true` if bytes were written to [dbPath].
  Future<bool> _bootstrapFromBundledSeed(
    String dbPath, {
    bool forceOverwrite = false,
  }) async {
    try {
      if (dbPath == inMemoryDatabasePath) return false;
      final file = File(dbPath);
      if (!forceOverwrite && file.existsSync() && file.lengthSync() > 0) {
        return false;
      }

      Uint8List? bytes = await bundledSeedLoaderOverride?.call();
      if (bytes == null) {
        final ByteData asset = await rootBundle.load(
          'assets/db/seed_school_database.db',
        );
        bytes = asset.buffer.asUint8List();
      }

      // Remove stale WAL/SHM siblings so the clean snapshot is not
      // contaminated by leftover journal files from a previous install.
      _deleteWalSidecars(dbPath);

      await file.writeAsBytes(bytes, flush: true);
      debugPrint('Bootstrapped database from bundled seed asset: $dbPath');
      return true;
    } catch (e) {
      debugPrint('Bundled seed bootstrap skipped: $e');
      return false;
    }
  }

  /// Locates the portable Documents/ directory across platforms.
  /// - Android & iOS: <app documents>
  /// - macOS & Linux: ~/Documents
  /// - Windows: %USERPROFILE%\Documents
  Future<String> _getDocumentsPath() async {
    if (documentsPathOverride != null && documentsPathOverride!.isNotEmpty) {
      return documentsPathOverride!;
    }
    if (Platform.isAndroid || Platform.isIOS) {
      final docsDir = await getApplicationDocumentsDirectory();
      return docsDir.path;
    }

    if (Platform.isWindows) {
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        return p.join(userProfile, 'Documents');
      }
    } else {
      // macOS, Linux, and POSIX
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        return p.join(home, 'Documents');
      }
    }

    final docsDir = await getApplicationDocumentsDirectory();
    return docsDir.path;
  }

  /// Resolves the active tenant id used for the tenant-aware database file.
  ///
  /// J-6: delegates to [TenantStorage.resolveActiveTenantId] as the single
  /// source of truth (Ailyans edition -> `'ailyans'`, clean -> `'default'` or
  /// the configured tenant id). Preserves one-time legacy `Ailyans/
  /// school_database.db` migration when no tenant has been configured yet.
  Future<String> _resolveTenantId() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(tenantKey);
      if (raw == null) {
        // No tenant configured yet: check for a legacy Ailyans install to migrate.
        final documentsPath = await _getDocumentsPath();
        final legacyDb = File(
          p.join(documentsPath, 'Ailyans', 'school_database.db'),
        );
        if (await legacyDb.exists()) {
          final migratedTenantId = BuildConfig.isAilyansEdition
              ? 'ailyans'
              : 'default';
          final byteWaveDir = Directory(p.join(documentsPath, 'ByteWave'));
          if (!await byteWaveDir.exists()) {
            await byteWaveDir.create(recursive: true);
          }
          final migratedDb = File(
            p.join(
              byteWaveDir.path,
              TenantStorage.dbFileName(migratedTenantId),
            ),
          );
          if (!await migratedDb.exists()) {
            await legacyDb.copy(migratedDb.path);
            for (final suffix in ['-wal', '-shm']) {
              final sidecar = File('${legacyDb.path}$suffix');
              if (await sidecar.exists()) {
                await sidecar.copy('${migratedDb.path}$suffix');
              }
            }
            debugPrint(
              'Migrated legacy Ailyans database to ${migratedDb.path}',
            );
          }
          await prefs.setString(
            tenantKey,
            jsonEncode({
              'id': migratedTenantId,
              'schoolName': '',
              'adminName': '',
              'adminContact': '',
              'createdAt': DateTime.now().toIso8601String(),
            }),
          );
          TenantStorage.setCachedTenantId(migratedTenantId);
          return migratedTenantId;
        }
      }
    } catch (_) {
      // SharedPreferences unavailable (tests) or migration failure: fall
      // through to TenantStorage.resolveActiveTenantId().
    }
    final resolved = await TenantStorage.resolveActiveTenantId();
    TenantStorage.setCachedTenantId(resolved);
    return resolved;
  }

  /// G-10 Shot 2 / J-6: tenant-aware database path resolution.
  /// - Ailyans edition: `<Documents>/ByteWave/school_ailyans.db` (one-time
  ///   renames legacy `school_default.db` -> `school_ailyans.db` if present
  ///   and target is absent).
  /// - Clean edition: `<Documents>/ByteWave/school_<tenantId>.db` (`default`
  ///   fresh, `<slug>_<ts>` after onboarding).
  Future<String> _getDatabasePath() async {
    final documentsPath = await _getDocumentsPath();
    final dir = Directory(p.join(documentsPath, 'ByteWave'));
    if (!await dir.exists()) await dir.create(recursive: true);
    final tenantId = await _resolveTenantId();
    final targetPath = p.join(dir.path, TenantStorage.dbFileName(tenantId));

    if (BuildConfig.isAilyansEdition) {
      final legacyDefaultPath = p.join(dir.path, 'school_default.db');
      final legacyDefaultFile = File(legacyDefaultPath);
      final targetFile = File(targetPath);
      if (await legacyDefaultFile.exists() && !await targetFile.exists()) {
        await legacyDefaultFile.rename(targetPath);
        for (final suffix in const ['-wal', '-shm']) {
          final sidecar = File('$legacyDefaultPath$suffix');
          if (await sidecar.exists()) {
            await sidecar.rename('$targetPath$suffix');
          }
        }
        try {
          final prefs = await SharedPreferences.getInstance();
          final raw = prefs.getString(tenantKey);
          Map<String, dynamic> payload = {
            'id': 'ailyans',
            'schoolName': '',
            'adminName': '',
            'adminContact': '',
            'createdAt': DateTime.now().toIso8601String(),
          };
          if (raw != null && raw.trim().startsWith('{')) {
            final decoded = jsonDecode(raw);
            if (decoded is Map<String, dynamic>) {
              payload = Map<String, dynamic>.from(decoded)..['id'] = 'ailyans';
            }
          }
          await prefs.setString(tenantKey, jsonEncode(payload));
        } catch (_) {
          // SharedPreferences unavailable in isolated tests.
        }
        TenantStorage.setCachedTenantId('ailyans');
        debugPrint(
          'Renamed legacy Ailyans DB $legacyDefaultPath -> $targetPath',
        );
      }
    }

    return targetPath;
  }

  /// G-10 Shot 3: provisions the setup-wizard admin account into the open
  /// tenant database.
  ///
  /// Reads the active tenant from SharedPreferences (key [tenantKey]) and
  /// inserts a UserLvl=1 (SuperAdmin), IsActive=1 row whose `Pwd` is the
  /// BCrypt hash produced by `TenantNotifier.createTenant`. Idempotent:
  /// skipped when no tenant credentials exist yet (pre-wizard open); when a
  /// user with the same Name already exists, that row's credentials are
  /// updated in place instead of inserting a duplicate (G-10 Shot 11a-2).
  Future<void> _insertAdminUser(Database db) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(tenantKey);
      if (raw == null) return;
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return;
      final username = json['adminUsername'] as String?;
      final pwdHash = json['adminPassword'] as String?;
      if (username == null || username.isEmpty) return;
      if (pwdHash == null || pwdHash.isEmpty) return;

      // G-10 Shot 11a-2: upsert by login Name so re-running the wizard with
      // the same admin account updates credentials instead of inserting a
      // duplicate Users row. Case/whitespace-insensitive match.
      final existing = await db.rawQuery(
        'SELECT ID FROM Users WHERE LOWER(TRIM(Name)) = LOWER(TRIM(?)) LIMIT 1',
        [username],
      );

      if (existing.isNotEmpty) {
        final existingId = (existing.first['ID'] as num).toInt();
        await db.update(
          'Users',
          {'Pwd': pwdHash, 'Desig': 'Principal', 'UserLvl': 1, 'IsActive': 1},
          where: 'ID = ?',
          whereArgs: [existingId],
        );
        debugPrint(
          'Updated existing setup admin user: $username (ID $existingId)',
        );
        return;
      }

      await db.insert('Users', {
        'Name': username,
        'Desig': 'Principal',
        'Pwd': pwdHash,
        'Br': 'Management',
        'Mobile1': (json['adminContact'] as String?) ?? '',
        'UserLvl': 1,
        'IsActive': 1,
      });
      debugPrint('Provisioned setup admin user: $username');
    } catch (e) {
      debugPrint('Admin user provisioning skipped: $e');
    }
  }

  /// Public accessor for the resolved on-disk DB path.
  /// Kept in sync with _getDatabasePath so BackupService can target the same file.
  Future<String> getDatabasePath() => _getDatabasePath();

  /// Closes the database connection if open.
  Future<void> close() async {
    if (_database != null && _database!.isOpen) {
      await _database!.close();
      _database = null;
    }
  }
}
