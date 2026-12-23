import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:powersync/powersync.dart' show PowerSyncDatabase;

import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/sync/synced_database.dart';

/// The app's database exactly as it runs on a device: a real PowerSync
/// database in a temp file, synced tables as views. Repository tests use
/// this so anything views can't do (UPSERT, constraints, SQL defaults)
/// fails here first.
AppDatabase openSyncedTestDatabase() {
  return AppDatabase.onConnection(DatabaseConnection.delayed(Future(() async {
    final meta = AppDatabase.forTesting(NativeDatabase.memory());
    final schema = buildPowerSyncSchema(meta.syncedTables);
    await meta.close();
    final dir = await Directory.systemTemp.createTemp('de_nest_test');
    final db = PowerSyncDatabase(schema: schema, path: '${dir.path}/test.sqlite');
    await db.initialize();
    return OwningDriftConnection(db);
  })));
}
