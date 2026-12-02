import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:school_automation/models/voucher_preview_row.dart';
import 'package:school_automation/screens/fees/voucher_generation_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-1 Commit 2 — generated-voucher save/lookup.
///
/// Guarantees that a voucher generated for `'October 2026'` (stored as
/// `'Oct-2026'` in `VoucharMas.ForMonth`) is found again when the print/share
/// path reloads generated vouchers, and that post-generation refreshes reach
/// every dependent screen without throwing.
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
    await DatabaseSeeder.seedFeeTariffsIfEmpty(db);
    await db.delete('VoucharDet');
    await db.delete('VoucharMas');
    DatabaseService.instance.setDatabase(db);
  });

  tearDown(() async {
    await db.close();
    DatabaseService.instance.setDatabase(null);
  });

  group('Generated voucher lookup', () {
    test(
      'reload matches the normalized ForMonth and ignores the raw label',
      () async {
        await db.rawInsert(
          'INSERT INTO Student_Class '
          '(Stu_RegID, ClassID, ClassSecID, ClassRollNo, SessionYr, Present, VGen) '
          "VALUES (4411, 13, 25, 1, '2026-27', 1, 'N')",
        );

        // What generation writes: the normalized storage label.
        await db.insert('VoucharMas', {
          'VoucherMasID': '2610-4411',
          'VDate': '2026-10-01',
          'Student_Class_StuRegID': 4411,
          'SubTotal': 1500,
          'ForMonth': 'Oct-2026',
          'ClassID': 13,
          'Remarks': '',
          'Discount': 0,
          'DueDate': '2026-10-10',
          'IsPaid': 'N',
          'SessionYr': '2026-27',
        });
        await db.insert('VoucharDet', {
          'VoucharDetID': 1,
          'VoucharMasID': '2610-4411',
          'feeParameterID': 2,
          'Amount': 1500,
          'Discount': 0,
        });

        // A legacy/raw label with the same prefix must never be matched.
        await db.insert('VoucharMas', {
          'VoucherMasID': '2610-4411-RAW',
          'VDate': '2026-10-01',
          'Student_Class_StuRegID': 4411,
          'SubTotal': 1500,
          'ForMonth': 'October 2026',
          'ClassID': 13,
          'Remarks': '',
          'Discount': 0,
          'DueDate': '2026-10-10',
          'IsPaid': 'N',
          'SessionYr': '2026-27',
        });

        final receipts = await loadGeneratedVouchersForFilters(
          db,
          VoucherGenFilters(
            sessionYr: '2026-27',
            billingMonth: 'October 2026',
            classId: 13,
          ),
        );

        expect(receipts.map((r) => r.voucherMasId), ['2610-4411']);
        expect(receipts.single.forMonth, 'Oct-2026');
        expect(receipts.single.stuRegId, 4411);
      },
    );
  });

  group('Post-generation refresh', () {
    test('invalidates the preview and does not throw', () async {
      var previewBuilds = 0;
      final container = ProviderContainer(
        overrides: [
          voucherGenPreviewProvider.overrideWith((ref) async {
            previewBuilds++;
            return const <VoucherPreviewRow>[];
          }),
        ],
      );
      addTearDown(container.dispose);

      final subscription = container.listen(
        voucherGenPreviewProvider,
        (_, __) {},
      );
      addTearDown(subscription.close);

      await container.read(voucherGenPreviewProvider.future);
      expect(previewBuilds, 1);

      container
          .read(voucherGenExecutionProvider.notifier)
          .debugRefreshGenerationDependents();

      await container.read(voucherGenPreviewProvider.future);
      expect(previewBuilds, 2);
    });
  });

  group('Billing month normalization', () {
    test('maps modern human labels to the stored MMM-yyyy form', () {
      expect(normalizeBillingMonthForStorage('October 2026'), 'Oct-2026');
      expect(normalizeBillingMonthForStorage('October-2026'), 'Oct-2026');
    });

    test('leaves legacy labels untouched', () {
      expect(normalizeBillingMonthForStorage('October 2017'), 'October 2017');
    });
  });
}
