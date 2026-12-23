import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import 'app_database.dart';
import 'auto_backup_service.dart';
import 'backup_repository.dart';
import 'sync/synced_database.dart';

/// Automatic backups while the app is closed.
///
/// Android's WorkManager runs [backgroundBackupDispatcher] about once an
/// hour in a separate, headless copy of the app: it opens the database,
/// runs the same [AutoBackupService.runIfDue] the in-app timer uses, and
/// closes it again. Android decides the exact moment (it batches jobs to
/// save battery, and may wait longer when the phone is idle or in battery
/// saver), so the hour is a minimum, not a promise.
const backgroundBackupTaskName = 'de_nest_auto_backup';

@pragma('vm:entry-point')
void backgroundBackupDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    // A plain second connection to the app's synced database file — not a
    // second PowerSync instance, and no schema work. Nothing to back up
    // until the app has created the file.
    final file = await syncedDatabaseFile();
    if (!await file.exists()) return true;
    final db = AppDatabase.peer(file);
    try {
      final service = AutoBackupService(BackupRepository(db), DeviceSecretStore(), defaultCloudBackupClient());
      await service.runIfDue(); // never throws; errors show on the Backups screen
    } finally {
      await db.close();
    }
    return true;
  });
}

/// Registers the hourly job once; later calls keep the existing schedule.
/// The job itself checks whether automatic backups are switched on, so it
/// can be registered unconditionally.
Future<void> scheduleBackgroundBackups() async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    await Workmanager().initialize(backgroundBackupDispatcher);
    await Workmanager().registerPeriodicTask(
      backgroundBackupTaskName,
      backgroundBackupTaskName,
      frequency: AutoBackupService.backupInterval,
      initialDelay: const Duration(minutes: 15),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  } catch (e) {
    debugPrint('Could not schedule background backups: $e');
  }
}
