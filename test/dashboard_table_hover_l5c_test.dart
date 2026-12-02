import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:school_automation/core/providers/dashboard_metrics_provider.dart';
import 'package:school_automation/core/providers/shell_metadata_provider.dart';
import 'package:school_automation/core/theme/app_semantic_colors.dart';
import 'package:school_automation/screens/dashboard/dashboard_screen.dart';

void main() {
  const testMetrics = DashboardMetrics(
    attendancePercent: 90.0,
    presentCount: 90,
    absentCount: 8,
    leaveCount: 2,
    totalStudents: 100,
    monthlyCollected: 50000,
    monthlyExpected: 100000,
    collectionPace: 50,
    activeEnrollment: 100,
    classCount: 3,
    sectionCount: 3,
    pendingVouchers: 5,
    outstandingAmount: 15000,
    recentPayments: [
      RecentPaymentItem(
        submissionDate: '2026-10-20 11:05:00',
        voucherNo: '2610-1001',
        paidAmount: 2500,
        stuRegId: 1001,
        studentName: 'Ali Khan',
      ),
      RecentPaymentItem(
        submissionDate: '2026-10-20 10:30:00',
        voucherNo: '2610-1002',
        paidAmount: 3000,
        stuRegId: 1002,
        studentName: 'Sara Raza',
      ),
      RecentPaymentItem(
        submissionDate: '2026-10-20 09:45:00',
        voucherNo: '2610-1003',
        paidAmount: 2000,
        stuRegId: 1003,
        studentName: 'Bilal Tariq',
      ),
    ],
    classStrength: [
      ClassStrengthItem(
        className: 'Class 1-A',
        enrolled: 30,
        unpaid: 2,
        outstanding: 5000,
      ),
      ClassStrengthItem(
        className: 'Class 2-A',
        enrolled: 35,
        unpaid: 1,
        outstanding: 3000,
      ),
      ClassStrengthItem(
        className: 'Class 3-A',
        enrolled: 35,
        unpaid: 2,
        outstanding: 7000,
      ),
    ],
  );

  const testShellMeta = ShellMetadata(
    branchName: 'Test School',
    branchAddress: 'Campus Road',
    sessionYear: '2026-27',
    studentCount: 100,
    classCount: 3,
    staffCount: 10,
    pendingVouchers: 5,
  );

  Color? rowCellBgColor(WidgetTester tester, String tableId, int row) {
    final cellFinder = find.byKey(ValueKey('${tableId}_cell_${row}_0'));
    expect(cellFinder, findsOneWidget);
    final containerFinder = find.descendant(
      of: cellFinder,
      matching: find.byType(Container),
    );
    final container = tester.widget<Container>(containerFinder.first);
    return (container.decoration as BoxDecoration?)?.color;
  }

  void expectSingleHighlightedRow({
    required WidgetTester tester,
    required Color hoverColor,
    int? recentPaymentsHoveredRow,
    int? classStrengthHoveredRow,
  }) {
    for (int r = 0; r < 3; r++) {
      final expectedRecent = recentPaymentsHoveredRow == r
          ? hoverColor
          : Colors.transparent;
      expect(
        rowCellBgColor(tester, 'recent_payments', r),
        equals(expectedRecent),
        reason:
            'recent_payments row $r mismatch (expected hovered=$recentPaymentsHoveredRow)',
      );

      final expectedClass = classStrengthHoveredRow == r
          ? hoverColor
          : Colors.transparent;
      expect(
        rowCellBgColor(tester, 'class_strength', r),
        equals(expectedClass),
        reason:
            'class_strength row $r mismatch (expected hovered=$classStrengthHoveredRow)',
      );
    }
  }

  testWidgets(
    'Dashboard tables highlight strictly one row at a time on hover and isolate tables',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final router = GoRouter(
        initialLocation: '/dashboard',
        routes: [
          GoRoute(
            path: '/dashboard',
            builder: (_, __) => const DashboardScreen(),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dashboardMetricsProvider.overrideWith(
              (_) => Future.value(testMetrics),
            ),
            shellMetadataProvider.overrideWith(
              (_) => Future.value(testShellMeta),
            ),
          ],
          child: MaterialApp.router(
            theme: ThemeData(extensions: const [AppSemanticColors.light]),
            routerConfig: router,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final hoverColor = AppSemanticColors.light.surfaceSunken;

      // Baseline: no row highlighted in either table
      expectSingleHighlightedRow(tester: tester, hoverColor: hoverColor);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);

      // 1. Recent Fee Payments Feed: Row 0 -> Row 1 (immediate 1-frame check) -> Exit
      await gesture.moveTo(
        tester.getCenter(
          find.byKey(const ValueKey('recent_payments_cell_0_0')),
        ),
      );
      await tester.pump();
      expectSingleHighlightedRow(
        tester: tester,
        hoverColor: hoverColor,
        recentPaymentsHoveredRow: 0,
      );

      await gesture.moveTo(
        tester.getCenter(
          find.byKey(const ValueKey('recent_payments_cell_1_0')),
        ),
      );
      await tester.pump();
      // Immediately (zero 120ms linger): ONLY Row 1 is highlighted; Row 0 is cleared.
      expectSingleHighlightedRow(
        tester: tester,
        hoverColor: hoverColor,
        recentPaymentsHoveredRow: 1,
      );

      await gesture.moveTo(Offset.zero);
      await tester.pump();
      expectSingleHighlightedRow(tester: tester, hoverColor: hoverColor);

      // 2. Class Strength & Defaulters: Row 0 -> Row 1 -> Exit (isolated from Recent)
      await gesture.moveTo(
        tester.getCenter(find.byKey(const ValueKey('class_strength_cell_0_0'))),
      );
      await tester.pump();
      expectSingleHighlightedRow(
        tester: tester,
        hoverColor: hoverColor,
        classStrengthHoveredRow: 0,
      );

      await gesture.moveTo(
        tester.getCenter(find.byKey(const ValueKey('class_strength_cell_1_0'))),
      );
      await tester.pump();
      expectSingleHighlightedRow(
        tester: tester,
        hoverColor: hoverColor,
        classStrengthHoveredRow: 1,
      );

      await gesture.moveTo(Offset.zero);
      await tester.pump();
      expectSingleHighlightedRow(tester: tester, hoverColor: hoverColor);
    },
  );
}
