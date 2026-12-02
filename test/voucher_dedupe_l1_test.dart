import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';

/// Phase L-1 Commit 3 — fee-head dedupe.
///
/// Legacy/imported `Cls_Param_Fee` data can carry more than one row for the
/// same `FeeParamID`. Every generation and UI path must collapse those rows
/// before summing tariffs or inserting `VoucharDet`, otherwise the head is
/// billed twice and the voucher carries duplicate detail lines.
void main() {
  group('dedupeTariffsByFeeParamId', () {
    test('keeps only the first row per FeeParamID', () {
      final rows = <Map<String, dynamic>>[
        {'FeeParamID': 2, 'Fee': 1500.0},
        {'FeeParamID': 2, 'Fee': 1500.0},
        {'FeeParamID': 3, 'Fee': 300.0},
        {'FeeParamID': 3, 'Fee': 300.0},
        {'FeeParamID': 7, 'Fee': 120.0},
      ];

      final deduped = dedupeTariffsByFeeParamId(rows);

      expect(deduped.map((r) => r['FeeParamID']), [2, 3, 7]);
      final subtotal = deduped.fold<int>(
        0,
        (sum, r) => sum + (r['Fee'] as num).toInt(),
      );
      expect(subtotal, 1920);
    });

    test('first row wins when duplicate fees differ', () {
      final deduped = dedupeTariffsByFeeParamId(const <Map<String, dynamic>>[
        {'FeeParamID': 2, 'Fee': 1500.0},
        {'FeeParamID': 2, 'Fee': 999.0},
      ]);

      expect(deduped, hasLength(1));
      expect(deduped.single['Fee'], 1500.0);
    });

    test('skips rows without a FeeParamID', () {
      final deduped = dedupeTariffsByFeeParamId(const <Map<String, dynamic>>[
        {'Fee': 1500.0},
        {'FeeParamID': null, 'Fee': 300.0},
        {'FeeParamID': 7, 'Fee': 120.0},
      ]);

      expect(deduped.map((r) => r['FeeParamID']), [7]);
    });

    test('preserves order and an already-unique list', () {
      final deduped = dedupeTariffsByFeeParamId(const <Map<String, dynamic>>[
        {'FeeParamID': 7, 'Fee': 120.0},
        {'FeeParamID': 2, 'Fee': 1500.0},
        {'FeeParamID': 3, 'Fee': 300.0},
      ]);

      expect(deduped.map((r) => r['FeeParamID']), [7, 2, 3]);
    });
  });
}
