// Phase L-7b — re-admission-aware eligibility agreement.
//
// A student who genuinely left (historical SchLeaving row) but was later
// re-enrolled with Present = 1 in the active session must be treated as
// Active everywhere: Student Profile, single-voucher search, voucher cohort,
// remaining-candidate counts, the Directory's Active filter, and the
// unenrolled counter. A genuinely departed student (SchLeaving with no active
// enrollment) must be excluded everywhere.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/core/utils/student_status_resolver.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('Phase L-7b — re-admission-aware eligibility agreement', () {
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

      // #4605-shape: genuinely left on 09/09/26 (2-digit LeftDate) and was
      // later re-enrolled in the active 2026-27 session (Present = 1).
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

      // #4606-shape: genuinely left (4-digit LeftDate) with no 2026-27
      // Present = 1 enrollment at all.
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
        'SessionYr': '2025-26',
        'Present': 1,
        'VGen': 'Y',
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

    test('(a) re-admitted #4605-shape is included by profile, single-voucher search, and cohort', () async {
      final container = buildContainer();

      final profile = await container.read(studentProfileProvider(4605).future);
      expect(profile.schoolStatus, StudentSchoolStatus.active);
      expect(profile.isEnrolled, isTrue);
      expect(profile.hasLeftRecord, isFalse);

      final search = await searchStudentsForSingleVoucher(
        sessionYr: activeSession,
        billingMonth: 'April 2026',
        classId: null,
      );
      final searchIds = search.map((r) => r.stuRegId).toSet();
      expect(searchIds, contains(4605));
      expect(searchIds, isNot(contains(4606)));

      final cohort = await container.read(voucherCohortStudentsProvider.future);
      final cohortIds = cohort.map((r) => r['Stu_RegID'] as int).toSet();
      expect(cohortIds, contains(4605));
      expect(cohortIds, isNot(contains(4606)));

      final candidates = await countSchoolVoucherCandidates(
        sessionYr: activeSession,
        billingMonth: 'April 2026',
      );
      expect(candidates, 1);
    });

    test('(b) genuinely left #4606-shape is excluded from search, cohort, and active-student queries', () async {
      final container = buildContainer();

      final profile = await container.read(studentProfileProvider(4606).future);
      expect(profile.schoolStatus, StudentSchoolStatus.alumni);
      expect(profile.isEnrolled, isFalse);
      expect(profile.hasLeftRecord, isTrue);

      final search = await searchStudentsForSingleVoucher(
        sessionYr: activeSession,
        billingMonth: 'April 2026',
        classId: null,
      );
      final searchIds = search.map((r) => r.stuRegId).toSet();
      expect(searchIds, isNot(contains(4606)));
      expect(searchIds, contains(4605));

      final cohort = await container.read(voucherCohortStudentsProvider.future);
      final cohortIds = cohort.map((r) => r['Stu_RegID'] as int).toSet();
      expect(cohortIds, isNot(contains(4606)));

      // Directory "Active" filter is the same active-student set.
      container.read(studentListFiltersProvider.notifier)
        ..setSessionYr(activeSession)
        ..setStatus('Active');
      final activeRows = await container.read(studentListProvider.future);
      final activeIds = activeRows.map((r) => r.stuRegId).toSet();
      expect(activeIds, contains(4605));
      expect(activeIds, isNot(contains(4606)));

      // Neither scenario student is an "active but unenrolled" student:
      // #4605 is enrolled, #4606 is authoritative Alumni.
      final unenrolled = await queryUnenrolledActiveStudentsCount(
        db,
        activeSession,
      );
      expect(unenrolled, 0);
    });
  });
}
