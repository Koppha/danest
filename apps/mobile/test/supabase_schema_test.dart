import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/sync/supabase_schema.dart';

/// The Supabase migration must create every column the app syncs. Run with
/// UPDATE_SUPABASE_SCHEMA=1 to rewrite it after changing a synced table
/// (then add a new migration for already-deployed projects).
void main() {
  test('supabase/migrations/*_cloud_sync.sql matches the app\'s synced tables', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final expected = buildSupabaseSchemaSql(db.syncedTables);

    final dir = Directory('../../supabase/migrations');
    final file = dir.listSync().whereType<File>().where((f) => f.path.endsWith('_cloud_sync.sql')).firstOrNull;
    if (Platform.environment['UPDATE_SUPABASE_SCHEMA'] == '1') {
      final target = file ?? File('${dir.path}/${_timestamp()}_cloud_sync.sql');
      await target.writeAsString(expected);
      return;
    }
    expect(file, isNotNull, reason: 'No *_cloud_sync.sql migration; run with UPDATE_SUPABASE_SCHEMA=1');
    expect(file!.readAsStringSync().replaceAll('\r\n', '\n'), expected);
  });

  test('every synced table has a text id, which PowerSync requires', () {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    for (final table in db.syncedTables) {
      expect(table.$primaryKey.map((c) => c.name), ['id'], reason: table.actualTableName);
    }
  });
}

String _timestamp() {
  final n = DateTime.now().toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${n.year}${two(n.month)}${two(n.day)}${two(n.hour)}${two(n.minute)}${two(n.second)}';
}
