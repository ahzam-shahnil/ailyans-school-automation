import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/bulk_enrollment_provider.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 1 — enrollment parity.
///
/// Covers the '2017-2018' session race, reactive session sync, the deep-link
/// payload, the bulk-enrollment transaction, and the Student Profile
/// re-enrollment parity fix.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );
    await SchemaMigrations.migrate(db);
    await DatabaseSeeder.seedIfEmpty(db);
    await DatabaseSeeder.seedFeeTariffsIfEmpty(db);
    await db.insert('app_config', {
      'config_key': 'default_session_yr',
      'config_value': '2026-27',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    await db.close();
    DatabaseService.instance.setDatabase(null);
  });

  group('Bulk enrollment session resolution', () {
    test('bootstraps sessionYr from app_config.default_session_yr', () async {
      final notifier = BulkEnrollmentNotifier();
      expect(notifier.state.selectedSessionYr, '2017-2018');

      await notifier.bootstrapSessionFromConfig(force: true);

      expect(notifier.state.selectedSessionYr, '2026-27');
      expect(notifier.state.isSessionResolved, isTrue);
    });

    test('shell sync never overrides an explicit user session', () async {
      final notifier = BulkEnrollmentNotifier();
      notifier.setSessionYr('2025-26');

      notifier.syncSessionFromShell('2026-27');

      expect(notifier.state.selectedSessionYr, '2025-26');
    });

    test('enroll is refused until the session is resolved', () async {
      await db.rawInsert(
        'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, FullDiscount) '
        "VALUES (9001, 'Race', 'Student', 'Father', 0)",
      );

      final notifier = BulkEnrollmentNotifier(sessionResolved: false);
      notifier.setClassId(13);
      notifier.setSecId(25);

      final (ok, message) = await notifier.enrollStudent(
        regIdText: '9001',
        rollNoText: '1',
      );

      expect(ok, isFalse);
      expect(message, contains('session is still loading'));

      final rows = await db.rawQuery(
        'SELECT 1 FROM Student_Class WHERE Stu_RegID = 9001',
      );
      expect(rows, isEmpty);
    });

    test(
      'enroll writes atomically into the resolved session, not 2017-2018',
      () async {
        await db.rawInsert(
          'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, FullDiscount) '
          "VALUES (9002, 'Parity', 'Student', 'Father', 0)",
        );

        final notifier = BulkEnrollmentNotifier();
        await notifier.bootstrapSessionFromConfig(force: true);
        notifier.setClassId(13);
        notifier.setSecId(25);

        final (ok, message) = await notifier.enrollStudent(
          regIdText: '9002',
          rollNoText: '11',
        );

        expect(ok, isTrue, reason: message);
        final rows = await db.rawQuery(
          'SELECT SessionYr, Present FROM Student_Class WHERE Stu_RegID = 9002',
        );
        expect(rows, hasLength(1));
        expect(rows.first['SessionYr'], '2026-27');
        expect(rows.first['Present'], 1);
      },
    );

    test('enroll is a transaction: a failing insert leaves no row', () async {
      await db.rawInsert(
        'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, FullDiscount) '
        "VALUES (9003, 'Rollback', 'Student', 'Father', 0)",
      );
      await db.execute('''
        CREATE TRIGGER l1_fail_enroll BEFORE INSERT ON Student_Class
        WHEN NEW.Stu_RegID = 9003
        BEGIN SELECT RAISE(ABORT, 'forced failure'); END;
      ''');

      final notifier = BulkEnrollmentNotifier();
      await notifier.bootstrapSessionFromConfig(force: true);
      notifier.setClassId(13);
      notifier.setSecId(25);

      final (ok, _) = await notifier.enrollStudent(
        regIdText: '9003',
        rollNoText: '12',
      );

      expect(ok, isFalse);
      final rows = await db.rawQuery(
        'SELECT 1 FROM Student_Class WHERE Stu_RegID = 9003',
      );
      expect(rows, isEmpty);
    });
  });

  group('Voucher generation session + deep link', () {
    test('initial shell sync preserves a deep-linked student', () {
      final notifier = VoucherGenFiltersNotifier();
      notifier.applyDeepLink(mode: 'single', stuRegId: 4411);

      notifier.syncSessionFromShell('2026-27');

      expect(notifier.state.sessionYr, '2026-27');
      expect(notifier.state.mode, 'single');
      expect(notifier.state.selectedStuRegId, 4411);
    });

    test('user session change clears the deep-linked student', () {
      final notifier = VoucherGenFiltersNotifier();
      notifier.applyDeepLink(mode: 'single', stuRegId: 4411);
      notifier.syncSessionFromShell('2026-27');

      notifier.setSessionYr('2025-26');
      notifier.syncSessionFromShell('2024-2025');

      expect(notifier.state.sessionYr, '2025-26');
      expect(notifier.state.selectedStuRegId, isNull);
    });

    test('generation is refused while the session is unresolved', () async {
      final container = ProviderContainer(
        overrides: [
          voucherGenFiltersProvider.overrideWith(
            (ref) => VoucherGenFiltersNotifier(sessionResolved: false),
          ),
        ],
      );
      addTearDown(container.dispose);

      final summary = await container
          .read(voucherGenExecutionProvider.notifier)
          .generateVouchers(overwriteExisting: true);

      expect(summary, isNull);
      expect(
        container.read(voucherGenExecutionProvider).error,
        contains('session is still loading'),
      );
    });
  });

  group('Student Profile re-enrollment parity', () {
    test(
      'a later active enrollment wins over a historical SchLeaving',
      () async {
        await db.rawInsert(
          'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, FullDiscount) '
          "VALUES (9101, 'Re', 'Enrolled', 'Father', 0)",
        );
        await db.rawInsert(
          'INSERT INTO Student_Class '
          '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
          "VALUES (9101, 8, 15, 1, '2017-2018', 0, 'N')",
        );
        await db.rawInsert(
          'INSERT INTO Student_Class '
          '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
          "VALUES (9101, 13, 25, 2, '2026-27', 1, 'N')",
        );
        await db.rawInsert(
          'INSERT INTO SchLeaving '
          '(SLID, StuRegID, LeftDate, LeftClass, Charactor, TermOfLeavign, '
          'SLCertificate, Remarks) '
          "VALUES (9101, 9101, '2020-04-10', 8, 'Good', 'Annual', 1, '')",
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final bundle = await container.read(
          studentProfileProvider(9101).future,
        );

        expect(bundle.hasLeftRecord, isFalse);
        expect(bundle.isEnrolled, isTrue);
        expect(bundle.currentClassName, isNot('Not Enrolled'));

        final active = await db.rawQuery(
          "SELECT Present FROM Student_Class "
          "WHERE Stu_RegID = 9101 AND SessionYr = '2026-27'",
        );
        expect(active.first['Present'], 1);
      },
    );

    test(
      'a leaving record with no later enrollment still marks Alumni',
      () async {
        await db.rawInsert(
          'INSERT INTO Stu_Reg (Stu_RegID, NameFirst, NameLast, F_Name, FullDiscount) '
          "VALUES (9102, 'Left', 'Student', 'Father', 0)",
        );
        await db.rawInsert(
          'INSERT INTO Student_Class '
          '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
          "VALUES (9102, 13, 25, 1, '2026-27', 1, 'Y')",
        );
        await db.rawInsert(
          'INSERT INTO SchLeaving '
          '(SLID, StuRegID, LeftDate, LeftClass, Charactor, TermOfLeavign, '
          'SLCertificate, Remarks) '
          "VALUES (9102, 9102, '2026-06-30', 13, 'Good', 'Annual', 1, '')",
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final bundle = await container.read(
          studentProfileProvider(9102).future,
        );

        expect(bundle.hasLeftRecord, isTrue);
        expect(bundle.isEnrolled, isFalse);
        expect(bundle.currentClassName, 'Not Enrolled');
      },
    );
  });
}
