// Phase L-7c — Students Directory parity with re-admission eligibility.
//
// The Directory's status CASE used to let an authoritative SchLeaving row
// override an active-session `Present = 1` enrollment, so a re-admitted
// student (#4605-shape: SchLeaving SLID 783 + `2026-27` `Present = 1`) was
// labelled 'Left' and dropped from the Active filter even though the Dashboard
// counted them and Batch/Single Vouchers included them.
//
// After the L-7c alignment, the Directory must agree with the shared
// active-session eligibility semantics:
// - a `Present = 1` enrollment in the selected session is 'Active' and
//   overrides any older SchLeaving row;
// - a genuinely left student (SchLeaving, no `Present = 1` in the session)
//   stays out of Active and shows up under Left.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/models/student_list_row.dart';
import 'package:school_automation/core/providers/dashboard_metrics_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('Phase L-7c — directory active filter parity', () {
    late Database db;
    late int classId;
    late int classSecId;

    const activeSession = '2026-27';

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
      DatabaseService.instance.setDatabase(db);

      await db.insert('app_config', {
        'config_key': 'default_session_yr',
        'config_value': activeSession,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      // Isolate the scenario from seeded fixture students.
      for (final table in const [
        'AttDet',
        'ExamDet',
        'ExamMas',
        'FeeTransaction',
        'VoucharDet',
        'VoucharMas',
        'StuAdv',
        'Sibling_Links',
        'SchLeaving',
        'Student_Class',
        'Stu_Reg',
      ]) {
        await db.delete(table);
      }

      final seededClass = (await db.query(
        'Class',
        where: 'ClassID = 10',
      )).first;
      final seededSec = (await db.query(
        'ClassSec',
        where: 'ClassID = 10',
        limit: 1,
      )).first;
      classId = seededClass['ClassID'] as int;
      classSecId = seededSec['ClassSecID'] as int;

      // #4605-shape: left on 09/09/26 (2-digit LeftDate) and later
      // re-enrolled in the active 2026-27 session (Present = 1).
      await db.insert('Stu_Reg', {
        'Stu_RegID': 4605,
        'NameFirst': 'Re',
        'NameMiddle': null,
        'NameLast': 'Admitted',
        'F_Name': 'Tariq Mahmood',
        'DOAdmission': '2024-04-01',
        'FullDiscount': 0,
      });
      await db.insert('Student_Class', {
        'Stu_RegID': 4605,
        'ClassID': classId,
        'ClassSecID': classSecId,
        'ClassRollNo': 12,
        'SessionYr': '2025-26',
        'Present': 0,
        'VGen': 'N',
      });
      await db.insert('Student_Class', {
        'Stu_RegID': 4605,
        'ClassID': classId,
        'ClassSecID': classSecId,
        'ClassRollNo': 3,
        'SessionYr': activeSession,
        'Present': 1,
        'VGen': 'Y',
      });
      await db.insert('SchLeaving', {
        'SLID': 783,
        'StuRegID': 4605,
        'LeftDate': '09/09/26',
        'LeftClass': 'Class 10',
        'Charactor': 'Good',
        'TermOfLeavign': 'Annual',
        'SLCertificate': 1,
        'Remarks': 'Left briefly, re-admitted later in 2026-27',
      });

      // #4606-shape: genuinely left — SchLeaving row plus a departed
      // (Present = 0) 2026-27 enrollment row, so the row is visible in the
      // session-scoped directory and must surface under 'Left', never
      // 'Active'.
      await db.insert('Stu_Reg', {
        'Stu_RegID': 4606,
        'NameFirst': 'Genuinely',
        'NameMiddle': null,
        'NameLast': 'Left',
        'F_Name': 'Rashid Khan',
        'DOAdmission': '2023-04-01',
        'FullDiscount': 0,
      });
      await db.insert('Student_Class', {
        'Stu_RegID': 4606,
        'ClassID': classId,
        'ClassSecID': classSecId,
        'ClassRollNo': 4,
        'SessionYr': activeSession,
        'Present': 0,
        'VGen': 'N',
      });
      await db.insert('SchLeaving', {
        'SLID': 784,
        'StuRegID': 4606,
        'LeftDate': '2026-06-30',
        'LeftClass': 'Class 10',
        'Charactor': 'Good',
        'TermOfLeavign': 'Completed Studies',
        'SLCertificate': 1,
        'Remarks': 'Passed out, never re-enrolled',
      });

      // Plain active control with no SchLeaving history.
      await db.insert('Stu_Reg', {
        'Stu_RegID': 4700,
        'NameFirst': 'Always',
        'NameMiddle': null,
        'NameLast': 'Active',
        'F_Name': 'Kamran Akmal',
        'DOAdmission': '2024-04-01',
        'FullDiscount': 0,
      });
      await db.insert('Student_Class', {
        'Stu_RegID': 4700,
        'ClassID': classId,
        'ClassSecID': classSecId,
        'ClassRollNo': 5,
        'SessionYr': activeSession,
        'Present': 1,
        'VGen': 'Y',
      });
    });

    tearDown(() async {
      DatabaseService.instance.setDatabase(null);
      if (db.isOpen) await db.close();
    });

    ProviderContainer buildContainer() {
      final filters = VoucherGenFiltersNotifier(
        initialSessionYr: activeSession,
        sessionResolved: true,
      )..setClassId(null);
      final container = ProviderContainer(
        overrides: [
          voucherGenFiltersProvider.overrideWith((ref) => filters),
          shellMetadataProvider.overrideWith(
            (ref) async => const ShellMetadata(
              branchName: 'Test Campus',
              branchAddress: 'Campus Road',
              sessionYear: activeSession,
              studentCount: 2,
              classCount: 1,
              staffCount: 1,
              pendingVouchers: 0,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    Future<List<StudentListRow>> readDirectory(String status) async {
      final container = buildContainer();
      container.read(studentListFiltersProvider.notifier)
        ..setSessionYr(activeSession)
        ..setStatus(status);
      return container.read(studentListProvider.future);
    }

    test('re-admitted #4605-shape is Active in the directory and matches Dashboard + voucher cohort counts', () async {
      final activeRows = await readDirectory('Active');
      final activeById = {for (final row in activeRows) row.stuRegId: row};

      expect(activeById.keys, contains(4605));
      expect(activeById.keys, contains(4700));
      expect(activeById.keys, isNot(contains(4606)));
      expect(activeById[4605]!.status, 'Active');

      // Parity with the Dashboard active-enrollment KPI.
      final container = buildContainer();
      final metrics = await container.read(dashboardMetricsProvider.future);
      expect(metrics.activeEnrollment, activeRows.length);

      // Parity with the voucher cohort (Batch/Single Vouchers).
      final cohort = await container.read(voucherCohortStudentsProvider.future);
      final cohortIds = cohort.map((r) => r['Stu_RegID'] as int).toSet();
      expect(cohortIds, activeById.keys.toSet());
    });

    test(
      'genuinely left #4606-shape stays out of Active and appears under Left',
      () async {
        final activeRows = await readDirectory('Active');
        final activeIds = activeRows.map((r) => r.stuRegId).toSet();
        expect(activeIds, isNot(contains(4606)));

        final leftRows = await readDirectory('Left');
        final leftById = {for (final row in leftRows) row.stuRegId: row};
        expect(leftById.keys, contains(4606));
        expect(leftById[4606]!.status, 'Left');
        expect(leftById.keys, isNot(contains(4605)));
      },
    );
  });
}
