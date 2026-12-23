import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:powersync/powersync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/cloud_config.dart';
import '../app_database.dart';
import '../auto_backup_service.dart';
import '../database_provider.dart';
import '../derived_totals.dart';
import 'supabase_connector.dart';
import 'synced_database.dart';

/// Keeps this device connected to cloud sync whenever a cloud login is
/// saved, and rebuilds the running totals after every download.
class CloudSync {
  static const lastRejectedKey = 'cloud_sync_last_rejected';

  final AppDatabase _db;
  final AutoBackupService _account;
  StreamSubscription<SyncStatus>? _statusSub;
  DateTime? _lastSyncedAt;
  bool _disposed = false;

  CloudSync(this._db, this._account);

  Future<void> start() async {
    if (!cloudSyncAvailable) return;
    try {
      await _db.customSelect('SELECT 1').get(); // opens the database, and with it PowerSync
      final powerSync = await appPowerSync;
      if (_disposed) return;
      _statusSub = powerSync.statusStream.listen(_onStatus);
      await reconnect();
    } catch (e, st) {
      debugPrint('Cloud sync did not start: $e\n$st');
    }
  }

  /// Connects with the saved cloud login, or disconnects if there is none.
  /// Call after the login changes.
  Future<void> reconnect() async {
    if (!cloudSyncAvailable || _disposed) return;
    final powerSync = await appPowerSync;
    if (!await _account.hasCloudLogin()) {
      await powerSync.disconnect();
      return;
    }
    await powerSync.connect(
      connector: SupabaseConnector(
        accessToken: _account.cloudAccessToken,
        onRejectedUpload: (message) async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(lastRejectedKey, '${DateTime.now().toIso8601String()} $message');
        },
      ),
    );
  }

  void _onStatus(SyncStatus status) {
    final synced = status.lastSyncedAt;
    if (synced != null && synced != _lastSyncedAt) {
      _lastSyncedAt = synced;
      unawaited(rebuildDerivedTotals(_db).catchError((Object e) => debugPrint('Rebuilding totals failed: $e')));
    }
  }

  void dispose() {
    _disposed = true;
    unawaited(_statusSub?.cancel());
  }
}

final cloudSyncProvider = Provider<CloudSync>((ref) {
  final sync = CloudSync(ref.watch(appDatabaseProvider), ref.watch(autoBackupServiceProvider));
  ref.onDispose(sync.dispose);
  unawaited(sync.start());
  return sync;
});

/// Whether this device syncs: the build has cloud sync and a cloud login
/// is saved. Invalidate after the login changes.
final cloudSyncOnProvider = FutureProvider<bool>((ref) async {
  if (!cloudSyncAvailable) return false;
  return ref.watch(autoBackupServiceProvider).hasCloudLogin();
});

/// Live sync state for the app bar; null when cloud sync isn't in this build.
final cloudSyncStatusProvider = StreamProvider<SyncStatus?>((ref) async* {
  if (!cloudSyncAvailable) {
    yield null;
    return;
  }
  final powerSync = await appPowerSync;
  yield powerSync.currentStatus;
  yield* powerSync.statusStream;
});
