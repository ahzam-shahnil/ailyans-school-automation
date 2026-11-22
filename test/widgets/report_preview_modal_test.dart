import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';
import 'package:school_automation/core/utils/platform_compat.dart';
import 'package:school_automation/widgets/reports/report_definition.dart';
import 'package:school_automation/widgets/reports/report_preview_modal.dart';

ReportRequest _createTestRequest() => ReportRequest(
      type: ReportType.feeVoucher,
      titleOverride: 'Monthly Fee Vouchers',
      extraParams: const {
        'branchName': 'ByteWave High School',
        'branchAddress': '123 Main St',
        'bankName': 'Test Bank',
        'bankBranch': 'Main Branch',
        'bankAcctNo': '0001',
      },
      customBytesBuilder: () async =>
          Uint8List.fromList([0x25, 0x50, 0x44, 0x46]), // '%PDF'
    );

Future<void> _pumpModal(
  WidgetTester tester, {
  required Size size,
  bool isLegacy = false,
  bool simulateError = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: ElevatedButton(
              onPressed: () => ReportPreviewModal.show(
                ctx,
                request: _createTestRequest(),
                isLegacyWindowsOverride: isLegacy,
                debugSimulatePdfPreviewError: simulateError,
              ),
              child: const Text('Open Modal'),
            ),
          ),
        ),
      ),
    ),
  );

  await tester.tap(find.text('Open Modal'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  if (simulateError) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugIsLegacyWindowsOverride = false;
  });

  tearDown(() {
    debugIsLegacyWindowsOverride = null;
  });

  group('ReportPreviewModal Non-Legacy In-App Preview & Toolbar', () {
    const testSizes = [
      Size(360, 800),
      Size(390, 844),
      Size(414, 896),
      Size(1366, 768),
    ];

    for (final size in testSizes) {
      testWidgets(
        'Portrait/Landscape toggle and live PdfPreview render on non-legacy (${size.width.toInt()}x${size.height.toInt()})',
        (tester) async {
          await _pumpModal(tester, size: size, isLegacy: false);
          expect(tester.takeException(), isNull);

          // In-app live preview must render on non-legacy
          expect(find.byType(PdfPreview), findsOneWidget);

          // On desktop (>= 1024), orientation toggle must render
          final isDesktop = size.width >= 1024;
          if (isDesktop) {
            expect(
              find.byKey(const ValueKey('report_toolbar_orientation')),
              findsOneWidget,
            );
            expect(find.text('Portrait'), findsOneWidget);
            expect(find.text('Landscape'), findsOneWidget);
          }

          // Export PDF and Print buttons in toolbar on non-legacy desktop
          if (isDesktop) {
            expect(
              find.byKey(const ValueKey('report_toolbar_export')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('report_toolbar_print')),
              findsOneWidget,
            );
          }
        },
      );
    }
  });

  group('ReportPreviewModal Fallback Card on Render Failure', () {
    testWidgets('Fallback card renders with Open/Export PDF buttons on error', (
      tester,
    ) async {
      await _pumpModal(
        tester,
        size: const Size(1366, 768),
        isLegacy: false,
        simulateError: true,
      );

      final exception = tester.takeException();
      expect(exception, isNotNull);

      // Fallback message rendered
      expect(
        find.text(
          'In-app PDF preview could not be displayed. '
          'Use Export PDF or Open PDF to print from your PDF viewer.',
        ),
        findsOneWidget,
      );

      // Open PDF, Export PDF, Close buttons on fallback card
      expect(
        find.byKey(const ValueKey('report_legacy_open')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('report_legacy_export')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('report_legacy_close')),
        findsOneWidget,
      );

      // Tapping Close dismisses the modal
      await tester.tap(find.byKey(const ValueKey('report_legacy_close')));
      await tester.pumpAndSettle();
      expect(find.byType(ReportPreviewModal), findsNothing);
    });
  });
}
