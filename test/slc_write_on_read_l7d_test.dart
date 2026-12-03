// Phase L-7d — SLC write-on-read killed + SLC history in profile.
//
// Opening (or selecting) a re-admitted student (#4605-shape: historical
// SchLeaving row + active 2026-27 Present = 1 enrollment) on the School
// Leaving screen used to silently reconcile Student_Class.Present = 0 —
// flipping the active student back into Alumni and dropping them from the
// Students Directory. Viewing a student must be 100% read-only; only the
// explicit Commit School Leaving / Edit SLC / Delete Record / Revoke SLC
// paths may write.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/school_leaving_provider.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/models/student.dart';
import 'package:school_automation/models/student_enrollment.dart';
import 'package:school_automation/models/student_voucher.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/screens/students/school_leaving_screen.dart';
import 'package:school_automation/screens/students/student_profile_screen.dart';
import 'package:school_automation/widgets/shell/app_shell.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  const activeSession = '2026-27';

  const testMetadata = ShellMetadata(
    branchName: "Ailyan's Higher Secondary School Mianwali",
    branchAddress: 'Muslim Bazar Mianwali',
    sessionYear: activeSession,
    studentCount: 3,
    classCount: 1,
    staffCount: 1,
    pendingVouchers: 0,
  );

  const testUser = User(
    id: 1,
    name: 'Administrator',
    designation: 'Principal',
    password: 'securepassword123',
    userLevel: 1,
    isActive: true,
  );

  Future<void> seedScenario(Database db) async {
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

    final seededClass = (await db.query('Class', where: 'ClassID = 10')).first;
    final seededSec = (await db.query(
      'ClassSec',
      where: 'ClassID = 10',
      limit: 1,
    )).first;
    final classId = seededClass['ClassID'] as int;
    final classSecId = seededSec['ClassSecID'] as int;

    // #4605-shape: left on 09/09/26 and later re-enrolled in the active
    // 2026-27 session (Present = 1).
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
      'ClassRollNo': 3,
      'SessionYr': activeSession,
      'Present': 1,
      'VGen': 'Y',
    });
    await db.insert('SchLeaving', {
      'SLID': 783,
      'StuRegID': 4605,
      'LeftDate': '09/09/26',
      'LeftClass': classId,
      'Charactor': 'Good ',
      'TermOfLeavign': 'Annual',
      'SLCertificate': 1,
      'Remarks': 'Left briefly, re-admitted later in 2026-27',
    });

    // Plain active control with no SLC history and no dues.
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
  }

  group('Phase L-7d — SLC read-only load/select', () {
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
      await seedScenario(db);
    });

    tearDown(() async {
      DatabaseService.instance.setDatabase(null);
      if (db.isOpen) await db.close();
    });

    Widget buildScreen(Widget child, {SchoolLeavingNotifier? notifier}) {
      final router = GoRouter(
        initialLocation: '/students/leaving',
        routes: [
          ShellRoute(
            builder: (context, state, child) => AppShell(child: child),
            routes: [
              GoRoute(
                path: '/students/leaving',
                builder: (context, state) => child,
              ),
            ],
          ),
        ],
      );
      return ProviderScope(
        overrides: [
          if (notifier != null)
            schoolLeavingProvider.overrideWith((ref) => notifier),
          sessionProvider.overrideWith((ref) {
            final session = SessionNotifier();
            session.setSession(testUser, const [8, 9, 10, 12, 13, 20]);
            return session;
          }),
          shellMetadataProvider.overrideWith(
            (ref) => Future.value(testMetadata),
          ),
        ],
        child: MaterialApp.router(routerConfig: router),
      );
    }

    testWidgets(
      'read-only load/select: opening re-admitted #4605 leaves Present = 1, keeps SLC row, and stays Active in the directory',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        late SchoolLeavingNotifier notifier;
        await tester.runAsync(() async {
          notifier = SchoolLeavingNotifier();
          await notifier.loadInitialData();
          await notifier.selectStudent(4605);
        });

        await tester.pumpWidget(
          buildScreen(const SchoolLeavingScreen(), notifier: notifier),
        );
        await tester.pumpAndSettle();

        // The historical-SLC banner explains the re-admitted state instead of
        // treating the student as currently withdrawn.
        expect(find.textContaining('Historical SLC on file'), findsOneWidget);

        // Zero DB writes on load/select: the active 2026-27 enrollment is
        // untouched (Present = 1, VGen = 'Y') and the SLC row survives.
        // Real-async SQLite work must run inside runAsync in widget tests.
        await tester.runAsync(() async {
          final rows = await db.rawQuery(
            "SELECT Present, VGen FROM Student_Class "
            "WHERE Stu_RegID = 4605 AND SessionYr = '$activeSession'",
          );
          expect(rows, hasLength(1));
          expect(rows.first['Present'], 1);
          expect(rows.first['VGen'], 'Y');
          final slcRows = await db.rawQuery(
            'SELECT SLID FROM SchLeaving WHERE StuRegID = 4605',
          );
          expect(slcRows, hasLength(1));

          // The student is still Active in the Students Directory.
          final container = ProviderContainer(
            overrides: [
              shellMetadataProvider.overrideWith(
                (ref) => Future.value(testMetadata),
              ),
            ],
          );
          addTearDown(container.dispose);
          container.read(studentListFiltersProvider.notifier)
            ..setSessionYr(activeSession)
            ..setStatus('Active');
          final activeRows = await container.read(studentListProvider.future);
          final activeIds = activeRows.map((r) => r.stuRegId).toSet();
          expect(activeIds, contains(4605));
          expect(activeIds, contains(4700));
        });
      },
    );

    test('explicit Commit School Leaving still deactivates enrollment and inserts the SchLeaving row', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(schoolLeavingProvider.notifier);
      await notifier.loadInitialData();
      await notifier.selectStudent(4700);

      expect(container.read(schoolLeavingProvider).hasExistingSlc, isFalse);
      final (ok, msg) = await notifier.commitLeaving();
      expect(ok, isTrue, reason: msg);

      final rows = await db.rawQuery(
        "SELECT Present FROM Student_Class "
        "WHERE Stu_RegID = 4700 AND SessionYr = '$activeSession'",
      );
      expect(rows.first['Present'], 0);
      final slcRows = await db.rawQuery(
        'SELECT SLID, StuRegID FROM SchLeaving WHERE StuRegID = 4700',
      );
      expect(slcRows, hasLength(1));
    });
  });

  group('Phase L-7d — profile SLC history card', () {
    final testStudent = Student(
      stuRegId: 4605,
      nameFirst: 'Re',
      nameMiddle: 'Admitted',
      nameLast: 'Student',
      dob: DateTime(2010, 4, 12),
      fName: 'Tariq Mahmood',
      mobile1: '0300-1234567',
      admInClass: 13,
      admClass: 13,
      doAdmission: DateTime(2024, 4, 1),
      discount: 0.0,
      vmDiscount: 0,
      fullDiscount: 0,
      nationality: 'Pakistani',
      sex: 'Male',
    );

    final testEnrollments = [
      const StudentEnrollment(
        stuRegId: 4605,
        classId: 13,
        classSecId: 25,
        classRollNo: 3,
        sessionYr: activeSession,
        present: 1,
        vGen: 'Y',
        className: 'Class 10',
        sectionName: 'A',
      ),
    ];

    StudentProfileBundle buildBundle() => StudentProfileBundle(
      student: testStudent,
      enrollments: testEnrollments,
      vouchers: const <StudentVoucher>[],
      totalBilled: 0,
      totalPaid: 0,
      outstandingArrears: 0,
      classRollNo: 3,
      currentClassName: 'Class 10',
      currentSectionName: 'A',
      fatherName: 'Tariq Mahmood',
      mobile1: '0300-1234567',
      feeBalanceSummary: 'Rs. 0.00 (All clear)',
      advances: const [],
      exams: const [],
      attendance: const [],
      isEnrolled: true,
      hasLeftRecord: false,
      slcRecords: const [
        {
          'SLID': 783,
          'StuRegID': 4605,
          'LeftDate': '2026-06-30',
          'LeftClass': 13,
          'LeftClassName': 'Class 10',
          'Charactor': 'Good',
          'TermOfLeavign': 'Annual',
          'Remarks': 'Left briefly, re-admitted later in 2026-27',
        },
      ],
    );

    Widget buildProfileScreen() {
      return ProviderScope(
        overrides: [
          studentProfileProvider(4605).overrideWith((ref) => buildBundle()),
          classesProvider.overrideWith(
            (ref) => [const SchoolClass(classId: 13, cName: 'Class 10')],
          ),
          studentProfileSaverProvider.overrideWithValue((student) async {}),
        ],
        child: const MaterialApp(
          home: Scaffold(body: StudentProfileScreen(studentId: '4605')),
        ),
      );
    }

    Future<void> openEnrollmentTab(WidgetTester tester) async {
      await tester.pumpWidget(buildProfileScreen());
      await tester.pumpAndSettle();
      final tab = find.text('Enrollment History').first;
      // On 360dp the tab bar sits below the hero card — bring it into view
      // before tapping.
      await tester.ensureVisible(tab);
      await tester.pumpAndSettle();
      await tester.tap(tab);
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Enrollment History tab renders the Historical SLC card without overflow at 1366',
      (tester) async {
        tester.view.physicalSize = const Size(1366, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await openEnrollmentTab(tester);

        expect(find.text('SCHOOL LEAVING (SLC) HISTORY'), findsOneWidget);
        expect(find.text('Historical'), findsOneWidget);
        expect(find.textContaining('SLC #783'), findsOneWidget);
        expect(
          find.textContaining('Class at Leaving: Class 10'),
          findsOneWidget,
        );
        expect(find.textContaining('Reason: Annual'), findsOneWidget);
        expect(
          find.textContaining('Remarks: Left briefly, re-admitted later'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Enrollment History tab renders the Historical SLC card without overflow at 360',
      (tester) async {
        tester.view.physicalSize = const Size(360, 840);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await openEnrollmentTab(tester);

        expect(find.text('SCHOOL LEAVING (SLC) HISTORY'), findsOneWidget);
        expect(find.text('Historical'), findsOneWidget);
        expect(find.textContaining('SLC #783'), findsOneWidget);
        // DEBUG: let the framework print full RenderFlex details.
      },
    );
  });
}
