import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/available_sessions_provider.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/session_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/core/theme/app_semantic_colors.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/models/user.dart';
import 'package:school_automation/models/voucher_preview_row.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:school_automation/widgets/shell/app_shell.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    DatabaseService.instance.setDatabase(null);
    if (db.isOpen) await db.close();
  });

  Future<void> pumpCompactLayout(
    WidgetTester tester,
    Size viewport, {
    Brightness brightness = Brightness.light,
  }) async {
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final router = GoRouter(
      initialLocation: '/fees/vouchers',
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/fees/vouchers',
              builder: (_, __) => const VoucherGenerationScreen(),
            ),
            GoRoute(
              path: '/fees/receipts',
              builder: (_, __) => const SizedBox.shrink(),
            ),
            GoRoute(
              path: '/fees/ledger',
              builder: (_, __) => const SizedBox.shrink(),
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        key: ValueKey('${viewport.width}x${viewport.height}_$brightness'),
        overrides: [
          clockProvider.overrideWithValue(() => DateTime(2026, 10, 1)),
          availableSessionsProvider.overrideWith((ref) async => ['2026-27']),
          shellMetadataProvider.overrideWith(
            (ref) async => const ShellMetadata(
              branchName: 'Test School',
              branchAddress: 'Campus Road',
              sessionYear: '2026-27',
              studentCount: 71,
              classCount: 10,
              staffCount: 8,
              pendingVouchers: 0,
            ),
          ),
          sessionProvider.overrideWith((ref) {
            final s = SessionNotifier();
            s.setSession(
              const User(id: 1, name: 'Admin', password: 'wr', userLevel: 1),
              [1, 16, 17, 18, 19, 21],
            );
            return s;
          }),
          classesProvider.overrideWith(
            (ref) async => const [SchoolClass(classId: 10, cName: 'Class 10')],
          ),
          sectionsProvider.overrideWith(
            (ref) async => const [
              ClassSec(classSecId: 1, classId: 10, secName: 'A'),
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
          voucherGenPreviewProvider.overrideWith(
            (ref) async => List.generate(
              71,
              (i) => VoucherPreviewRow(
                stuRegId: 1000 + i,
                studentName: 'Student ${i + 1}',
                subtotal: 1500,
                arrears: 0,
                discount: 0,
                netPayable: 1500,
                status: VoucherPreviewStatus.ready,
                voucherId: '2610-${1000 + i}',
              ),
            ),
          ),
        ],
        child: MaterialApp.router(
          theme: ThemeData(
            brightness: brightness,
            extensions: [
              brightness == Brightness.dark
                  ? AppSemanticColors.dark
                  : AppSemanticColors.light,
            ],
          ),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final size in const [Size(1280, 720), Size(1366, 768)]) {
    testWidgets(
      'VoucherGenerationScreen at ${size.width.toInt()}x${size.height.toInt()} compacts header, top-aligns right column, and places Collect Fee beside Re-calculate and View Full Ledger',
      (tester) async {
        await pumpCompactLayout(tester, size);
        expect(tester.takeException(), isNull);

        // Redundant top-header pill & sub-breadcrumb removed
        expect(find.text('71 Eligible Students'), findsNothing);
        expect(
          find.textContaining('Home  >  Fees  >  Monthly Voucher Generation'),
          findsNothing,
        );

        // Eligible count remains in the KPI card
        expect(find.text('Eligible Students'), findsOneWidget);
        expect(find.text('71 students'), findsOneWidget);

        // Title and Right Column Header start at the top of the workspace row
        final titleFinder = find.text('Monthly Voucher Generation Engine');
        final rightHeaderFinder = find.text(
          'Cohort Billing Audit & Ledger Preview',
        );
        expect(titleFinder, findsOneWidget);
        expect(rightHeaderFinder, findsOneWidget);

        final titleTop = tester.getTopLeft(titleFinder).dy;
        final rightTop = tester.getTopLeft(rightHeaderFinder).dy;
        // Right pane starts flush with (or slightly higher than) the left title text
        expect(rightTop, lessThanOrEqualTo(titleTop + 12.0));

        // Right-column action row contains Re-calculate, Collect Fee, and View Full Ledger
        final recalcBtn = find.byKey(const Key('preview_recalculate_btn'));
        final collectBtn = find.byKey(const Key('preview_collect_fee_btn'));
        final ledgerBtn = find.byKey(const Key('preview_view_full_ledger_btn'));

        expect(recalcBtn, findsOneWidget);
        expect(collectBtn, findsOneWidget);
        expect(ledgerBtn, findsOneWidget);

        // All three buttons are visible on a single row inside the viewport
        final recalcRect = tester.getRect(recalcBtn);
        final collectRect = tester.getRect(collectBtn);
        final ledgerRect = tester.getRect(ledgerBtn);

        expect(
          collectRect.center.dy,
          moreOrLessEquals(recalcRect.center.dy, epsilon: 1.5),
        );
        expect(
          ledgerRect.center.dy,
          moreOrLessEquals(recalcRect.center.dy, epsilon: 1.5),
        );
        expect(recalcRect.right, lessThanOrEqualTo(collectRect.left));
        expect(collectRect.right, lessThanOrEqualTo(ledgerRect.left));
        expect(ledgerRect.right, lessThanOrEqualTo(size.width));
      },
    );
  }
}
