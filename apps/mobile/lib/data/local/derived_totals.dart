import 'package:drift/drift.dart';

import 'app_database.dart';

/// Recomputes every running total from the history it summarises.
///
/// With several devices syncing, a stored total is unsafe: two devices
/// each subtract one wash from the same package offline, both upload "9",
/// and one of the washes vanishes. So the history rows (ledger entries,
/// package usage) are the truth, and the totals are rebuilt from them after
/// every sync download and every import.
///
/// - Wallet balances live in a device-only cache table, so each device just
///   rewrites its own copy.
/// - A package's remaining washes is a synced column; it is only written
///   where it differs, so devices that agree upload nothing.
Future<void> rebuildDerivedTotals(AppDatabase db) async {
  await db.transaction(() async {
    final sum = db.localPrepaidWalletLedger.amount.sum();
    final balances =
        await (db.selectOnly(db.localPrepaidWalletLedger)
              ..addColumns([db.localPrepaidWalletLedger.customerId, sum])
              ..groupBy([db.localPrepaidWalletLedger.customerId]))
            .get();
    final now = DateTime.now();
    for (final row in balances) {
      final customerId = row.read(db.localPrepaidWalletLedger.customerId)!;
      final balance = row.read(sum) ?? 0;
      await db.into(db.localPrepaidWallets).insertOnConflictUpdate(LocalPrepaidWalletsCompanion.insert(customerId: customerId, balance: balance, asOf: now));
    }

    // A usage whose wash had its PACKAGE payment voided gave the wash back.
    // No table alias: SQLite won't take one on a view (synced tables are).
    const computed = '''
      MAX(0,
        (SELECT pk.wash_count FROM local_prepaid_packages pk WHERE pk.id = local_prepaid_package_purchases.package_id)
        - (SELECT COUNT(*) FROM local_prepaid_package_usage u
           WHERE u.purchase_id = local_prepaid_package_purchases.id
             AND NOT EXISTS (
               SELECT 1 FROM local_payments pay
               JOIN local_payment_components pc ON pc.payment_id = pay.id
               WHERE pay.wash_order_id = u.wash_order_id AND pay.voided = 1 AND pc.method = 'PACKAGE')))''';
    await db.customUpdate(
      '''
      UPDATE local_prepaid_package_purchases
      SET remaining_count = $computed
      WHERE EXISTS (SELECT 1 FROM local_prepaid_packages pk WHERE pk.id = local_prepaid_package_purchases.package_id)
        AND remaining_count IS NOT $computed
      ''',
      updates: {db.localPrepaidPackagePurchases},
      updateKind: UpdateKind.update,
    );
  });
}
