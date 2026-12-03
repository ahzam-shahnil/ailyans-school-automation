import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/available_sessions_provider.dart';
import 'package:school_automation/core/providers/bulk_enrollment_provider.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/global_search_provider.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/student_profile_provider.dart';
import 'package:school_automation/core/providers/student_registration_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/core/sync/sync_provider.dart';
import 'package:school_automation/core/theme/app_semantic_colors.dart';
import 'package:school_automation/core/utils/student_status_resolver.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;
  late int class10Id;
  late int class10SecId;

  Future<void> seedFixture() async {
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

    final cRow = (await db.query('Class', where: 'ClassID = 10')).first;
    final sRow = (await db.query(
      'ClassSec',
      where: 'ClassID = 10',
      limit: 1,
    )).first;
    class10Id = cRow['ClassID'] as int;
    class10SecId = sRow['ClassSecID'] as int;

    // #4605: Unenrolled active student (only 2025-26 Present=1, no 2026-27 row)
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

    // #4607: Currently enrolled in 2026-27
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
    await tester.pump(const Duration(milliseconds: 150));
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
    await seedFixture();
  });

  tearDown(() async {
    DatabaseService.instance.setDatabase(null);
    if (db.isOpen) await db.close();
  });

  group('Phase L-6 Commit 2 — Reactive Single-Voucher Refresh', () {
    test('Bulk enrollment & new admission submitter bump dbDataVersionProvider and invalidate dependents', () async {
      final container = ProviderContainer(
        overrides: [
          shellMetadataProvider.overrideWith(
            (ref) async => const ShellMetadata(
              branchName: 'Test Campus',
              branchAddress: 'Campus Road',
              sessionYear: '2026-27',
              studentCount: 2,
              classCount: 1,
              staffCount: 1,
              pendingVouchers: 0,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Prime watchers on active 2026-27 session
      container
          .read(voucherGenFiltersProvider.notifier)
          .setSessionYr('2026-27');
      expect(
        await container.read(unenrolledActiveStudentsCountProvider.future),
        1,
      );
      final v0 = container.read(dbDataVersionProvider);

      // 1. Bulk enroll #4605 -> bumps version + clears unenrolled count
      final bulkNotifier = container.read(bulkEnrollmentProvider.notifier);
      final (ok, _) = await bulkNotifier.enrollStudent(
        regIdText: '4605',
        rollNoText: '2',
        overrideClassId: class10Id,
        overrideClassSecId: class10SecId,
        overrideSessionYr: '2026-27',
        reloadBulkRoster: false,
      );
      expect(ok, isTrue);

      final v1 = container.read(dbDataVersionProvider);
      expect(v1, greaterThan(v0));
      expect(
        await container.read(unenrolledActiveStudentsCountProvider.future),
        0,
      );
      final p4605 = await container.read(studentProfileProvider(4605).future);
      expect(p4605.schoolStatus, StudentSchoolStatus.active);

      final searchHits = await container.read(
        globalSearchProvider('4605').future,
      );
      expect(
        searchHits.students.single.schoolStatus,
        StudentSchoolStatus.active,
      );

      // 2. New admission submitter -> bumps dbDataVersionProvider too
      final submit = container.read(studentAdmissionSubmitterProvider);
      final newRegId = await submit(
        WizardDraft(
          nameFirst: 'Fresh',
          nameLast: 'Admission',
          fName: 'Farooq',
          mobile1: '03001112233',
          admInClass: class10Id,
          classSecId: class10SecId,
          doAdmission: DateTime(2026, 4, 1),
        ),
        sessionYr: '2026-27',
      );
      expect(newRegId, greaterThan(0));
      expect(container.read(dbDataVersionProvider), greaterThan(v1));

      // 3. Single voucher search now returns #4605, #4607, and newly admitted student
      final singleRows = await searchStudentsForSingleVoucher(
        sessionYr: '2026-27',
        billingMonth: 'October 2026',
      );
      expect(
        singleRows.map((r) => r.stuRegId),
        containsAll(<int>[4605, 4607, newRegId]),
      );
    });

    testWidgets(
      'Single Voucher workspace auto-reloads on dbDataVersionProvider bump and manual Refresh works without overflow at 360x800 & 1366x768',
      (tester) async {
        for (final viewport in const [Size(1366, 768), Size(360, 800)]) {
          tester.view.physicalSize = viewport;
          tester.view.devicePixelRatio = 1.0;

          final filtersNotifier =
              VoucherGenFiltersNotifier(
                  initialSessionYr: '2026-27',
                  sessionResolved: true,
                )
                ..setBillingMonth('Oct-2026', explicit: true)
                ..setMode('single');

          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('single_refresh_${viewport.width}'),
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
                    studentCount: 2,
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
                classesProvider.overrideWith(
                  (ref) async => [
                    SchoolClass(classId: class10Id, cName: 'Class 10'),
                  ],
                ),
                sectionsProvider.overrideWith(
                  (ref) async => [
                    ClassSec(
                      classSecId: class10SecId,
                      classId: class10Id,
                      secName: 'A',
                    ),
                  ],
                ),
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
                voucherGenPreviewProvider.overrideWith((ref) async => const []),
                voucherClassTariffsProvider.overrideWith(
                  (ref, classId) async => const [],
                ),
                allFeeParametersProvider.overrideWith((ref) async => const []),
                voucherGenFiltersProvider.overrideWith(
                  (ref) => filtersNotifier,
                ),
              ],
              child: MaterialApp(
                theme: ThemeData(extensions: const [AppSemanticColors.light]),
                home: const Scaffold(body: VoucherGenerationScreen()),
              ),
            ),
          );
          await pumpRealAsync(tester);

          expect(
            find.byKey(const ValueKey('single_voucher_refresh_btn')),
            findsOneWidget,
          );
          expect(find.text('Enrolled Regular'), findsOneWidget);

          if (viewport.width == 1366) {
            expect(find.text('Unenrolled Scholar'), findsNothing);

            // Enroll #4605 using BulkEnrollmentNotifier inside the active tree
            final container = ProviderScope.containerOf(
              tester.element(
                find.byKey(const ValueKey('single_voucher_refresh_btn')),
              ),
            );
            await tester.runAsync(() async {
              final (ok, _) = await container
                  .read(bulkEnrollmentProvider.notifier)
                  .enrollStudent(
                    regIdText: '4605',
                    rollNoText: '2',
                    overrideClassId: class10Id,
                    overrideClassSecId: class10SecId,
                    overrideSessionYr: '2026-27',
                    reloadBulkRoster: false,
                  );
              expect(ok, isTrue);
            });
            await pumpRealAsync(tester);

            // Reactive reload automatically surfaces #4605 without leaving page!
            expect(find.text('Unenrolled Scholar'), findsOneWidget);

            // Direct out-of-band DB insert (#4608) + tapping manual Refresh button
            await tester.runAsync(() async {
              await db.insert('Stu_Reg', {
                'Stu_RegID': 4608,
                'NameFirst': 'Manual',
                'NameMiddle': null,
                'NameLast': 'Refreshed',
                'F_Name': 'Imran',
                'DOAdmission': '2026-04-01',
                'FullDiscount': 0,
              });
              await db.insert('Student_Class', {
                'Stu_RegID': 4608,
                'ClassID': class10Id,
                'ClassSecID': class10SecId,
                'ClassRollNo': 3,
                'SessionYr': '2026-27',
                'Present': 1,
              });
            });
            await tester.tap(
              find.byKey(const ValueKey('single_voucher_refresh_btn')),
            );
            await pumpRealAsync(tester);

            expect(find.text('Manual Refreshed'), findsOneWidget);
          }

          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        }
      },
    );
  });
}
