import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:school_automation/core/db/database.dart';
import 'package:school_automation/core/db/migrations.dart';
import 'package:school_automation/core/db/seed_data.dart';
import 'package:school_automation/core/providers/voucher_generation_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Phase L-8b regression tests — opening arrears must NEVER overwrite an
/// existing voucher.
///
/// Live repro (issue #4777): an earlier build selected the CURRENT billing
/// month (2611) — which already carried a PAID voucher — and inserted with
/// replace semantics on the unique `VoucharMas.VoucherMasID` index,
/// silently clobbering `2611-4777` (SubTotal/Discount/VoucharDet) while the
/// existing FeeTransaction kept it Paid -> 101% realization. Data was
/// repaired manually; these tests lock the prevention in.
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
    await db.close();
  });

  Future<void> seedStudent(int stuRegId) async {
    await db.insert('Stu_Reg', {
      'Stu_RegID': stuRegId,
      'NameFirst': 'Test',
      'NameLast': 'Student$stuRegId',
      'F_Name': 'Father $stuRegId',
      'AdmInClass': 13,
      'AdmClass': 13,
      'DOAdmission': '2025-04-01',
      'Discount': 0,
      'VMDiscount': 0,
      'FullDiscount': 0,
      'Sex': 'Male',
    });
    await db.insert('Student_Class', {
      'Stu_RegID': stuRegId,
      'ClassID': 13,
      'ClassSecID': 25,
      'ClassRollNo': 1,
      'SessionYr': '2026-2027',
      'Present': 1,
      'VGen': 'Y',
    });
  }

  /// yyMM for [offset] months before December 2026 (2612), matching the
  /// helper's own DateTime month arithmetic.
  String priorYyMm(int offset) {
    final d = DateTime(2026, 12 - offset, 1);
    return '${(d.year % 100).toString().padLeft(2, '0')}'
        '${d.month.toString().padLeft(2, '0')}';
  }

  Future<void> seedVoucher(
    int stuRegId, {
    required String yyMm,
    required int subTotal,
    String isPaid = 'N',
    int discount = 0,
    int paidAmt = 0,
    String remarks = '',
    int? detId,
  }) async {
    final d = DateTime(
      2000 + int.parse(yyMm.substring(0, 2)),
      int.parse(yyMm.substring(2, 4)),
      1,
    );
    await db.insert('VoucharMas', {
      'VoucherMasID': '$yyMm-$stuRegId',
      'VDate': DateFormat('yyyy-MM-dd').format(d),
      'Student_Class_StuRegID': stuRegId,
      'SubTotal': subTotal,
      'ForMonth': DateFormat('MMM-yyyy').format(d),
      'ClassID': 13,
      'Remarks': remarks,
      'Discount': discount,
      'DueDate': DateFormat('yyyy-MM-dd').format(DateTime(d.year, d.month, 10)),
      'IsPaid': isPaid,
      'PaidAmt': paidAmt,
      if (isPaid == 'Y') 'PaidDate': DateFormat('yyyy-MM-dd').format(d),
      'SessionYr': '2026-2027',
    });
    if (detId != null) {
      await db.insert('VoucharDet', {
        'VoucharDetID': detId,
        'VoucharMasID': '$yyMm-$stuRegId',
        'feeParameterID': 2,
        'Amount': subTotal,
        'Discount': 0,
      });
    }
  }

  test('L-8b: opening arrears skips paid/prior months and lands on first free month without touching existing vouchers', () async {
    // Seed the #4777 incident shape: current month 2612 (unpaid), and
    // paid vouchers at 2611 / 2610 / 2609.
    await seedStudent(4777);
    await seedVoucher(4777, yyMm: '2612', subTotal: 2000, isPaid: 'N');
    await seedVoucher(
      4777,
      yyMm: '2611',
      subTotal: 2000,
      discount: 100,
      isPaid: 'Y',
      paidAmt: 1900,
      remarks: 'Original GFCF paid slip',
      detId: 47771,
    );
    await seedVoucher(
      4777,
      yyMm: '2610',
      subTotal: 2000,
      isPaid: 'Y',
      paidAmt: 2000,
      remarks: 'Oct slip',
      detId: 47772,
    );
    await seedVoucher(
      4777,
      yyMm: '2609',
      subTotal: 2000,
      isPaid: 'Y',
      paidAmt: 2000,
      remarks: 'Sep slip',
      detId: 47773,
    );

    final createdId = await createNonCashOpeningArrearsVoucher(
      db,
      stuRegId: 4777,
      amount: 500,
      remarks: 'GFCF',
      currentBillingMonth: 'December 2026',
    );
    expect(createdId, '2608-4777');

    // 2611-4777 must be 100% untouched.
    final paid2611 = (await db.query(
      'VoucharMas',
      where: 'VoucherMasID = ?',
      whereArgs: ['2611-4777'],
    )).single;
    expect(paid2611['SubTotal'], 2000);
    expect(paid2611['Discount'], 100);
    expect(paid2611['PaidAmt'], 1900);
    expect(paid2611['IsPaid'], 'Y');
    expect(paid2611['Remarks'], 'Original GFCF paid slip');

    // Its detail row must be untouched too.
    final det2611 = await db.query(
      'VoucharDet',
      where: 'VoucharMasID = ?',
      whereArgs: ['2611-4777'],
    );
    expect(det2611, hasLength(1));
    expect(det2611.single['feeParameterID'], 2);
    expect((det2611.single['Amount'] as num).toInt(), 2000);

    // New voucher lands on the first free prior month: 2608-4777.
    final opening = (await db.query(
      'VoucharMas',
      where: 'VoucherMasID = ?',
      whereArgs: ['2608-4777'],
    )).single;
    expect(opening['IsPaid'], 'N');
    expect((opening['SubTotal'] as num).toInt(), 500);
    expect((opening['PaidAmt'] as num?)?.toInt() ?? 0, 0);
    expect(opening['Remarks'], 'GFCF');

    final openingDet = await db.query(
      'VoucharDet',
      where: 'VoucharMasID = ?',
      whereArgs: ['2608-4777'],
    );
    expect(openingDet, hasLength(1));
    expect(openingDet.single['feeParameterID'], 9);
    expect((openingDet.single['Amount'] as num).toInt(), 500);

    // No cash movement: zero FeeTransaction rows for any of the student's
    // vouchers gained new rows and the new opening wrote none.
    final openingTx = await db.query(
      'FeeTransaction',
      where: 'VoucharNo = ?',
      whereArgs: ['2608-4777'],
    );
    expect(openingTx, isEmpty);
    final openingAdv = await db.query(
      'StuAdv',
      where: 'VoucherMasID = ?',
      whereArgs: ['2608-4777'],
    );
    expect(openingAdv, isEmpty);

    // Exactly one new master row was written (5 total for the student).
    final count = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM VoucharMas WHERE Student_Class_StuRegID = 4777",
    );
    expect((count.first['c'] as num).toInt(), 5);
  });

  test('L-8b: when every prior month within the bound is occupied the helper fails visibly and writes ZERO rows', () async {
    await seedStudent(4778);
    // Occupy ALL 24 prior months (2611 .. 2512) relative to December 2026.
    for (var offset = 1; offset <= 24; offset++) {
      await seedVoucher(
        4778,
        yyMm: priorYyMm(offset),
        subTotal: 1000,
        isPaid: 'N',
      );
    }
    final before = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM VoucharMas WHERE Student_Class_StuRegID = 4778",
    );
    expect((before.first['c'] as num).toInt(), 24);

    await expectLater(
      createNonCashOpeningArrearsVoucher(
        db,
        stuRegId: 4778,
        amount: 500,
        remarks: 'GFCF',
        currentBillingMonth: 'December 2026',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('No free billing month'),
        ),
      ),
    );

    // Zero writes: no new voucher, no detail row.
    final after = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM VoucharMas WHERE Student_Class_StuRegID = 4778",
    );
    expect((after.first['c'] as num).toInt(), 24);
    final detCount = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM VoucharDet WHERE VoucharMasID LIKE '%-4778'",
    );
    expect((detCount.first['c'] as num).toInt(), 0);
  });

  test('L-8b: student with no prior vouchers gets the opening at (current - 1) with the correct shape', () async {
    await seedStudent(4779);

    final createdId = await createNonCashOpeningArrearsVoucher(
      db,
      stuRegId: 4779,
      amount: 750,
      remarks: 'Legacy balance',
      currentBillingMonth: 'December 2026',
    );
    expect(createdId, '2611-4779');

    final mas = (await db.query(
      'VoucharMas',
      where: 'VoucherMasID = ?',
      whereArgs: ['2611-4779'],
    )).single;
    expect(mas['IsPaid'], 'N');
    expect((mas['SubTotal'] as num).toInt(), 750);
    expect((mas['Discount'] as num).toInt(), 0);
    expect((mas['PaidAmt'] as num?)?.toInt() ?? 0, 0);
    expect(mas['ForMonth'], 'Nov-2026');
    expect(mas['Remarks'], 'Legacy balance');
    expect(mas['SessionYr'], '2026-2027');
    expect(mas['ClassID'], 13);

    final det = await db.query(
      'VoucharDet',
      where: 'VoucharMasID = ?',
      whereArgs: ['2611-4779'],
    );
    expect(det, hasLength(1));
    expect(det.single['feeParameterID'], 9);
    expect((det.single['Amount'] as num).toInt(), 750);
    expect((det.single['Discount'] as num).toInt(), 0);

    expect(
      await db.query(
        'FeeTransaction',
        where: 'VoucharNo = ?',
        whereArgs: ['2611-4779'],
      ),
      isEmpty,
    );
  });
}
