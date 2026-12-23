import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/sync/synced_database.dart';
import 'package:de_nest/data/local/backup_repository.dart';

class _FakePathProvider extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String tempDirPath;
  _FakePathProvider(this.tempDirPath);

  @override
  Future<String?> getTemporaryPath() async => tempDirPath;
  @override
  Future<String?> getApplicationDocumentsPath() async => tempDirPath;
  @override
  Future<String?> getExternalStoragePath() async => tempDirPath;
}

void main() {
  late Directory tempDir;
  late AppDatabase db;
  late BackupRepository backups;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('de_nest_backup_test');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    backups = BackupRepository(db);
    await db.into(db.localWashServices).insert(
          LocalWashServicesCompanion.insert(id: 'svc-1', name: 'Standard Wash', tier: 'standard', basePrice: 6000, durationMinutes: 15),
        );
  });

  tearDown(() async {
    await db.close();
    await tempDir.delete(recursive: true);
  });

  test('backupNow writes an encrypted file and records a SUCCESS run', () async {
    final run = await backups.backupNow(password: 'correct horse battery staple');

    expect(run.status, 'SUCCESS');
    expect(run.sizeBytes, greaterThan(0));
    expect(File(run.filePath).existsSync(), isTrue);

    final history = await backups.history();
    expect(history, hasLength(1));
    expect(history.single.id, run.id);
  });

  test('importBackupFile copies a backup from elsewhere into the backups folder, where restore can find it', () async {
    final run = await backups.backupNow(password: 'correct horse battery staple');
    // Simulate the file arriving from Drive: it lives outside the backups
    // folder, and the original is gone from it.
    final downloads = await Directory(p.join(tempDir.path, 'downloads')).create();
    final incoming = await File(run.filePath).copy(p.join(downloads.path, 'from_drive.denc'));
    await File(run.filePath).delete();

    final imported = await backups.importBackupFile(incoming);

    expect(p.basename(imported.path), 'from_drive.denc');
    expect((await backups.availableBackupFiles()).map((f) => f.path), contains(imported.path));
    await backups.decryptBackup(imported, password: 'correct horse battery staple');
  });

  test('importBackupFile never overwrites an existing file with the same name', () async {
    final run = await backups.backupNow(password: 'correct horse battery staple');
    final downloads = await Directory(p.join(tempDir.path, 'downloads')).create();
    final incoming = await File(run.filePath).copy(p.join(downloads.path, p.basename(run.filePath)));

    final imported = await backups.importBackupFile(incoming);

    expect(imported.path, isNot(run.filePath));
    expect(p.basename(imported.path), endsWith('_1.denc'));
    expect(File(run.filePath).existsSync(), isTrue);
  });

  test('importBackupFile rejects a file that is not a De Nest backup, without copying it', () async {
    final notABackup = await File(p.join(tempDir.path, 'holiday_photo.jpg')).writeAsBytes(List.filled(64, 7));
    final tiny = await File(p.join(tempDir.path, 'tiny.denc')).writeAsBytes([1, 2]);

    await expectLater(backups.importBackupFile(notABackup), throwsA(isA<InvalidBackupFileException>()));
    await expectLater(backups.importBackupFile(tiny), throwsA(isA<InvalidBackupFileException>()));
    expect(await backups.availableBackupFiles(), isEmpty);
  });

  test('the exported file is not readable as plain sqlite — it is actually encrypted', () async {
    final run = await backups.backupNow(password: 'correct horse battery staple');
    final rawBytes = await File(run.filePath).readAsBytes();
    // A real (unencrypted) sqlite file starts with this exact 16-byte header.
    const sqliteHeader = 'SQLite format 3\x00';
    expect(String.fromCharCodes(rawBytes.take(sqliteHeader.length)), isNot(sqliteHeader));
  });

  test('decrypting with the correct password recovers a real, queryable sqlite database', () async {
    final run = await backups.backupNow(password: 'correct horse battery staple');

    final clearBytes = await backups.decryptBackup(File(run.filePath), password: 'correct horse battery staple');
    const sqliteHeader = 'SQLite format 3\x00';
    expect(String.fromCharCodes(clearBytes.take(sqliteHeader.length)), sqliteHeader);

    final restoredPath = p.join(tempDir.path, 'restored.sqlite');
    await File(restoredPath).writeAsBytes(clearBytes);
    final restoredDb = AppDatabase.forTesting(NativeDatabase(File(restoredPath)));
    final services = await restoredDb.select(restoredDb.localWashServices).get();
    expect(services, hasLength(1));
    expect(services.single.name, 'Standard Wash');
    await restoredDb.close();
  });

  test('decrypting with the wrong password fails instead of silently returning garbage', () async {
    final run = await backups.backupNow(password: 'correct horse battery staple');

    await expectLater(
      backups.decryptBackup(File(run.filePath), password: 'wrong password'),
      throwsA(isA<WrongBackupPasswordException>()),
    );
  });

  test('decrypting a file that is not a De Nest backup at all is rejected cleanly', () async {
    final notABackup = File(p.join(tempDir.path, 'not_a_backup.txt'));
    await notABackup.writeAsBytes([1, 2, 3, 4, 5]);

    await expectLater(
      backups.decryptBackup(notABackup, password: 'anything'),
      throwsA(isA<InvalidBackupFileException>()),
    );
  });

  group('availableBackupFiles', () {
    test('finds a .denc file sitting in the backups folder even with no matching history row', () async {
      // Simulates a backup made on a different device (or before a
      // reinstall wiped this one's LocalBackupRuns) and copied in by hand
      // — availableBackupFiles must not depend on the history table.
      final backupsDir = Directory(p.join(tempDir.path, 'backups'));
      await backupsDir.create(recursive: true);
      await File(p.join(backupsDir.path, 'from_another_device.denc')).writeAsBytes([1, 2, 3]);

      final files = await backups.availableBackupFiles();
      expect(files.map((f) => p.basename(f.path)), contains('from_another_device.denc'));

      final history = await backups.history();
      expect(history, isEmpty); // confirms it really isn't in the history table
    });

    test('ignores non-.denc files in the same folder', () async {
      final backupsDir = Directory(p.join(tempDir.path, 'backups'));
      await backupsDir.create(recursive: true);
      await File(p.join(backupsDir.path, 'notes.txt')).writeAsBytes([1]);

      final files = await backups.availableBackupFiles();
      expect(files, isEmpty);
    });
  });

  group('restoreFrom', () {
    test('parks the decrypted backup for the next launch to import, and deletes the synced database', () async {
      final run = await backups.backupNow(password: 'correct horse battery staple');

      final syncedFile = await syncedDatabaseFile();
      await syncedFile.parent.create(recursive: true);
      await syncedFile.writeAsBytes([9, 9, 9]); // stand-in for the live synced database
      await File('${syncedFile.path}-wal').writeAsBytes([1]);

      await backups.restoreFrom(File(run.filePath), password: 'correct horse battery staple');

      expect(await syncedFile.exists(), isFalse);
      expect(await File('${syncedFile.path}-wal').exists(), isFalse);
      final pending = await restorePendingFile();
      final restoredDb = AppDatabase.forTesting(NativeDatabase(pending));
      final services = await restoredDb.select(restoredDb.localWashServices).get();
      expect(services.single.name, 'Standard Wash');
      await restoredDb.close();
    });

    test('closes the live connection so nothing can write through it once the file is gone', () async {
      final run = await backups.backupNow(password: 'correct horse battery staple');

      await backups.restoreFrom(File(run.filePath), password: 'correct horse battery staple');

      await expectLater(db.select(db.localWashServices).get(), throwsA(anything));
    });

    test('snapshots the current data as a safety net, encrypted with the same password, first', () async {
      final run = await backups.backupNow(password: 'correct horse battery staple');

      final beforeCount = (await backups.availableBackupFiles()).length;
      await backups.restoreFrom(File(run.filePath), password: 'correct horse battery staple');
      final filesAfter = await backups.availableBackupFiles();

      expect(filesAfter.length, beforeCount + 1);
      final safetyFile = filesAfter.firstWhere((f) => p.basename(f.path).contains('pre_restore'));
      final decryptedSafety = await backups.decryptBackup(safetyFile, password: 'correct horse battery staple');
      const sqliteHeader = 'SQLite format 3\x00';
      expect(String.fromCharCodes(decryptedSafety.take(sqliteHeader.length)), sqliteHeader);
    });

    test('a wrong password is rejected before anything is touched', () async {
      final run = await backups.backupNow(password: 'correct horse battery staple');

      final syncedFile = await syncedDatabaseFile();
      await syncedFile.parent.create(recursive: true);
      await syncedFile.writeAsBytes([1, 2, 3]);

      await expectLater(
        backups.restoreFrom(File(run.filePath), password: 'wrong password'),
        throwsA(isA<WrongBackupPasswordException>()),
      );

      expect(await syncedFile.readAsBytes(), [1, 2, 3]);
      expect(await (await restorePendingFile()).exists(), isFalse);
      await db.select(db.localWashServices).get(); // must not throw
    });
  });
}
