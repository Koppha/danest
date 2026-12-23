import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/synced_test_database.dart';
import 'package:de_nest/core/escpos.dart';
import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/receipt_printer.dart';
import 'package:de_nest/data/local/receipt_repository.dart';

/// Printable text of an ESC/POS byte stream: control sequences dropped,
/// line feeds kept, so tests can assert on what lands on paper.
List<String> printedLines(List<int> bytes) {
  final out = <int>[];
  var i = 0;
  while (i < bytes.length) {
    final b = bytes[i];
    if (b == 0x1B || b == 0x1D) {
      // ESC @ is 2 bytes; every other command used here is 3.
      i += (b == 0x1B && bytes[i + 1] == 0x40) ? 2 : 3;
      continue;
    }
    out.add(b);
    i++;
  }
  return ascii.decode(out).split('\n').where((l) => l.isNotEmpty).toList();
}

class _FakeTransport implements PrinterTransport {
  bool permission = true;
  bool on = true;
  bool connected = false;
  bool connectSucceeds = true;
  int failWritesRemaining = 0;
  final connects = <String>[];
  final written = <List<int>>[];

  @override
  Future<bool> ensurePermission() async => permission;
  @override
  Future<bool> bluetoothOn() async => on;
  @override
  Future<List<PairedPrinter>> paired() async => const [PairedPrinter(name: 'MTP-II', address: 'AA:BB')];
  @override
  Future<bool> isConnected() async => connected;
  @override
  Future<bool> connect(String address) async {
    connects.add(address);
    connected = connectSucceeds;
    return connectSucceeds;
  }

  @override
  Future<void> disconnect() async => connected = false;
  @override
  Future<bool> write(List<int> bytes) async {
    if (failWritesRemaining > 0) {
      failWritesRemaining--;
      return false;
    }
    written.add(bytes);
    return true;
  }
}

void main() {
  group('EscPos', () {
    test('row right-aligns the value to the paper width', () {
      final p = EscPos(columns: 32)..row('TOTAL', 'M150.00');
      final line = printedLines(p.bytes).single;
      expect(line.length, 32);
      expect(line, startsWith('TOTAL'));
      expect(line, endsWith('M150.00'));
    });

    test('a label too long for one line wraps, value still on the last line', () {
      final p = EscPos(columns: 32)..row('Executive full valet with engine bay detailing', 'M950.00');
      final lines = printedLines(p.bytes);
      expect(lines.length, greaterThan(1));
      expect(lines.every((l) => l.length <= 32), isTrue);
      expect(lines.last, endsWith('M950.00'));
    });

    test('text wraps on word boundaries and splits over-long words', () {
      expect(EscPos.wrap('one two three four', 9), ['one two', 'three', 'four']);
      expect(EscPos.wrap('abcdefghijkl', 5), ['abcde', 'fghij', 'kl']);
    });

    test('non-ASCII is folded or replaced, never sent raw', () {
      expect(EscPos.toAscii('Café — Ntšoaná “VIP” 🚗'), 'Cafe - Ntsoana "VIP" ?');
    });

    test('large text wraps at half width (double-width characters)', () {
      final p = EscPos(columns: 32)..text('De Nest Car Wash and Valet Centre', large: true);
      expect(printedLines(p.bytes).every((l) => l.length <= 16), isTrue);
    });
  });

  group('buildReceiptBytes', () {
    final data = ReceiptData(
      receiptNumber: 'AB12CD34',
      paidAt: DateTime(2026, 12, 20, 14, 5),
      vehicleReg: 'A 123 BC',
      customerName: 'Thabo Mokoena',
      cashierName: 'Lerato',
      lines: [
        ReceiptLine(name: 'Standard Wash', qty: 1, unitPrice: 6000),
        ReceiptLine(name: 'Tyre shine', qty: 2, unitPrice: 1500),
      ],
      total: 9000,
      payments: [
        ReceiptPayment(method: 'WALLET', amount: 4000),
        ReceiptPayment(method: 'MOBILE_MONEY', amount: 5000, reference: 'MP123'),
      ],
      walletBalanceAfter: 1000,
      voided: false,
    );

    test('lists header, items, total, every payment, reference and wallet balance', () {
      const s = ReceiptSettings(headerLines: 'Main Road, Maseru\n+266 5000 0000', footer: 'Come again!');
      final text = printedLines(buildReceiptBytes(data, s)).join('\n');

      expect(text, contains('Main Road, Maseru'));
      expect(text, contains('AB12CD34'));
      expect(text, contains('A 123 BC'));
      expect(text, contains('Lerato'));
      expect(text, matches(RegExp(r'Standard Wash +M60\.00')));
      expect(text, matches(RegExp(r'2 x Tyre shine +M30\.00')));
      expect(text, matches(RegExp(r'TOTAL +M90\.00')));
      expect(text, matches(RegExp(r'Wallet +M40\.00')));
      expect(text, matches(RegExp(r'Mobile Money +M50\.00')));
      expect(text, contains('Ref: MP123'));
      expect(text, matches(RegExp(r'Wallet balance +M10\.00')));
      expect(text, contains('Come again!'));
      expect(text, isNot(contains('COPY')));
    });

    test('every line fits 58 mm and 80 mm paper', () {
      for (final mm in [58, 80]) {
        final s = ReceiptSettings(paperWidthMm: mm);
        expect(printedLines(buildReceiptBytes(data, s)).every((l) => l.length <= s.columns), isTrue, reason: '$mm mm');
      }
    });

    test('reprints say COPY; voided payments say VOIDED', () {
      const s = ReceiptSettings();
      expect(printedLines(buildReceiptBytes(data, s, copy: true)), contains(contains('COPY')));
      final voided = ReceiptData(
        receiptNumber: 'X',
        paidAt: DateTime(2026, 12, 20, 14, 5),
        vehicleReg: null,
        customerName: null,
        cashierName: null,
        lines: [],
        total: 0,
        payments: [],
        walletBalanceAfter: null,
        voided: true,
      );
      expect(printedLines(buildReceiptBytes(voided, s)), contains(contains('VOIDED')));
    });

    test('ends with a paper cut', () {
      final bytes = buildReceiptBytes(data, const ReceiptSettings());
      expect(bytes.sublist(bytes.length - 3), [0x1D, 0x56, 0x01]);
    });
  });

  group('ReceiptRepository', () {
    late AppDatabase db;
    late ReceiptRepository repo;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = openSyncedTestDatabase();
      repo = ReceiptRepository(db);
      await db.into(db.localUsers).insert(
            LocalUsersCompanion.insert(id: 'u-cashier', fullName: 'Lerato Cashier', username: 'lerato', passwordHash: 'x', role: 'ATTENDANT'),
          );
      await db.into(db.localCustomers).insert(LocalCustomersCompanion.insert(id: 'c1', branchId: 'main', fullName: 'Thabo', phone: '5000'));
      await db.into(db.localVehicles).insert(
            LocalVehiclesCompanion.insert(id: 'v1', customerId: 'c1', regNumberNormalized: 'A123BC', regNumberDisplay: 'A 123 BC'),
          );
      await db.into(db.localWashOrders).insert(LocalWashOrdersCompanion.insert(
            id: '0f1e2d3c-aaaa-bbbb-cccc-000000000001',
            branchId: 'main',
            vehicleId: 'v1',
            customerId: 'c1',
            status: 'COMPLETED',
            totalAmount: 7500,
            createdAt: DateTime(2026, 12, 20, 9),
          ));
      await db.into(db.localWashOrderItems).insert(LocalWashOrderItemsCompanion.insert(
            id: 'i-extra', washOrderId: '0f1e2d3c-aaaa-bbbb-cccc-000000000001', itemType: 'EXTRA', nameSnapshot: 'Wax', priceSnapshot: 1500));
      await db.into(db.localWashOrderItems).insert(LocalWashOrderItemsCompanion.insert(
            id: 'i-svc', washOrderId: '0f1e2d3c-aaaa-bbbb-cccc-000000000001', itemType: 'SERVICE', nameSnapshot: 'Standard Wash', priceSnapshot: 6000));
      await db.into(db.localPayments).insert(LocalPaymentsCompanion.insert(
            id: 'p1', washOrderId: '0f1e2d3c-aaaa-bbbb-cccc-000000000001', totalAmount: 7500, completedAt: DateTime(2026, 12, 20, 9, 30)));
      await db.into(db.localPaymentComponents).insert(
            LocalPaymentComponentsCompanion.insert(id: 'pc1', paymentId: 'p1', method: 'WALLET', amount: 7500),
          );
      await db.into(db.localPrepaidWalletLedger).insert(LocalPrepaidWalletLedgerCompanion.insert(
            id: 'l1',
            customerId: 'c1',
            entryType: 'DEBIT',
            amount: -7500,
            balanceAfter: 2500,
            createdById: 'u-cashier',
            clientEntryId: 'finish:0f1e2d3c-aaaa-bbbb-cccc-000000000001:wallet',
          ));
      await db.into(db.localWashStatusHistory).insert(LocalWashStatusHistoryCompanion.insert(
            id: 'h1', washOrderId: '0f1e2d3c-aaaa-bbbb-cccc-000000000001', fromStatus: const Value('READY'), toStatus: 'COMPLETED', changedById: 'u-cashier'));
    });

    tearDown(() => db.close());

    test('assembles the receipt from the wash, its payment, the cashier and the wallet ledger', () async {
      final r = await repo.forWashOrder('0f1e2d3c-aaaa-bbbb-cccc-000000000001');

      expect(r.receiptNumber, '0F1E2D3C');
      expect(r.vehicleReg, 'A 123 BC');
      expect(r.customerName, 'Thabo');
      expect(r.cashierName, 'Lerato Cashier');
      expect(r.lines.map((l) => l.name), ['Standard Wash', 'Wax'], reason: 'services before extras');
      expect(r.total, 7500);
      expect(r.payments.single.method, 'WALLET');
      expect(r.walletBalanceAfter, 2500);
      expect(r.voided, isFalse);

      final byPayment = await repo.forPayment('p1');
      expect(byPayment.receiptNumber, r.receiptNumber);
    });

    test('a wash with no payment has no receipt', () async {
      await expectLater(repo.forWashOrder('nope'), throwsA(isA<ReceiptNotFoundException>()));
    });

    test('settings round-trip, and clearing the printer removes it', () async {
      final store = ReceiptSettingsStore();
      await store.saveSettings(const ReceiptSettings(businessName: 'Koppha Wash', paperWidthMm: 80, printerAddress: 'AA:BB', printerName: 'MTP-II', autoPrint: true));
      final s = await store.settings();
      expect(s.businessName, 'Koppha Wash');
      expect(s.columns, 48);
      expect(s.printerName, 'MTP-II');
      expect(s.autoPrint, isTrue);

      await store.saveSettings(const ReceiptSettings());
      expect((await store.settings()).printerAddress, isNull);
    });
  });

  group('ReceiptPrinter', () {
    late AppDatabase db;
    late ReceiptRepository repo;
    late _FakeTransport transport;
    late ReceiptPrinter printer;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = openSyncedTestDatabase();
      repo = ReceiptRepository(db);
      transport = _FakeTransport();
      printer = ReceiptPrinter(repo, ReceiptSettingsStore(), transport);
    });

    tearDown(() => db.close());

    const s = ReceiptSettings(printerAddress: 'AA:BB', printerName: 'MTP-II');

    test('connects once and reuses the connection for the next receipt', () async {
      await printer.testPrint(s);
      await printer.testPrint(s);
      expect(transport.connects, ['AA:BB']);
      expect(transport.written, hasLength(2));
    });

    test('a dropped link gets one reconnect and the receipt still prints', () async {
      await printer.testPrint(s);
      transport.failWritesRemaining = 1;
      await printer.testPrint(s);
      expect(transport.connects, ['AA:BB', 'AA:BB']);
      expect(transport.written, hasLength(2));
    });

    test('clear errors for no printer, Bluetooth off, no permission and printer off', () async {
      await expectLater(printer.testPrint(const ReceiptSettings()), throwsA(isA<PrinterException>().having((e) => e.message, 'm', contains('No receipt printer'))));
      transport.on = false;
      await expectLater(printer.testPrint(s), throwsA(isA<PrinterException>().having((e) => e.message, 'm', contains('Bluetooth is off'))));
      transport
        ..on = true
        ..permission = false;
      await expectLater(printer.testPrint(s), throwsA(isA<PrinterException>().having((e) => e.message, 'm', contains('Nearby devices'))));
      transport
        ..permission = true
        ..connectSucceeds = false;
      await expectLater(printer.testPrint(s), throwsA(isA<PrinterException>().having((e) => e.message, 'm', contains('Could not connect to MTP-II'))));
      expect(transport.written, isEmpty);
    });

    test('switching to a different printer reconnects to the new one', () async {
      await printer.testPrint(s);
      await printer.testPrint(const ReceiptSettings(printerAddress: 'CC:DD', printerName: 'Other'));
      expect(transport.connects, ['AA:BB', 'CC:DD']);
    });
  });
}
