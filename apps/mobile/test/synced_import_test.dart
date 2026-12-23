import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/auth_repository.dart' show defaultOwnerUsername;
import 'package:de_nest/data/local/sync/synced_database.dart';

import 'support/synced_test_database.dart';

Future<void> _seed(AppDatabase db) async {
  await db.into(db.localWashServices).insert(LocalWashServicesCompanion.insert(id: 's1', name: 'Standard Wash', tier: 'standard', basePrice: 5000, durationMinutes: 20));
  await db.into(db.localCustomers).insert(LocalCustomersCompanion.insert(id: 'c1', branchId: 'b', fullName: 'Thabo', phone: '+26650000000'));
  await db.into(db.localUsers).insert(LocalUsersCompanion.insert(id: 'u1', fullName: 'Owner', username: defaultOwnerUsername, passwordHash: 'x', role: 'OWNER'));
  await db.into(db.localPrepaidWalletLedger).insert(LocalPrepaidWalletLedgerCompanion.insert(
        id: 'l1', customerId: 'c1', entryType: 'DEPOSIT', amount: 10000, balanceAfter: 10000, createdById: 'u1', clientEntryId: 'dep1'));
  await db.into(db.localPrepaidWalletLedger).insert(LocalPrepaidWalletLedgerCompanion.insert(
        id: 'l2', customerId: 'c1', entryType: 'DEBIT', amount: -3000, balanceAfter: 7000, createdById: 'u1', clientEntryId: 'deb1'));
  await db.into(db.localBackupRuns).insert(LocalBackupRunsCompanion.insert(id: 'b1', filePath: '/x.denc', sizeBytes: 10, status: 'SUCCESS'));
}

Future<void> _expectImported(AppDatabase target) async {
  expect((await target.select(target.localWashServices).get()).single.name, 'Standard Wash');
  expect((await target.select(target.localCustomers).get()).single.phone, '+26650000000');
  expect((await target.select(target.localUsers).get()).single.username, defaultOwnerUsername);
  // Device-only history comes along; the wallet cache is rebuilt from the ledger.
  expect((await target.select(target.localBackupRuns).get()).single.id, 'b1');
  expect((await target.select(target.localPrepaidWallets).get()).single.balance, 7000);
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('dn_import'));
  tearDown(() async => dir.delete(recursive: true));

  test('a database from before sync imports into the synced one, and queues it all for upload', () async {
    final legacyFile = File('${dir.path}/legacy.sqlite');
    final legacy = AppDatabase.forTesting(NativeDatabase(legacyFile));
    await _seed(legacy);
    await legacy.close();

    final target = openSyncedTestDatabase();
    addTearDown(target.close);
    await importDatabaseFile(target, legacyFile);
    await _expectImported(target);

    // Synced rows went through the views, so PowerSync will upload them.
    final queued = await target.customSelect('SELECT COUNT(*) AS n FROM ps_crud').getSingle();
    expect(queued.read<int>('n'), greaterThanOrEqualTo(5));
  });

  test('a snapshot of a synced database imports too (read from PowerSync storage, not the views)', () async {
    final source = openSyncedTestDatabase();
    await _seed(source);
    final snapshot = '${dir.path}/snapshot.sqlite'.replaceAll('\\', '/');
    await source.customStatement('VACUUM INTO ?', [snapshot]);
    await source.close();

    final target = openSyncedTestDatabase();
    addTearDown(target.close);
    await importDatabaseFile(target, File(snapshot));
    await _expectImported(target);
  });

  test('rows already present are left alone', () async {
    final legacyFile = File('${dir.path}/legacy.sqlite');
    final legacy = AppDatabase.forTesting(NativeDatabase(legacyFile));
    await _seed(legacy);
    await legacy.close();

    final target = openSyncedTestDatabase();
    addTearDown(target.close);
    await target.into(target.localCustomers).insert(LocalCustomersCompanion.insert(id: 'c1', branchId: 'b', fullName: 'Already here', phone: '1'));
    await importDatabaseFile(target, legacyFile);
    expect((await target.select(target.localCustomers).get()).single.fullName, 'Already here');
  });
}
