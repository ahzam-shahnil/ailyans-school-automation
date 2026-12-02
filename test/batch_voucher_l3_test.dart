import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/providers/available_sessions_provider.dart';
import 'package:school_automation/core/providers/clock_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/providers/student_list_provider.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/models/school_class.dart';
import 'package:school_automation/models/voucher_preview_row.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';

void main() {
  Widget buildScreen({
    List<Override> extraOverrides = const [],
    DateTime? now,
  }) {
    final effectiveNow = now ?? DateTime(2026, 10, 1);
    return ProviderScope(
      key: UniqueKey(),
      overrides: [
        clockProvider.overrideWithValue(() => effectiveNow),
        availableSessionsProvider.overrideWith(
          (ref) async => ['2026-27', '2025-26'],
        ),
        shellMetadataProvider.overrideWith(
          (ref) async => const ShellMetadata(
            branchName: 'Test Branch',
            branchAddress: 'Test Address',
            sessionYear: '2026-27',
            studentCount: 2,
            classCount: 1,
            staffCount: 1,
            pendingVouchers: 0,
          ),
        ),
        classesProvider.overrideWith(
          (ref) async => [const SchoolClass(classId: 13, cName: 'Class 10')],
        ),
        sectionsProvider.overrideWith(
          (ref) async => [
            const ClassSec(classSecId: 1, classId: 13, secName: 'A'),
          ],
        ),
        voucherBankListProvider.overrideWith(
          (ref) async => [
            const BankOption(
              bankInfoId: 1,
              bankName: 'Askari Bank',
              branch: 'Main Branch',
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
            FeeParamOption(
              feeParamId: 3,
              description: 'Exam Fee',
              maxFee: 300.0,
            ),
            FeeParamOption(
              feeParamId: 7,
              description: 'Annual Charges',
              maxFee: 1200.0,
            ),
          ],
        ),
        voucherClassTariffsProvider(13).overrideWith(
          (ref) async => const [
            FeeHeadSummary(
              feeParamId: 2,
              description: 'Tuition Fee',
              fee: 1500.0,
            ),
            FeeHeadSummary(feeParamId: 3, description: 'Exam Fee', fee: 300.0),
            FeeHeadSummary(
              feeParamId: 7,
              description: 'Annual Charges',
              fee: 1200.0,
            ),
          ],
        ),
        voucherGenPreviewProvider.overrideWith(
          (ref) async => const [
            VoucherPreviewRow(
              stuRegId: 4411,
              studentName: 'Muhammad Ali Khan',
              subtotal: 3000,
              arrears: 500,
              discount: 0,
              netPayable: 3500,
              status: VoucherPreviewStatus.alreadyGenerated,
              voucherId: '2610-4411',
            ),
            VoucherPreviewRow(
              stuRegId: 4412,
              studentName: 'Sara Ahmed',
              subtotal: 3000,
              arrears: 0,
              discount: 0,
              netPayable: 3000,
              status: VoucherPreviewStatus.ready,
            ),
          ],
        ),
        ...extraOverrides,
      ],
      child: const MaterialApp(home: Scaffold(body: VoucherGenerationScreen())),
    );
  }

  Future<void> pumpAtSize(
    WidgetTester tester,
    Size size, {
    List<Override> extraOverrides = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildScreen(extraOverrides: extraOverrides));
    await tester.pumpAndSettle(const Duration(milliseconds: 300));
  }

  testWidgets(
    'Batch billing months are sorted yyMM DESC and keep explicit month',
    (tester) async {
      await pumpAtSize(tester, const Size(1366, 900));

      final dropdown = tester.widget<DropdownButton<String>>(
        find.byWidgetPredicate(
          (w) =>
              w is DropdownButton<String> &&
              (w.items?.any((item) => item.value == 'Oct-2026') ?? false),
        ),
      );
      final itemValues = dropdown.items!.map((e) => e.value).toList();
      expect(itemValues, [
        'Dec-2026',
        'Nov-2026',
        'Oct-2026',
        'Sep-2026',
        'Aug-2026',
        'Jul-2026',
        'Jun-2026',
        'May-2026',
        'Apr-2026',
        'Mar-2026',
        'Feb-2026',
        'Jan-2026',
      ]);
      expect(dropdown.value, 'Oct-2026');

      // Explicit / deep-linked billing month must not be overwritten on init.
      final explicitNotifier = VoucherGenFiltersNotifier()
        ..setBillingMonth('Sep-2025', explicit: true);
      await pumpAtSize(
        tester,
        const Size(1366, 900),
        extraOverrides: [
          voucherGenFiltersProvider.overrideWith((ref) => explicitNotifier),
        ],
      );
      final explicitDropdown = tester.widget<DropdownButton<String>>(
        find.byWidgetPredicate(
          (w) =>
              w is DropdownButton<String> &&
              (w.items?.any((item) => item.value == 'Sep-2025') ?? false),
        ),
      );
      expect(explicitDropdown.value, 'Sep-2025');
      expect(
        explicitDropdown.items!.map((e) => e.value).toList(),
        contains('Dec-2025'),
      );
      expect(explicitDropdown.items!.first.value, 'Dec-2025');
      expect(explicitDropdown.items!.last.value, 'Jan-2025');
    },
  );

  testWidgets(
    'Fee structure starts expanded with zero duplicate fee head rows',
    (tester) async {
      await pumpAtSize(tester, const Size(1366, 900));

      final checklist = find.byKey(const Key('fee_parameters_checklist'));
      expect(checklist, findsOneWidget);
      expect(
        find.descendant(
          of: checklist,
          matching: find.textContaining('Late Fine (Rs.)'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: checklist, matching: find.text('Tuition Fee')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: checklist, matching: find.text('Exam Fee')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: checklist, matching: find.text('Annual Charges')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Action buttons sit on one row at 1366px and zero RenderFlex overflow across 360/390/414/1024/1366',
    (tester) async {
      await pumpAtSize(tester, const Size(1366, 900));
      expect(tester.takeException(), isNull);

      final printBtn = find.byKey(const Key('print_generated_vouchers_btn'));
      final deleteBtn = find.byKey(const Key('delete_generated_vouchers_btn'));
      final regenBtn = find.byKey(const Key('regenerate_unpaid_vouchers_btn'));
      final recalcBtn = find.byKey(const Key('recalculate_arrears_btn'));

      expect(printBtn, findsOneWidget);
      expect(deleteBtn, findsOneWidget);
      expect(regenBtn, findsOneWidget);
      expect(recalcBtn, findsOneWidget);

      final yPrint = tester.getCenter(printBtn).dy;
      expect(
        tester.getCenter(deleteBtn).dy,
        moreOrLessEquals(yPrint, epsilon: 1.0),
      );
      expect(
        tester.getCenter(regenBtn).dy,
        moreOrLessEquals(yPrint, epsilon: 1.0),
      );
      expect(
        tester.getCenter(recalcBtn).dy,
        moreOrLessEquals(yPrint, epsilon: 1.0),
      );

      for (final size in const [
        Size(1024, 768),
        Size(414, 896),
        Size(390, 844),
        Size(360, 800),
      ]) {
        await pumpAtSize(tester, size);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Zero RenderFlex overflow expected at $size',
        );
      }
    },
  );
}
