import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'app_database.dart';
import 'audit_log.dart';
import 'backup_repository.dart';
import 'database_provider.dart';

class MergeSchemaMismatchException implements Exception {
  final int theirs;
  final int ours;
  MergeSchemaMismatchException(this.theirs, this.ours);
  @override
  String toString() => theirs < ours
      ? 'That backup is from an older version of the app. Update the app on the other device, make a new backup there, then merge again.'
      : 'That backup is from a newer version of the app. Update the app on this device first.';
}

/// What a merge added, for the summary shown afterwards.
class MergeReport {
  final Map<String, int> added;
  final int customersMatched;
  final int vehiclesMatched;
  final int staffMatched;
  final int washesUpdated;
  const MergeReport({
    required this.added,
    required this.customersMatched,
    required this.vehiclesMatched,
    required this.staffMatched,
    required this.washesUpdated,
  });

  int get washesAdded => added['local_wash_orders'] ?? 0;
  int get paymentsAdded => added['local_payments'] ?? 0;
  int get totalAdded => added.values.fold(0, (a, b) => a + b);
  bool get nothingNew => totalAdded == 0 && washesUpdated == 0;
}

/// How one table's rows are copied in: [maps] rewrites a column through an
/// id map (an incoming customer/vehicle/staff member/catalog entry that turned
/// out to be one this device already has), [skipIfMapped] drops incoming rows
/// that *are* such a duplicate, and [overrides] replaces a column's value.
class _TableRule {
  final String table;
  final Map<String, String> maps;
  final String? skipIfMapped;
  final Map<String, String> overrides;
  const _TableRule(this.table, {this.maps = const {}, this.skipIfMapped, this.overrides = const {}});
}

/// Adds another device's records to this one, from that device's backup.
///
/// Every record carries an id generated when it was created, so a record
/// already here is simply skipped — merging the same backup twice adds
/// nothing, and records made here are never touched. Duplicates made
/// independently on both devices are matched instead of doubled: customers
/// by phone, vehicles by registration, staff by username, services/extras/
/// packages/expense categories by name. Their incoming records are attached
/// to the matching one here.
///
/// Balances that are stored rather than derived — prepaid wallet balances
/// and package washes remaining — are rebuilt from the combined history for
/// every customer/package the other device touched.
class DeviceMergeService {
  final AppDatabase _db;
  final BackupRepository _backups;
  DeviceMergeService(this._db, this._backups);

  static const _uuid = Uuid();

  // Order matters only for readability — ids are remapped, not FK-checked.
  static const _rules = [
    _TableRule('local_users', skipIfMapped: 'user'),
    _TableRule('local_wash_services', skipIfMapped: 'service'),
    _TableRule('local_wash_extras', skipIfMapped: 'extra'),
    _TableRule('local_expense_categories', skipIfMapped: 'category'),
    _TableRule('local_prepaid_packages', skipIfMapped: 'package'),
    _TableRule('local_customers', skipIfMapped: 'customer'),
    _TableRule('local_vehicles', skipIfMapped: 'vehicle', maps: {'customer_id': 'customer'}),
    _TableRule('local_wash_orders', maps: {'vehicle_id': 'vehicle', 'customer_id': 'customer'}),
    _TableRule('local_wash_order_items', maps: {'service_id': 'service', 'extra_id': 'extra'}),
    _TableRule('local_wash_status_history', maps: {'changed_by_id': 'user'}),
    _TableRule('local_payments'),
    _TableRule('local_payment_components'),
    _TableRule('local_loyalty_ledger', maps: {'vehicle_id': 'vehicle', 'customer_id': 'customer', 'created_by_id': 'user'}),
    _TableRule('local_loyalty_rewards', maps: {'vehicle_id': 'vehicle', 'customer_id': 'customer'}),
    _TableRule('local_prepaid_wallet_ledger', maps: {'customer_id': 'customer', 'created_by_id': 'user'}),
    _TableRule('local_prepaid_package_purchases', maps: {'package_id': 'package', 'customer_id': 'customer', 'vehicle_id': 'vehicle'}),
    _TableRule('local_prepaid_package_usage', maps: {'vehicle_id': 'vehicle', 'used_by_id': 'user'}),
    _TableRule('local_expenses', maps: {'category_id': 'category'}),
    _TableRule('local_cash_collections'),
    _TableRule('local_audit_log', maps: {'actor_id': 'user'}),
    // Texts the other device still had queued must not go out a second time
    // from here — they're recorded, as not sent from this device.
    _TableRule('local_sms_messages', overrides: {
      'status': "CASE WHEN s.status = 'SENT' THEN 'SENT' ELSE 'FAILED' END",
      'last_error': "CASE WHEN s.status = 'SENT' THEN s.last_error ELSE 'Recorded on another device; not sent from this one' END",
    }),
  ];
  // Not merged: local_backup_runs (per-device file paths), the dead sync
  // outbox tables, and local_loyalty_summaries (unused cache).

  static const _mapKinds = ['user', 'customer', 'vehicle', 'service', 'extra', 'category', 'package'];

  /// Decrypts [backupFile] and merges it in. [sourceLabel] (e.g. the other
  /// device's name) goes into the audit log.
  Future<MergeReport> mergeBackupFile(File backupFile, {required String password, required String actorId, String? sourceLabel}) async =>
      mergeBackupBytes(await backupFile.readAsBytes(), password: password, actorId: actorId, sourceLabel: sourceLabel ?? p.basename(backupFile.path));

  /// [mergeBackupFile] for an encrypted backup already in memory.
  Future<MergeReport> mergeBackupBytes(Uint8List payload, {required String password, required String actorId, required String sourceLabel}) async {
    final clearBytes = await _backups.decryptBytes(payload, password: password);
    final tempDir = await getTemporaryDirectory();
    final temp = File(p.join(tempDir.path, 'de_nest_merge_${_uuid.v4()}.sqlite'));
    await temp.writeAsBytes(clearBytes, flush: true);
    try {
      return await mergeDatabaseFile(temp, actorId: actorId, sourceLabel: sourceLabel);
    } finally {
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final f = File('${temp.path}$suffix');
        if (await f.exists()) await f.delete();
      }
    }
  }

  /// Merges an (unencrypted) app database file in. Public for tests.
  Future<MergeReport> mergeDatabaseFile(File sourceDb, {required String actorId, required String sourceLabel}) async {
    await _db.customStatement('ATTACH DATABASE ? AS src', [sourceDb.path]);
    try {
      final theirs = (await _db.customSelect('PRAGMA src.user_version').getSingle()).read<int>('user_version');
      final ours = _db.schemaVersion;
      if (theirs != ours) throw MergeSchemaMismatchException(theirs, ours);

      return await _db.transaction(() async {
        final maps = await _buildMaps();
        for (final kind in _mapKinds) {
          await _db.customStatement('DROP TABLE IF EXISTS temp.merge_map_$kind');
          await _db.customStatement('CREATE TEMP TABLE merge_map_$kind (src TEXT PRIMARY KEY, dst TEXT NOT NULL)');
          for (final e in (maps[kind] ?? const <String, String>{}).entries) {
            await _db.customStatement('INSERT INTO temp.merge_map_$kind (src, dst) VALUES (?, ?)', [e.key, e.value]);
          }
        }

        final added = <String, int>{};
        for (final rule in _rules) {
          added[rule.table] = await _copyMissing(rule);
        }
        final washesUpdated = await _applyProgress();
        await _rebuildWalletBalances();
        await _rebuildPackageRemaining();

        for (final kind in _mapKinds) {
          await _db.customStatement('DROP TABLE IF EXISTS temp.merge_map_$kind');
        }

        final report = MergeReport(
          added: added,
          customersMatched: maps['customer']!.length,
          vehiclesMatched: maps['vehicle']!.length,
          staffMatched: maps['user']!.length,
          washesUpdated: washesUpdated,
        );
        await recordAudit(
          _db,
          action: AuditAction.deviceMerge,
          actorId: actorId,
          entityType: 'Backup',
          entityId: sourceLabel,
          metadata: {
            'source': sourceLabel,
            'added': {for (final e in added.entries) if (e.value > 0) e.key: e.value},
            'washesUpdated': washesUpdated,
            'customersMatched': report.customersMatched,
            'vehiclesMatched': report.vehiclesMatched,
          },
        );
        return report;
      });
    } finally {
      await _db.customStatement('DETACH DATABASE src');
    }
  }

  /// Lesotho numbers are written with or without +266 and spaces; compare
  /// on the national digits.
  static String _phoneKey(String phone) {
    var digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('00')) digits = digits.substring(2);
    if (digits.startsWith('266') && digits.length > 8) digits = digits.substring(3);
    return digits;
  }

  static String _nameKey(String name) => name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  /// For each entity kind, incoming ids that aren't here but match an
  /// existing record by its natural key → that record's id.
  Future<Map<String, Map<String, String>>> _buildMaps() async {
    Future<Map<String, String>> byKey(String table, String keyColumn, String Function(String) normalize) async {
      final ours = await _db.customSelect('SELECT id, $keyColumn AS k FROM main.$table').get();
      final oursIds = ours.map((r) => r.read<String>('id')).toSet();
      final oursByKey = <String, String>{};
      for (final r in ours) {
        final k = normalize(r.read<String>('k'));
        if (k.isNotEmpty) oursByKey.putIfAbsent(k, () => r.read<String>('id'));
      }
      final theirs = await _db.customSelect('SELECT id, $keyColumn AS k FROM src.$table').get();
      final map = <String, String>{};
      for (final r in theirs) {
        final id = r.read<String>('id');
        if (oursIds.contains(id)) continue;
        final match = oursByKey[normalize(r.read<String>('k'))];
        if (match != null) map[id] = match;
      }
      return map;
    }

    return {
      'user': await byKey('local_users', 'username', _nameKey),
      'customer': await byKey('local_customers', 'phone', _phoneKey),
      'vehicle': await byKey('local_vehicles', 'reg_number_normalized', _nameKey),
      'service': await byKey('local_wash_services', 'name', _nameKey),
      'extra': await byKey('local_wash_extras', 'name', _nameKey),
      'category': await byKey('local_expense_categories', 'name', _nameKey),
      'package': await byKey('local_prepaid_packages', 'name', _nameKey),
    };
  }

  Future<List<String>> _columns(String schema, String table) async =>
      (await _db.customSelect("PRAGMA $schema.table_info('$table')").get()).map((r) => r.read<String>('name')).toList();

  Future<int> _copyMissing(_TableRule rule) async {
    final theirs = await _columns('src', rule.table);
    if (theirs.isEmpty) return 0;
    final cols = (await _columns('main', rule.table)).where(theirs.contains).toList();

    final exprs = cols.map((c) {
      final override = rule.overrides[c];
      if (override != null) return override;
      final kind = rule.maps[c];
      if (kind != null) return 'COALESCE((SELECT dst FROM temp.merge_map_$kind WHERE src = s.$c), s.$c)';
      return 's.$c';
    });
    final where = rule.skipIfMapped == null ? '' : ' WHERE s.id NOT IN (SELECT src FROM temp.merge_map_${rule.skipIfMapped})';
    await _db.customStatement(
      'INSERT OR IGNORE INTO main.${rule.table} (${cols.join(', ')}) SELECT ${exprs.join(', ')} FROM src.${rule.table} s$where',
    );
    return (await _db.customSelect('SELECT changes() AS n').getSingle()).read<int>('n');
  }

  /// Records that exist on both devices but moved further along on the
  /// other one: a wash finished or cancelled there, a payment voided there,
  /// a reward redeemed or expired there. Never moves anything backwards.
  Future<int> _applyProgress() async {
    const washRank = "CASE {s} WHEN 'WAITING' THEN 0 WHEN 'WASHING' THEN 1 WHEN 'READY' THEN 2 WHEN 'COMPLETED' THEN 3 WHEN 'CANCELLED' THEN 4 ELSE -1 END";
    await _db.customStatement('''
      UPDATE main.local_wash_orders AS m
      SET status = s.status, completed_at = s.completed_at, cancelled_at = s.cancelled_at, cancel_reason = s.cancel_reason
      FROM src.local_wash_orders AS s
      WHERE m.id = s.id AND ${washRank.replaceAll('{s}', 's.status')} > ${washRank.replaceAll('{s}', 'm.status')}
    ''');
    final washes = (await _db.customSelect('SELECT changes() AS n').getSingle()).read<int>('n');

    await _db.customStatement('''
      UPDATE main.local_payments AS m
      SET voided = 1, voided_at = s.voided_at
      FROM src.local_payments AS s
      WHERE m.id = s.id AND s.voided = 1 AND m.voided = 0
    ''');

    await _db.customStatement('''
      UPDATE main.local_loyalty_rewards AS m
      SET status = s.status, redeemed_wash_order_id = s.redeemed_wash_order_id, redeemed_at = s.redeemed_at, expired_at = s.expired_at
      FROM src.local_loyalty_rewards AS s
      WHERE m.id = s.id AND m.status = 'AVAILABLE' AND s.status <> 'AVAILABLE'
    ''');
    return washes;
  }

  /// Wallet balance = sum of the customer's ledger, for every customer the
  /// other device's ledger mentions.
  Future<void> _rebuildWalletBalances() async {
    final customers = await _db.customSelect('''
      SELECT DISTINCT COALESCE((SELECT dst FROM temp.merge_map_customer WHERE src = l.customer_id), l.customer_id) AS cid
      FROM src.local_prepaid_wallet_ledger l
    ''').get();
    for (final row in customers) {
      final cid = row.read<String>('cid');
      final sum = (await _db.customSelect(
        'SELECT COALESCE(SUM(amount), 0) AS total FROM main.local_prepaid_wallet_ledger WHERE customer_id = ?',
        variables: [Variable.withString(cid)],
      ).getSingle())
          .read<int>('total');
      await _db.into(_db.localPrepaidWallets).insertOnConflictUpdate(
            LocalPrepaidWalletsCompanion.insert(customerId: cid, balance: sum, asOf: DateTime.now()),
          );
    }
  }

  /// Washes remaining = the package's wash count minus uses whose wash
  /// still stands (a voided payment gives its package wash back), for every
  /// purchase the other device knows about.
  Future<void> _rebuildPackageRemaining() async {
    await _db.customStatement('''
      UPDATE main.local_prepaid_package_purchases AS pp
      SET remaining_count = MAX(0,
        (SELECT pk.wash_count FROM main.local_prepaid_packages pk WHERE pk.id = pp.package_id)
        - (SELECT COUNT(*) FROM main.local_prepaid_package_usage u
           WHERE u.purchase_id = pp.id
             AND NOT EXISTS (
               SELECT 1 FROM main.local_payments pay
               JOIN main.local_payment_components pc ON pc.payment_id = pay.id
               WHERE pay.wash_order_id = u.wash_order_id AND pay.voided = 1 AND pc.method = 'PACKAGE')))
      WHERE pp.id IN (SELECT id FROM src.local_prepaid_package_purchases)
        AND EXISTS (SELECT 1 FROM main.local_prepaid_packages pk WHERE pk.id = pp.package_id)
    ''');
  }
}

final deviceMergeServiceProvider = Provider<DeviceMergeService>(
  (ref) => DeviceMergeService(ref.watch(appDatabaseProvider), ref.watch(backupRepositoryProvider)),
);
