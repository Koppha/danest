import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/backup_repository.dart';
import 'package:de_nest/data/local/device_merge.dart';

class _FakePathProvider extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String path;
  _FakePathProvider(this.path);
  @override
  Future<String?> getTemporaryPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getExternalStoragePath() async => path;
}

/// Small helpers that write rows the way the app's repositories do, so each
/// test reads as "this happened on that device".
extension on AppDatabase {
  Future<void> user(String id, String username) => into(localUsers).insert(
        LocalUsersCompanion.insert(id: id, fullName: username, username: username, passwordHash: 'x', role: 'ATTENDANT'),
      );
  Future<void> customer(String id, String phone, {String name = 'Customer'}) =>
      into(localCustomers).insert(LocalCustomersCompanion.insert(id: id, branchId: 'main', fullName: name, phone: phone));
  Future<void> vehicle(String id, String customerId, String reg) => into(localVehicles).insert(
        LocalVehiclesCompanion.insert(id: id, customerId: customerId, regNumberNormalized: reg.replaceAll(' ', ''), regNumberDisplay: reg),
      );
  Future<void> service(String id, String name) => into(localWashServices).insert(
        LocalWashServicesCompanion.insert(id: id, name: name, tier: 'standard', basePrice: 6000, durationMinutes: 15),
      );
  Future<void> wash(String id, String vehicleId, String customerId, {String status = 'COMPLETED', int total = 6000, String? serviceId}) async {
    await into(localWashOrders).insert(LocalWashOrdersCompanion.insert(
      id: id,
      branchId: 'main',
      vehicleId: vehicleId,
      customerId: customerId,
      status: status,
      totalAmount: total,
      createdAt: DateTime(2026, 12, 20, 9),
      completedAt: Value(status == 'COMPLETED' ? DateTime(2026, 12, 20, 10) : null),
    ));
    await into(localWashOrderItems).insert(LocalWashOrderItemsCompanion.insert(
      id: 'item-$id',
      washOrderId: id,
      itemType: 'SERVICE',
      serviceId: Value(serviceId),
      nameSnapshot: 'Standard Wash',
      priceSnapshot: total,
    ));
  }

  Future<void> payment(String id, String washId, int amount, {String method = 'CASH', bool voided = false}) async {
    await into(localPayments).insert(LocalPaymentsCompanion.insert(
        id: id, washOrderId: washId, totalAmount: amount, completedAt: DateTime(2026, 12, 20, 10), voided: Value(voided)));
    await into(localPaymentComponents).insert(LocalPaymentComponentsCompanion.insert(id: 'pc-$id', paymentId: id, method: method, amount: amount));
  }

  Future<void> walletEntry(String id, String customerId, int amount, String userId) =>
      into(localPrepaidWalletLedger).insert(LocalPrepaidWalletLedgerCompanion.insert(
        id: id,
        customerId: customerId,
        entryType: amount >= 0 ? 'DEPOSIT' : 'DEBIT',
        amount: amount,
        balanceAfter: 0,
        createdById: userId,
        clientEntryId: 'entry-$id',
      ));
}

void main() {
  late Directory tempDir;
  late AppDatabase here; // the admin's device
  late DeviceMergeService merge;
  late File otherFile;
  late AppDatabase other; // the counter device

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('de_nest_merge_test');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    here = AppDatabase.forTesting(NativeDatabase.memory());
    merge = DeviceMergeService(here, BackupRepository(here));
    otherFile = File(p.join(tempDir.path, 'counter.sqlite'));
    other = AppDatabase.forTesting(NativeDatabase(otherFile));
    // Both devices start with their own owner account and price list.
    await here.user('admin-owner', 'danest');
    await other.user('counter-owner', 'danest');
    await here.service('svc-here', 'Standard Wash');
    await other.service('svc-other', 'standard  wash');
  });

  tearDown(() async {
    await here.close();
    await other.close();
    await tempDir.delete(recursive: true);
  });

  /// Closes the counter device's database (as a backup snapshot would be)
  /// and merges it into this device.
  Future<MergeReport> mergeOther() async {
    await other.close();
    final report = await merge.mergeDatabaseFile(otherFile, actorId: 'admin-owner', sourceLabel: 'Counter');
    other = AppDatabase.forTesting(NativeDatabase(otherFile));
    return report;
  }

  test("adds the other device's day: customers, vehicles, washes, payments", () async {
    await other.customer('c-new', '+266 5800 1111', name: 'Palesa');
    await other.vehicle('v-new', 'c-new', 'B 222 CD');
    await other.wash('w-other', 'v-new', 'c-new', serviceId: 'svc-other');
    await other.payment('p-other', 'w-other', 6000);

    final report = await mergeOther();

    expect(report.washesAdded, 1);
    expect(report.paymentsAdded, 1);
    expect((await here.select(here.localCustomers).get()).single.fullName, 'Palesa');
    final wash = await (here.select(here.localWashOrders)..where((w) => w.id.equals('w-other'))).getSingle();
    expect(wash.vehicleId, 'v-new');
    // The other device's "standard  wash" is this device's "Standard Wash":
    // matched by name, no duplicate in the price list, line item re-pointed.
    expect(await here.select(here.localWashServices).get(), hasLength(1));
    final item = await (here.select(here.localWashOrderItems)..where((i) => i.washOrderId.equals('w-other'))).getSingle();
    expect(item.serviceId, 'svc-here');
  });

  test('merging the same backup twice adds nothing the second time', () async {
    await other.customer('c1', '58001111');
    await other.vehicle('v1', 'c1', 'B 222 CD');
    await other.wash('w1', 'v1', 'c1');
    await other.payment('p1', 'w1', 6000);

    await mergeOther();
    final second = await mergeOther();

    expect(second.nothingNew, isTrue);
    expect(await here.select(here.localWashOrders).get(), hasLength(1));
    expect(await here.select(here.localPayments).get(), hasLength(1));
  });

  test("never replaces or removes this device's own records", () async {
    await here.customer('c-here', '58009999', name: 'Admin customer');
    await here.vehicle('v-here', 'c-here', 'A 111 AA');
    await here.wash('w-here', 'v-here', 'c-here');
    await here.payment('p-here', 'w-here', 6000);
    await other.customer('c-other', '58001111');
    await other.vehicle('v-other', 'c-other', 'B 222 CD');
    await other.wash('w-other', 'v-other', 'c-other');

    await mergeOther();

    expect((await here.select(here.localWashOrders).get()).map((w) => w.id).toSet(), {'w-here', 'w-other'});
    expect((await here.select(here.localCustomers).get()).map((c) => c.fullName), contains('Admin customer'));
    expect(await here.select(here.localPayments).get(), hasLength(1));
  });

  test('the same customer registered on both devices becomes one customer, with both histories', () async {
    await here.customer('c-here', '+266 5800 1111', name: 'Thabo');
    await here.vehicle('v-here', 'c-here', 'A 111 AA');
    await other.customer('c-other', '58001111', name: 'Thabo M');
    await other.vehicle('v-other', 'c-other', 'A 111 AA');
    await other.wash('w-other', 'v-other', 'c-other');

    final report = await mergeOther();

    expect(report.customersMatched, 1);
    expect(report.vehiclesMatched, 1);
    expect(await here.select(here.localCustomers).get(), hasLength(1), reason: 'no duplicate customer');
    expect(await here.select(here.localVehicles).get(), hasLength(1), reason: 'no duplicate vehicle');
    final wash = await (here.select(here.localWashOrders)..where((w) => w.id.equals('w-other'))).getSingle();
    expect(wash.customerId, 'c-here');
    expect(wash.vehicleId, 'v-here');
  });

  test('staff with the same username are one person; history points at this device\'s account', () async {
    await other.customer('c1', '58001111');
    await other.vehicle('v1', 'c1', 'B 222 CD');
    await other.wash('w1', 'v1', 'c1');
    await other.into(other.localWashStatusHistory).insert(LocalWashStatusHistoryCompanion.insert(
          id: 'h1', washOrderId: 'w1', toStatus: 'COMPLETED', changedById: 'counter-owner'));

    final report = await mergeOther();

    expect(report.staffMatched, 1);
    expect(await here.select(here.localUsers).get(), hasLength(1));
    final h = await (here.select(here.localWashStatusHistory)..where((x) => x.id.equals('h1'))).getSingle();
    expect(h.changedById, 'admin-owner');
  });

  test('prepaid wallet balances add up across both devices', () async {
    await here.customer('c-here', '58001111');
    await here.walletEntry('d-here', 'c-here', 10000, 'admin-owner'); // M100 deposit here
    await here.into(here.localPrepaidWallets).insert(LocalPrepaidWalletsCompanion.insert(customerId: 'c-here', balance: 10000, asOf: DateTime.now()));
    await other.customer('c-other', '58001111');
    await other.walletEntry('d-other', 'c-other', 5000, 'counter-owner'); // M50 deposit there
    await other.walletEntry('x-other', 'c-other', -2000, 'counter-owner'); // M20 spent there

    await mergeOther();

    final wallet = await (here.select(here.localPrepaidWallets)..where((w) => w.customerId.equals('c-here'))).getSingle();
    expect(wallet.balance, 13000);
  });

  test('package washes remaining reflect uses on both devices, and a voided use is given back', () async {
    await here.into(here.localPrepaidPackages).insert(LocalPrepaidPackagesCompanion.insert(
        id: 'pkg', name: '5 washes', eligibleTiers: '', washCount: 5, price: 25000, validityDays: 90, applicableScope: 'ANY_VEHICLE_OF_CUSTOMER'));
    await other.into(other.localPrepaidPackages).insert(LocalPrepaidPackagesCompanion.insert(
        id: 'pkg', name: '5 washes', eligibleTiers: '', washCount: 5, price: 25000, validityDays: 90, applicableScope: 'ANY_VEHICLE_OF_CUSTOMER'));
    for (final db in [here, other]) {
      await db.customer('c1', '58001111');
      await db.vehicle('v1', 'c1', 'B 222 CD');
      await db.into(db.localPrepaidPackagePurchases).insert(LocalPrepaidPackagePurchasesCompanion.insert(
          id: 'buy1', packageId: 'pkg', customerId: 'c1', expiresAt: DateTime(2027, 3, 1), remainingCount: 5));
    }
    Future<void> use(AppDatabase db, String washId, {bool voided = false}) async {
      await db.wash(washId, 'v1', 'c1');
      await db.payment('p-$washId', washId, 6000, method: 'PACKAGE', voided: voided);
      await db.into(db.localPrepaidPackageUsage).insert(LocalPrepaidPackageUsageCompanion.insert(
          id: 'u-$washId', purchaseId: 'buy1', washOrderId: washId, vehicleId: 'v1', usedById: 'x', clientEntryId: 'use-$washId'));
    }

    await use(here, 'w-here');
    await use(other, 'w-other1');
    await use(other, 'w-other2', voided: true); // given back on that device

    await mergeOther();

    final purchase = await (here.select(here.localPrepaidPackagePurchases)..where((x) => x.id.equals('buy1'))).getSingle();
    expect(purchase.remainingCount, 3, reason: '5 − (1 here + 1 there); the voided use doesn\'t count');
  });

  test('a wash finished on the other device is shown finished here; nothing moves backwards', () async {
    for (final db in [here, other]) {
      await db.customer('c1', '58001111');
      await db.vehicle('v1', 'c1', 'B 222 CD');
    }
    await here.wash('w-ahead-there', 'v1', 'c1', status: 'WAITING');
    await other.wash('w-ahead-there', 'v1', 'c1', status: 'COMPLETED');
    await here.wash('w-ahead-here', 'v1', 'c1', status: 'COMPLETED');
    await other.wash('w-ahead-here', 'v1', 'c1', status: 'WASHING');

    final report = await mergeOther();

    expect(report.washesUpdated, 1);
    Future<String> status(String id) async => (await (here.select(here.localWashOrders)..where((w) => w.id.equals(id))).getSingle()).status;
    expect(await status('w-ahead-there'), 'COMPLETED');
    expect(await status('w-ahead-here'), 'COMPLETED');
  });

  test("the other device's unsent texts are recorded but never sent again from here", () async {
    await other.into(other.localSmsMessages).insert(LocalSmsMessagesCompanion.insert(
        id: 'sms-pending', phone: '58001111', renderedBody: 'Your car is ready', nextAttemptAt: DateTime(2026, 12, 20)));
    await other.into(other.localSmsMessages).insert(LocalSmsMessagesCompanion.insert(
        id: 'sms-sent', phone: '58001111', renderedBody: 'Your car is ready', nextAttemptAt: DateTime(2026, 12, 20), status: const Value('SENT')));

    await mergeOther();

    final rows = {for (final m in await here.select(here.localSmsMessages).get()) m.id: m};
    expect(rows['sms-pending']!.status, 'FAILED');
    expect(rows['sms-pending']!.lastError, contains('another device'));
    expect(rows['sms-sent']!.status, 'SENT');
    expect(await (here.select(here.localSmsMessages)..where((m) => m.status.equals('PENDING'))).get(), isEmpty);
  });

  test('refuses a backup from a different app version, changing nothing', () async {
    await other.customer('c1', '58001111');
    await other.close();
    // Simulate the other device running an older app.
    final raw = NativeDatabase(otherFile);
    final old = AppDatabase.forTesting(raw);
    await old.customStatement('PRAGMA user_version = 12');
    await old.close();

    await expectLater(
      merge.mergeDatabaseFile(otherFile, actorId: 'admin-owner', sourceLabel: 'Counter'),
      throwsA(isA<MergeSchemaMismatchException>()),
    );
    expect(await here.select(here.localCustomers).get(), isEmpty);
    other = AppDatabase.forTesting(NativeDatabase(otherFile));
  });

  test('the merge is written to the audit log', () async {
    await other.customer('c1', '58001111');
    await mergeOther();
    final audit = await (here.select(here.localAuditLog)..where((a) => a.action.equals('DEVICE_MERGE'))).getSingle();
    expect(audit.actorId, 'admin-owner');
    expect(audit.metadataJson, contains('Counter'));
  });

  test('end to end from an encrypted backup file', () async {
    await other.customer('c1', '58001111');
    await other.vehicle('v1', 'c1', 'B 222 CD');
    await other.wash('w1', 'v1', 'c1');
    final run = await BackupRepository(other).backupNow(password: 'shared-password');

    final report = await merge.mergeBackupFile(File(run.filePath), password: 'shared-password', actorId: 'admin-owner');

    expect(report.washesAdded, 1);
    await expectLater(
      merge.mergeBackupFile(File(run.filePath), password: 'wrong-password', actorId: 'admin-owner'),
      throwsA(isA<WrongBackupPasswordException>()),
    );
  });
}
