import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:drift_sqlite_async/drift_sqlite_async.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:powersync/powersync.dart' as ps;
import 'package:sqlite3/sqlite3.dart' as s3;

import '../app_database.dart';
import '../derived_totals.dart';

/// The app's database file since sync: a PowerSync database, where every
/// synced table is a view over PowerSync's own storage and every
/// device-only table is an ordinary table Drift creates.
Future<File> syncedDatabaseFile() async {
  final dir = await getApplicationDocumentsDirectory();
  return File(p.join(dir.path, 'de_nest_sync.sqlite'));
}

/// Written by a restore; imported into a fresh synced database on the next
/// launch, then deleted (see [importIntoFreshDatabase]).
Future<File> restorePendingFile() async {
  final dir = await getApplicationDocumentsDirectory();
  return File(p.join(dir.path, 'de_nest_restore_pending.sqlite'));
}

/// PowerSync's schema, derived from the Drift tables so the two can't
/// drift apart. PowerSync adds the text `id` column itself.
ps.Schema buildPowerSyncSchema(Iterable<TableInfo<Table, dynamic>> syncedTables) {
  return ps.Schema([
    for (final table in syncedTables)
      ps.Table(table.actualTableName, [
        for (final column in table.$columns)
          if (column.name != 'id') _powerSyncColumn(column),
      ]),
  ]);
}

ps.Column _powerSyncColumn(GeneratedColumn column) {
  return switch (column.type) {
    DriftSqlType.int || DriftSqlType.bool || DriftSqlType.bigInt => ps.Column.integer(column.name),
    DriftSqlType.double => ps.Column.real(column.name),
    // Dates are stored as ISO-8601 text (storeDateTimeAsText).
    _ => ps.Column.text(column.name),
  };
}

/// Every table's metadata, without opening anything.
List<TableInfo<Table, dynamic>> _syncedTableMetadata() {
  // A throwaway instance on its own never-opened executor, so drift's
  // "created AppDatabase twice" debug warning doesn't apply.
  final previous = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final meta = AppDatabase.forTesting(NativeDatabase.memory());
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = previous;
  final tables = meta.syncedTables.toList();
  unawaited(meta.close());
  return tables;
}

ps.Schema appPowerSyncSchema() => buildPowerSyncSchema(_syncedTableMetadata());

final _appPowerSync = Completer<ps.PowerSyncDatabase>();

/// The app's PowerSyncDatabase, once [AppDatabase] has opened it — for
/// connecting, sync status and the upload queue.
Future<ps.PowerSyncDatabase> get appPowerSync => _appPowerSync.future;

DatabaseConnection openSyncedConnection() {
  return DatabaseConnection.delayed(
    Future(() async {
      final file = await syncedDatabaseFile();
      final db = ps.PowerSyncDatabase(schema: appPowerSyncSchema(), path: file.path);
      await db.initialize();
      if (!_appPowerSync.isCompleted) _appPowerSync.complete(db);
      return OwningDriftConnection(db);
    }),
  );
}

/// Like [SqliteAsyncDriftConnection], but closing it closes the
/// PowerSyncDatabase too — so closing the AppDatabase releases the file
/// (a restore deletes it next).
class OwningDriftConnection extends SqliteAsyncDriftConnection {
  final ps.PowerSyncDatabase powerSync;
  OwningDriftConnection(this.powerSync) : super(powerSync);

  @override
  Future<void> close() async {
    await super.close();
    await powerSync.close();
  }
}

/// Runs once, when the synced database has just been created. Brings in
/// either a backup the owner chose to restore, or this device's data from
/// before sync. Imported rows go through the synced views, so they upload
/// like any other change once the device is connected.
Future<void> importIntoFreshDatabase(AppDatabase db) async {
  try {
    final restore = await restorePendingFile();
    final legacy = await localDatabaseFile();
    if (await restore.exists()) {
      await importDatabaseFile(db, restore);
      await restore.delete();
    } else if (await legacy.exists()) {
      await importDatabaseFile(db, legacy);
      await legacy.rename(p.join(legacy.parent.path, 'de_nest_before_sync.sqlite'));
    }
  } catch (e, st) {
    // Never block opening the app over this: the source file is left in
    // place, so nothing is lost and it can be looked at later.
    debugPrint('Import into the synced database failed: $e\n$st');
  }
}

/// Copies every row of [source] (a plain database from before sync, or a
/// snapshot of a synced one) into [db]. Columns the two don't share are
/// skipped; rows whose id is already present are left alone.
Future<int> importDatabaseFile(AppDatabase db, File source) async {
  final src = s3.sqlite3.open(source.path, mode: s3.OpenMode.readOnly);
  var imported = 0;
  try {
    await db.transaction(() async {
      for (final table in db.allTables) {
        final name = table.actualTableName;
        // Caches are rebuilt below, and the old sync queue is meaningless
        // here — its server is gone.
        if (const {'local_prepaid_wallets', 'local_loyalty_summaries', 'pending_sync_ops', 'sync_meta'}.contains(name)) continue;
        final columns = {for (final c in table.$columns) c.name};
        final hasId = columns.contains('id');
        for (final row in _readRows(src, name)) {
          final values = {
            for (final entry in row.entries)
              if (columns.contains(entry.key)) entry.key: entry.value,
          };
          if (values.isEmpty) continue;
          if (hasId) {
            final exists = await db.customSelect('SELECT 1 FROM $name WHERE id = ?', variables: [Variable(values['id'])]).getSingleOrNull();
            if (exists != null) continue;
          }
          final keys = values.keys.toList();
          await db.customStatement('INSERT INTO $name (${keys.join(', ')}) VALUES (${List.filled(keys.length, '?').join(', ')})', [
            for (final k in keys) values[k],
          ]);
          imported++;
        }
      }
    });
  } finally {
    src.close();
  }
  await rebuildDerivedTotals(db);
  return imported;
}

/// A table's rows from either kind of file: an ordinary table, or (in a
/// snapshot of a synced database) PowerSync's JSON storage behind the view
/// — read directly, since the view itself needs PowerSync loaded.
List<Map<String, Object?>> _readRows(s3.Database src, String table) {
  bool exists(String name) => src.select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [name]).isNotEmpty;
  if (exists(table)) {
    return [for (final row in src.select('SELECT * FROM "$table"')) Map<String, Object?>.from(row)];
  }
  final storage = 'ps_data__$table';
  if (exists(storage)) {
    return [
      for (final row in src.select('SELECT id, data FROM "$storage"')) {'id': row['id'], ...(jsonDecode(row['data'] as String) as Map<String, dynamic>)},
    ];
  }
  return const [];
}
