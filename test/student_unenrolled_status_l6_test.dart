import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/available_sessions_provider.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/global_search_provider.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/core/theme/app_semantic_colors.dart';
import 'package:school_automation/core/utils/student_status_resolver.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:school_automation/screens/students/student_list_screen.dart';
import 'package:school_automation/screens/students/student_profile_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;
  late String class10Name;

  Future<void> seedScenarioStudents() async {
    await db.insert('app_config', {
      'config_key': 'default_session_yr',
      'config_value': '2026-27',
    }, conflictAlgorithm: ConflictAlgorithm.replace);

    await db.insert('Class', {
      'ClassID': 10,
      'CName': 'Class 10',
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.insert('ClassSec', {
      'ClassSecID': 1,
      'ClassID': 10,
      'SecName': 'A',
    }, conflictAlgorithm: ConflictAlgorithm.ignore);

    await db.delete('AttDet');
    await db.delete('ExamDet');
    await db.delete('ExamMas');
    await db.delete('FeeTransaction');
    await db.delete('VoucharDet');
    await db.delete('VoucharMas');
    await db.delete('StuAdv');
    await db.delete('Sibling_Links');
    await db.delete('SchLeaving');
    await db.delete('Student_Class');
    await db.delete('Stu_Reg');

    final seededClass = (await db.query('Class', where: 'ClassID = 10')).first;
    final seededSec = (await db.query(
      'ClassSec',
      where: 'ClassID = 10',
      limit: 1,
    )).first;
    final class10Id = seededClass['ClassID'] as int;
    class10Name = seededClass['CName'] as String;
    final class10SecId = seededSec['ClassSecID'] as int;

    // #4605: Active student enrolled in 2025-26, UNENROLLED in active 2026-27 (no SchLeaving)
    await db.insert('Stu_Reg', {
      'Stu_RegID': 4605,
      'NameFirst': 'Unenrolled',
      'NameMiddle': null,
      'NameLast': 'Scholar',
      'F_Name': 'Tariq Mahmood',
      'DOAdmission': '2024-04-01',
      'FullDiscount': 0,
    });
    await db.insert('Student_Class', {
      'Stu_RegID': 4605,
      'ClassID': class10Id,
      'ClassSecID': class10SecId,
      'ClassRollNo': 12,
      'SessionYr': '2025-26',
      'Present': 1,
    });

    // #4606: True Alumni (has SchLeaving row and no active 2026-27 enrollment)
    await db.insert('Stu_Reg', {
      'Stu_RegID': 4606,
      'NameFirst': 'Graduated',
      'NameMiddle': null,
      'NameLast': 'Alumni',
      'F_Name': 'Rashid Khan',
      'DOAdmission': '2023-04-01',
      'FullDiscount': 0,
    });
    await db.insert('Student_Class', {
      'Stu_RegID': 4606,
      'ClassID': class10Id,
      'ClassSecID': class10SecId,
      'ClassRollNo': 4,
      'SessionYr': '2025-26',
      'Present': 0,
    });
    await db.insert('SchLeaving', {
      'SLID': 1,
      'StuRegID': 4606,
      'LeftDate': '2026-03-31',
      'LeftClass': class10Name,
      'Charactor': 'Good',
      'TermOfLeavign': 'Completed Studies',
      'SLCertificate': 1,
      'Remarks': 'Passed Out',
    });

    // #4607: Active & enrolled in 2026-27
    await db.insert('Stu_Reg', {
      'Stu_RegID': 4607,
      'NameFirst': 'Enrolled',
      'NameMiddle': null,
      'NameLast': 'Regular',
      'F_Name': 'Kamran Ali',
      'DOAdmission': '2025-04-01',
      'FullDiscount': 0,
    });
    await db.insert('Student_Class', {
      'Stu_RegID': 4607,
      'ClassID': class10Id,
      'ClassSecID': class10SecId,
      'ClassRollNo': 1,
      'SessionYr': '2026-27',
      'Present': 1,
    });
  }

  Future<void> pumpRealAsync(WidgetTester tester, [int rounds = 6]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 200));
  }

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
    await seedScenarioStudents();
  });

  tearDown(() async {
    DatabaseService.instance.setDatabase(null);
    if (db.isOpen) await db.close();
  });

  group('Phase L-6 Commit 1 — Unified Unenrolled Status', () {
    test('SQLite resolver & providers distinguish Active, Active • Unenrolled (#4605), and Alumni (#4606)', () async {
      final container = ProviderContainer(
        overrides: [
          shellMetadataProvider.overrideWith(
            (ref) async => const ShellMetadata(
              branchName: 'Test Campus',
              branchAddress: 'Campus Road',
              sessionYear: '2026-27',
              studentCount: 3,
              classCount: 1,
              staffCount: 1,
              pendingVouchers: 0,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final p4605 = await container.read(studentProfileProvider(4605).future);
      expect(p4605.hasLeftRecord, isFalse);
      expect(p4605.isEnrolled, isFalse);
      expect(p4605.schoolStatus, StudentSchoolStatus.unenrolled);
      expect(p4605.currentClassName, 'Not Enrolled');

      final p4606 = await container.read(studentProfileProvider(4606).future);
      expect(p4606.hasLeftRecord, isTrue);
      expect(p4606.isEnrolled, isFalse);
      expect(p4606.schoolStatus, StudentSchoolStatus.alumni);

      final p4607 = await container.read(studentProfileProvider(4607).future);
      expect(p4607.hasLeftRecord, isFalse);
      expect(p4607.isEnrolled, isTrue);
      expect(p4607.schoolStatus, StudentSchoolStatus.active);
      expect(p4607.currentClassName, class10Name);

      container.read(studentListFiltersProvider.notifier)
        ..setSessionYr('2026-27')
        ..setStatus('Unenrolled');
      final unenrolledRows = await container.read(studentListProvider.future);
      expect(unenrolledRows.map((r) => r.stuRegId).toList(), [4605]);
      expect(
        unenrolledRows.single.schoolStatus,
        StudentSchoolStatus.unenrolled,
      );
      expect(unenrolledRows.single.classSecDisplay, 'Not Enrolled');

      container.read(studentListFiltersProvider.notifier).setClassId(10);
      final filteredUnenrolled = await container.read(
        studentListProvider.future,
      );
      expect(filteredUnenrolled, isEmpty);

      final hits = await container.read(globalSearchProvider('4605').future);
      expect(hits.students, hasLength(1));
      expect(hits.students.single.stuRegId, 4605);
      expect(hits.students.single.schoolStatus, StudentSchoolStatus.unenrolled);
      expect(hits.students.single.className, isNull);

      final unenrolledCount = await container.read(
        unenrolledActiveStudentsCountProvider.future,
      );
      expect(unenrolledCount, 1);
    });

    testWidgets(
      'StudentProfileScreen shows Active • Unenrolled and Enroll in Class dialog enrolls #4605 into 2026-27',
      (tester) async {
        tester.view.physicalSize = const Size(1366, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sessionProvider.overrideWith((ref) {
                final s = SessionNotifier();
                s.setSession(
                  const User(
                    id: 1,
                    name: 'Admin',
                    password: 'wr',
                    userLevel: 1,
                  ),
                  [1, 13, 14, 15, 16, 17, 18, 19, 21],
                );
                return s;
              }),
              shellMetadataProvider.overrideWith(
                (ref) async => const ShellMetadata(
                  branchName: 'Test Campus',
                  branchAddress: 'Campus Road',
                  sessionYear: '2026-27',
                  studentCount: 3,
                  classCount: 1,
                  staffCount: 1,
                  pendingVouchers: 0,
                ),
              ),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppSemanticColors.light]),
              home: const Scaffold(
                body: StudentProfileScreen(studentId: '4605'),
              ),
            ),
          ),
        );
        await pumpRealAsync(tester);

        expect(find.text('Unenrolled Scholar'), findsOneWidget);
        expect(find.text('Active • Unenrolled'), findsOneWidget);
        expect(find.text('Alumni'), findsNothing);
        expect(
          find.byKey(const ValueKey('profile_enroll_in_class_btn')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('profile_enroll_in_class_btn')),
        );
        await pumpRealAsync(tester);

        expect(
          find.byKey(const ValueKey('quick_enroll_class_dropdown')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('quick_enroll_submit_btn')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('quick_enroll_submit_btn')));
        await pumpRealAsync(tester, 8);

        final rows = await tester.runAsync(
          () => db.query(
            'Student_Class',
            where: 'Stu_RegID = 4605 AND SessionYr = ? AND Present = 1',
            whereArgs: ['2026-27'],
          ),
        );
        expect(rows, hasLength(1));
        expect(find.text('Active'), findsWidgets);
        expect(
          find.byKey(const ValueKey('profile_enroll_in_class_btn')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'StudentProfileScreen & StudentListScreen Unenrolled views have zero overflow at 360x800 and 1366x768',
      (tester) async {
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        for (final viewport in const [Size(360, 800), Size(1366, 768)]) {
          tester.view.physicalSize = viewport;
          tester.view.devicePixelRatio = 1.0;

          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('list_${viewport.width}'),
              overrides: [
                sessionProvider.overrideWith((ref) {
                  final s = SessionNotifier();
                  s.setSession(
                    const User(
                      id: 1,
                      name: 'Admin',
                      password: 'wr',
                      userLevel: 1,
                    ),
                    [1, 13, 14, 15, 16, 17, 18, 19, 21],
                  );
                  return s;
                }),
                shellMetadataProvider.overrideWith(
                  (ref) async => const ShellMetadata(
                    branchName: 'Test Campus',
                    branchAddress: 'Campus Road',
                    sessionYear: '2026-27',
                    studentCount: 3,
                    classCount: 1,
                    staffCount: 1,
                    pendingVouchers: 0,
                  ),
                ),
              ],
              child: MaterialApp(
                theme: ThemeData(extensions: const [AppSemanticColors.light]),
                home: const Scaffold(
                  body: StudentListScreen(initialStatus: 'Unenrolled'),
                ),
              ),
            ),
          );
          await pumpRealAsync(tester);

          expect(find.text('1 Unenrolled Students'), findsOneWidget);
          expect(find.text('Active • Unenrolled'), findsOneWidget);
          expect(find.text('Not Enrolled'), findsWidgets);
        }

        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('profile_mobile_360'),
            overrides: [
              sessionProvider.overrideWith((ref) {
                final s = SessionNotifier();
                s.setSession(
                  const User(
                    id: 1,
                    name: 'Admin',
                    password: 'wr',
                    userLevel: 1,
                  ),
                  [1, 13, 14, 15, 16, 17, 18, 19, 21],
                );
                return s;
              }),
              shellMetadataProvider.overrideWith(
                (ref) async => const ShellMetadata(
                  branchName: 'Test Campus',
                  branchAddress: 'Campus Road',
                  sessionYear: '2026-27',
                  studentCount: 3,
                  classCount: 1,
                  staffCount: 1,
                  pendingVouchers: 0,
                ),
              ),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppSemanticColors.light]),
              home: const Scaffold(
                body: StudentProfileScreen(studentId: '4605'),
              ),
            ),
          ),
        );
        await pumpRealAsync(tester);

        expect(find.text('Active • Unenrolled'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('profile_mobile_enroll_in_class_btn')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Batch Voucher preview shows unenrolled warning banner linking to Unenrolled & Bulk Enroll',
      (tester) async {
        tester.view.physicalSize = const Size(1366, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final router = GoRouter(
          initialLocation: '/fees/vouchers',
          routes: [
            GoRoute(
              path: '/fees/vouchers',
              builder: (_, __) =>
                  const Scaffold(body: VoucherGenerationScreen()),
            ),
            GoRoute(
              path: '/students',
              builder: (_, state) =>
                  Text('Students:${state.uri.queryParameters['status'] ?? ''}'),
            ),
            GoRoute(
              path: '/students/enrollment/bulk',
              builder: (_, __) => const Text('BulkEnrollPage'),
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              clockProvider.overrideWithValue(() => DateTime(2026, 10, 1)),
              availableSessionsProvider.overrideWith(
                (ref) async => ['2026-27'],
              ),
              shellMetadataProvider.overrideWith(
                (ref) async => const ShellMetadata(
                  branchName: 'Test Campus',
                  branchAddress: 'Campus Road',
                  sessionYear: '2026-27',
                  studentCount: 3,
                  classCount: 1,
                  staffCount: 1,
                  pendingVouchers: 0,
                ),
              ),
              sessionProvider.overrideWith((ref) {
                final s = SessionNotifier();
                s.setSession(
                  const User(
                    id: 1,
                    name: 'Admin',
                    password: 'wr',
                    userLevel: 1,
                  ),
                  [1, 16, 17, 18, 19, 21],
                );
                return s;
              }),
              voucherBankListProvider.overrideWith(
                (ref) async => const [
                  BankOption(
                    bankInfoId: 1,
                    bankName: 'Askari Bank',
                    branch: 'Main',
                    acctNo: '4528',
                    isDefault: true,
                  ),
                ],
              ),
              allFeeParametersProvider.overrideWith(
                (ref) async => const [
                  FeeParamOption(
                    feeParamId: 2,
                    description: 'Tuition Fee',
                    maxFee: 1500.0,
                  ),
                ],
              ),
              voucherClassTariffsProvider.overrideWith(
                (ref, classId) async => const [
                  FeeHeadSummary(
                    feeParamId: 2,
                    description: 'Tuition Fee',
                    fee: 1500.0,
                  ),
                ],
              ),
            ],
            child: MaterialApp.router(
              theme: ThemeData(extensions: const [AppSemanticColors.light]),
              routerConfig: router,
            ),
          ),
        );
        await pumpRealAsync(tester);

        expect(
          find.byKey(const ValueKey('unenrolled_billing_warning_banner')),
          findsOneWidget,
        );
        expect(
          find.text(
            '1 active student is unenrolled for 2026-27 and excluded from billing.',
          ),
          findsOneWidget,
        );
        expect(find.text('View Unenrolled'), findsOneWidget);
        expect(find.text('Bulk Enroll'), findsOneWidget);

        await tester.tap(find.text('View Unenrolled'));
        await pumpRealAsync(tester, 2);
        expect(find.text('Students:Unenrolled'), findsOneWidget);
      },
    );
  });
}
