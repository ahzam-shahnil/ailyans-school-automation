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

Future<void> _pumpLegacyModal(
  WidgetTester tester, {
  required Size size,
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
                isLegacyWindowsOverride: true,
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
    debugIsLegacyWindowsOverride = true;
  });

  tearDown(() {
    debugIsLegacyWindowsOverride = null;
  });

  group('ReportPreviewModal Live Preview on Windows 8.1', () {
    const testSizes = [
      Size(360, 800), // Mobile narrow
      Size(390, 844), // Mobile standard
      Size(414, 896), // Mobile large
      Size(1366, 768), // Desktop standard
    ];

    for (final size in testSizes) {
      testWidgets(
        'PdfPreview and toolbar controls render with zero overflow on Windows 8.1 at ${size.width.toInt()}x${size.height.toInt()}',
        (WidgetTester tester) async {
          await _pumpLegacyModal(tester, size: size);

          expect(tester.takeException(), isNull);

          // 1. In-app PdfPreview must ALWAYS be mounted on Windows 8.1
          expect(find.byType(PdfPreview), findsOneWidget);

          // 2. Fallback error card must NOT be displayed when preview succeeds
          expect(
            find.text(
              'In-app PDF preview could not be displayed. '
              'Use Export PDF or Open PDF to print from your PDF viewer.',
            ),
            findsNothing,
          );

          // 3. Orientation toggle must render on desktop (>=1024)
          final isDesktop = size.width >= 1024;
          final orientationToggle =
              find.byKey(const ValueKey('report_toolbar_orientation'));
          if (isDesktop) {
            expect(
              orientationToggle,
              findsOneWidget,
              reason: 'Orientation toggle must be visible on Windows 8.1 desktop',
            );
            expect(find.text('Portrait'), findsOneWidget);
            expect(find.text('Landscape'), findsOneWidget);
          }

          // 4. Export PDF and Open PDF must remain available in the toolbar
          final openBtn = find.byKey(const ValueKey('report_toolbar_open'));
          expect(
            openBtn,
            findsOneWidget,
            reason: 'Open PDF button must remain in toolbar on Windows 8.1',
          );

          if (isDesktop) {
            final exportBtn =
                find.byKey(const ValueKey('report_toolbar_export'));
            expect(
              exportBtn,
              findsOneWidget,
              reason: 'Export PDF button must remain in toolbar on Windows 8.1',
            );
          }

          // 5. Close button must be present in toolbar
          final closeBtn = find.byKey(const ValueKey('report_toolbar_close'));
          expect(closeBtn, findsOneWidget);

          // 6. Viewport containment
          if (isDesktop) {
            await tester.ensureVisible(openBtn);
            await tester.pump();
          }
          final viewport = Rect.fromLTWH(0, 0, size.width, size.height);
          final openRect = tester.getRect(openBtn);
          final closeRect = tester.getRect(closeBtn);

          expect(
            viewport.contains(openRect.topLeft) &&
                viewport.contains(openRect.bottomRight),
            isTrue,
            reason: 'Open PDF button must be fully inside viewport at $size',
          );
          expect(
            viewport.contains(closeRect.topLeft) &&
                viewport.contains(closeRect.bottomRight),
            isTrue,
            reason: 'Close button must be fully inside viewport at $size',
          );
        },
      );
    }

    testWidgets('Close button in toolbar dismisses the modal on Windows 8.1', (
      tester,
    ) async {
      await _pumpLegacyModal(tester, size: const Size(1366, 768));

      expect(find.byType(ReportPreviewModal), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('report_toolbar_close')));
      await tester.pumpAndSettle();

      expect(find.byType(ReportPreviewModal), findsNothing);
    });
  });

  group('ReportPreviewModal Fallback Card on Render Error', () {
    const testSizes = [
      Size(360, 800),
      Size(390, 844),
      Size(414, 896),
      Size(1366, 768),
    ];

    for (final size in testSizes) {
      testWidgets(
        'Fallback card renders with zero overflow on error at ${size.width.toInt()}x${size.height.toInt()}',
        (WidgetTester tester) async {
          await _pumpLegacyModal(tester, size: size, simulateError: true);

          final exception = tester.takeException();
          expect(exception, isNotNull);

          // 1. Fallback message must be visible
          expect(
            find.text(
              'In-app PDF preview could not be displayed. '
              'Use Export PDF or Open PDF to print from your PDF viewer.',
            ),
            findsOneWidget,
          );

          // 2. Open PDF, Export PDF, and Close buttons on fallback card
          final openBtn = find.byKey(const ValueKey('report_legacy_open'));
          final exportBtn = find.byKey(const ValueKey('report_legacy_export'));
          final closeBtn = find.byKey(const ValueKey('report_legacy_close'));

          expect(openBtn, findsOneWidget);
          expect(exportBtn, findsOneWidget);
          expect(closeBtn, findsOneWidget);

          // 3. Containment
          final viewport = Rect.fromLTWH(0, 0, size.width, size.height);
          final openRect = tester.getRect(openBtn);
          final exportRect = tester.getRect(exportBtn);
          final closeRect = tester.getRect(closeBtn);

          expect(
            viewport.contains(openRect.topLeft) &&
                viewport.contains(openRect.bottomRight),
            isTrue,
          );
          expect(
            viewport.contains(exportRect.topLeft) &&
                viewport.contains(exportRect.bottomRight),
            isTrue,
          );
          expect(
            viewport.contains(closeRect.topLeft) &&
                viewport.contains(closeRect.bottomRight),
            isTrue,
          );
        },
      );
    }

    testWidgets('Close button on fallback card dismisses the modal', (
      tester,
    ) async {
      await _pumpLegacyModal(
        tester,
        size: const Size(1366, 768),
        simulateError: true,
      );

      tester.takeException();

      expect(find.byType(ReportPreviewModal), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('report_legacy_close')));
      await tester.pumpAndSettle();

      expect(find.byType(ReportPreviewModal), findsNothing);
    });
  });
}
