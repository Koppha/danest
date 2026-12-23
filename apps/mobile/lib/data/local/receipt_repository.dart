import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/escpos.dart';
import '../../core/money.dart';
import 'app_database.dart';
import 'database_provider.dart';
import 'reports_repository.dart' show paymentMethodLabels;

class ReceiptLine {
  final String name;
  final int qty;
  final int unitPrice; // cents
  const ReceiptLine({required this.name, required this.qty, required this.unitPrice});
  int get total => qty * unitPrice;
}

class ReceiptPayment {
  final String method;
  final int amount; // cents
  final String? reference;
  const ReceiptPayment({required this.method, required this.amount, this.reference});
}

class ReceiptData {
  final String receiptNumber;
  final DateTime paidAt;
  final String? vehicleReg;
  final String? customerName;
  final String? cashierName;
  final List<ReceiptLine> lines;
  final int total; // cents
  final List<ReceiptPayment> payments;
  final int? walletBalanceAfter; // cents, only when the wallet paid
  final bool voided;

  const ReceiptData({
    required this.receiptNumber,
    required this.paidAt,
    required this.vehicleReg,
    required this.customerName,
    required this.cashierName,
    required this.lines,
    required this.total,
    required this.payments,
    required this.walletBalanceAfter,
    required this.voided,
  });
}

class ReceiptSettings {
  final String businessName;
  final String headerLines; // address, phone… one per line
  final String footer;
  final int paperWidthMm; // 58 or 80
  final String? printerAddress;
  final String? printerName;
  final bool autoPrint;

  const ReceiptSettings({
    this.businessName = 'De Nest Car Wash',
    this.headerLines = '',
    this.footer = 'Thank you for your business!',
    this.paperWidthMm = 58,
    this.printerAddress,
    this.printerName,
    this.autoPrint = false,
  });

  /// Characters per line in the printer's standard font.
  int get columns => paperWidthMm >= 80 ? 48 : 32;

  ReceiptSettings copyWith({
    String? businessName,
    String? headerLines,
    String? footer,
    int? paperWidthMm,
    String? printerAddress,
    String? printerName,
    bool? autoPrint,
  }) =>
      ReceiptSettings(
        businessName: businessName ?? this.businessName,
        headerLines: headerLines ?? this.headerLines,
        footer: footer ?? this.footer,
        paperWidthMm: paperWidthMm ?? this.paperWidthMm,
        printerAddress: printerAddress ?? this.printerAddress,
        printerName: printerName ?? this.printerName,
        autoPrint: autoPrint ?? this.autoPrint,
      );
}

class ReceiptNotFoundException implements Exception {
  @override
  String toString() => 'There is no completed payment for this wash';
}

/// Short, human-readable receipt number from the wash order's UUID — stable,
/// so a reprint shows the same number as the original.
String receiptNumberFor(String washOrderId) => washOrderId.replaceAll('-', '').substring(0, 8).toUpperCase();

final _dateFormat = DateFormat('yyyy-MM-dd HH:mm');

/// Lays out one receipt as ESC/POS bytes. [copy] marks a reprint.
List<int> buildReceiptBytes(ReceiptData r, ReceiptSettings s, {bool copy = false}) {
  final p = EscPos(columns: s.columns);
  p.text(s.businessName, center: true, bold: true, large: true);
  for (final line in s.headerLines.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty)) {
    p.text(line, center: true);
  }
  p.divider();
  if (r.voided) p.text('*** VOIDED ***', center: true, bold: true);
  if (copy) p.text('COPY', center: true, bold: true);
  p.row('Receipt', r.receiptNumber);
  p.row('Date', _dateFormat.format(r.paidAt.toLocal()));
  if (r.vehicleReg != null) p.row('Vehicle', r.vehicleReg!);
  if (r.customerName != null) p.row('Customer', r.customerName!);
  if (r.cashierName != null) p.row('Served by', r.cashierName!);
  p.divider();
  for (final line in r.lines) {
    final name = line.qty > 1 ? '${line.qty} x ${line.name}' : line.name;
    p.row(name, 'M${formatMoney(line.total)}');
  }
  p.divider();
  p.row('TOTAL', 'M${formatMoney(r.total)}', bold: true);
  for (final pay in r.payments) {
    p.row(paymentMethodLabels[pay.method] ?? pay.method, 'M${formatMoney(pay.amount)}');
    if (pay.reference != null && pay.reference!.isNotEmpty) p.text('  Ref: ${pay.reference}');
  }
  if (r.walletBalanceAfter != null) p.row('Wallet balance', 'M${formatMoney(r.walletBalanceAfter!)}');
  if (s.footer.trim().isNotEmpty) {
    p.divider();
    p.text(s.footer.trim(), center: true);
  }
  p.cut();
  return p.bytes;
}

/// Receipt layout and printer choice — device-local preferences, kept apart
/// from [ReceiptRepository] so reading them never needs the database.
class ReceiptSettingsStore {
  static const _businessNameKey = 'receipt_business_name';
  static const _headerKey = 'receipt_header_lines';
  static const _footerKey = 'receipt_footer';
  static const _paperKey = 'receipt_paper_width_mm';
  static const _printerAddressKey = 'receipt_printer_address';
  static const _printerNameKey = 'receipt_printer_name';
  static const _autoPrintKey = 'receipt_auto_print';

  Future<ReceiptSettings> settings() async {
    final prefs = await SharedPreferences.getInstance();
    const d = ReceiptSettings();
    return ReceiptSettings(
      businessName: prefs.getString(_businessNameKey) ?? d.businessName,
      headerLines: prefs.getString(_headerKey) ?? d.headerLines,
      footer: prefs.getString(_footerKey) ?? d.footer,
      paperWidthMm: prefs.getInt(_paperKey) ?? d.paperWidthMm,
      printerAddress: prefs.getString(_printerAddressKey),
      printerName: prefs.getString(_printerNameKey),
      autoPrint: prefs.getBool(_autoPrintKey) ?? d.autoPrint,
    );
  }

  Future<void> saveSettings(ReceiptSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_businessNameKey, s.businessName);
    await prefs.setString(_headerKey, s.headerLines);
    await prefs.setString(_footerKey, s.footer);
    await prefs.setInt(_paperKey, s.paperWidthMm);
    if (s.printerAddress == null) {
      await prefs.remove(_printerAddressKey);
      await prefs.remove(_printerNameKey);
    } else {
      await prefs.setString(_printerAddressKey, s.printerAddress!);
      await prefs.setString(_printerNameKey, s.printerName ?? s.printerAddress!);
    }
    await prefs.setBool(_autoPrintKey, s.autoPrint);
  }
}

final receiptSettingsStoreProvider = Provider<ReceiptSettingsStore>((ref) => ReceiptSettingsStore());

class ReceiptRepository {
  final AppDatabase _db;
  ReceiptRepository(this._db);

  /// The receipt for a wash's most recent payment (a voided one included —
  /// it prints marked VOIDED).
  Future<ReceiptData> forWashOrder(String washOrderId) async {
    final wash = await (_db.select(_db.localWashOrders)..where((w) => w.id.equals(washOrderId))).getSingleOrNull();
    final payment = await (_db.select(_db.localPayments)
          ..where((p) => p.washOrderId.equals(washOrderId))
          ..orderBy([(p) => OrderingTerm.desc(p.completedAt)])
          ..limit(1))
        .getSingleOrNull();
    if (wash == null || payment == null) throw ReceiptNotFoundException();

    final items = await (_db.select(_db.localWashOrderItems)..where((i) => i.washOrderId.equals(washOrderId))).get();
    // Services first, then extras, each in the order they were added.
    items.sort((a, b) => (a.itemType == 'SERVICE' ? 0 : 1).compareTo(b.itemType == 'SERVICE' ? 0 : 1));
    final components = await (_db.select(_db.localPaymentComponents)..where((c) => c.paymentId.equals(payment.id))).get();
    final vehicle = await (_db.select(_db.localVehicles)..where((v) => v.id.equals(wash.vehicleId))).getSingleOrNull();
    final customer = await (_db.select(_db.localCustomers)..where((c) => c.id.equals(wash.customerId))).getSingleOrNull();

    final completion = await (_db.select(_db.localWashStatusHistory)
          ..where((h) => h.washOrderId.equals(washOrderId) & h.toStatus.equals('COMPLETED'))
          ..limit(1))
        .getSingleOrNull();
    final cashier = completion == null
        ? null
        : await (_db.select(_db.localUsers)..where((u) => u.id.equals(completion.changedById))).getSingleOrNull();

    int? walletAfter;
    if (components.any((c) => c.method == 'WALLET')) {
      final entry = await (_db.select(_db.localPrepaidWalletLedger)..where((l) => l.clientEntryId.equals('finish:$washOrderId:wallet')))
          .getSingleOrNull();
      walletAfter = entry?.balanceAfter;
    }

    return ReceiptData(
      receiptNumber: receiptNumberFor(washOrderId),
      paidAt: payment.completedAt,
      vehicleReg: vehicle?.regNumberDisplay,
      customerName: customer?.fullName,
      cashierName: cashier?.fullName,
      lines: items.map((i) => ReceiptLine(name: i.nameSnapshot, qty: i.qty, unitPrice: i.priceSnapshot)).toList(),
      total: payment.totalAmount,
      payments: components.map((c) => ReceiptPayment(method: c.method, amount: c.amount, reference: c.externalReference)).toList(),
      walletBalanceAfter: walletAfter,
      voided: payment.voided,
    );
  }

  /// Transactions are listed by payment; receipts are per wash.
  Future<ReceiptData> forPayment(String paymentId) async {
    final payment = await (_db.select(_db.localPayments)..where((p) => p.id.equals(paymentId))).getSingleOrNull();
    if (payment == null) throw ReceiptNotFoundException();
    return forWashOrder(payment.washOrderId);
  }
}

final receiptRepositoryProvider = Provider<ReceiptRepository>((ref) => ReceiptRepository(ref.watch(appDatabaseProvider)));
