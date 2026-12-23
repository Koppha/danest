import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'app_database.dart';
import 'sync/synced_database.dart';
import 'database_provider.dart';

const _uuid = Uuid();
final _random = Random.secure();

class InvalidBackupFileException implements Exception {
  @override
  String toString() => "This doesn't look like a De Nest backup file";
}

class WrongBackupPasswordException implements Exception {
  @override
  String toString() => 'Wrong password, or the file is corrupted';
}

Uint8List _randomBytes(int length) => Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

/// Local encrypted backups — no service-account key baked into the app to
/// leak, no OAuth setup required to get a working backup at all. The user
/// picks a password at backup time and must remember it to restore: the
/// key is derived from it (PBKDF2, random per-backup salt), never stored
/// anywhere. A Drive-upload path can sit on top of this later without
/// changing the format, once someone actually has an OAuth client ready.
///
/// Files land in this device's own external app-storage folder. Newer
/// Android versions hide that folder from other apps, so moving a backup to
/// another device goes through the Backups screen: Share hands the file to
/// the system share sheet (Drive, WhatsApp, email…), and Import copies a
/// picked file back in via [importBackupFile].
class BackupRepository {
  final AppDatabase _db;
  BackupRepository(this._db);

  static const _magic = [0x44, 0x4E, 0x42, 0x01]; // "DNB" + format version 1
  static const _saltLength = 16;
  static final _kdf = Pbkdf2.hmacSha256(iterations: 200000, bits: 256);
  static final _cipher = AesGcm.with256bits();

  Future<Directory> _backupDirectory() async {
    final base = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'backups'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  // The key derivation is deliberately expensive (that's its entire point),
  // and this package's pure-Dart PBKDF2 runs it on whatever isolate calls
  // it — so both directions run on a background isolate, keeping the UI
  // fully responsive during the seconds of CPU work instead of relying on
  // the library's cooperative 1ms-pause-every-2000-iterations yielding.
  Future<Uint8List> _encrypt(Uint8List clearBytes, String password) {
    final salt = _randomBytes(_saltLength);
    return Isolate.run(() async {
      final secretKey = await _kdf.deriveKeyFromPassword(password: password, nonce: salt);
      final secretBox = await _cipher.encrypt(clearBytes, secretKey: secretKey);
      return Uint8List.fromList([..._magic, ...salt, ...secretBox.concatenation()]);
    });
  }

  Future<Uint8List> _decrypt(Uint8List payload, String password) {
    if (payload.length < _magic.length + _saltLength || !_startsWithMagic(payload)) {
      throw InvalidBackupFileException();
    }
    final salt = payload.sublist(_magic.length, _magic.length + _saltLength);
    final rest = payload.sublist(_magic.length + _saltLength);
    return Isolate.run(() async {
      final secretBox = SecretBox.fromConcatenation(rest, nonceLength: _cipher.nonceLength, macLength: _cipher.macAlgorithm.macLength);
      final secretKey = await _kdf.deriveKeyFromPassword(password: password, nonce: salt);
      try {
        return Uint8List.fromList(await _cipher.decrypt(secretBox, secretKey: secretKey));
      } on SecretBoxAuthenticationError {
        // Mapped inside the isolate so what crosses back is our own
        // exception type, not the library's.
        throw WrongBackupPasswordException();
      }
    });
  }

  bool _startsWithMagic(Uint8List payload) {
    for (var i = 0; i < _magic.length; i++) {
      if (payload[i] != _magic[i]) return false;
    }
    return true;
  }

  /// A clean, checkpoint-safe snapshot of the live database — VACUUM INTO
  /// is SQLite's own mechanism for this, so there's no manual WAL-file
  /// juggling to get right (or wrong) here.
  Future<Uint8List> _snapshotDatabase() async {
    final tempDir = await getTemporaryDirectory();
    final tempPath = p.join(tempDir.path, 'de_nest_snapshot_${_uuid.v4()}.sqlite');
    await _db.customStatement('VACUUM INTO ?', [tempPath]);
    final tempFile = File(tempPath);
    try {
      return await tempFile.readAsBytes();
    } finally {
      if (await tempFile.exists()) await tempFile.delete();
    }
  }

  static const autoBackupPrefix = 'de_nest_auto';

  /// [prefix] names the file; automatic backups use [autoBackupPrefix] so
  /// [pruneAutoBackups] can tell them apart from ones a person made.
  Future<LocalBackupRun> backupNow({required String password, String prefix = 'de_nest_backup'}) async {
    final id = _uuid.v4();
    try {
      final clearBytes = await _snapshotDatabase();
      final payload = await _encrypt(clearBytes, password);

      final dir = await _backupDirectory();
      final fileName = '${prefix}_${DateTime.now().millisecondsSinceEpoch}.denc';
      final outFile = File(p.join(dir.path, fileName));
      await outFile.writeAsBytes(payload);

      await _db.into(_db.localBackupRuns).insert(
            LocalBackupRunsCompanion.insert(id: id, filePath: outFile.path, sizeBytes: payload.length, status: 'SUCCESS'),
          );
    } catch (e) {
      await _db.into(_db.localBackupRuns).insert(
            LocalBackupRunsCompanion.insert(id: id, filePath: '', sizeBytes: 0, status: 'FAILED', errorMessage: Value(e.toString())),
          );
      rethrow;
    }
    return (await (_db.select(_db.localBackupRuns)..where((r) => r.id.equals(id))).getSingle());
  }

  /// Decrypts a backup file, returning the raw sqlite bytes inside it.
  /// Used both to actually restore, and (with the bytes just thrown away)
  /// to let a manager verify a backup is readable without touching this
  /// device's live database at all.
  Future<Uint8List> decryptBackup(File file, {required String password}) async {
    final payload = await file.readAsBytes();
    return _decrypt(payload, password);
  }

  /// [decryptBackup] for a backup already in memory (e.g. just downloaded).
  Future<Uint8List> decryptBytes(Uint8List payload, {required String password}) => _decrypt(payload, password);

  Future<List<LocalBackupRun>> history() => (_db.select(_db.localBackupRuns)..orderBy([(r) => OrderingTerm.desc(r.createdAt)])).get();

  /// Scans the backups folder directly rather than trusting [history] (a
  /// local table in the very database that might be about to get
  /// replaced) — this is what makes restoring possible at all after a
  /// reinstall/wipe, or a `.denc` file copied in from a different device,
  /// neither of which this device's own history table would know about.
  Future<List<File>> availableBackupFiles() async {
    final dir = await _backupDirectory();
    final entries = await dir.list().toList();
    final files = entries.whereType<File>().where((f) => f.path.endsWith('.denc')).toList();
    files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    return files;
  }

  /// Deletes all but the newest [keep] automatic backups from this device,
  /// along with their history rows. Backups a person made, imported files
  /// and pre-restore safety copies are never touched.
  Future<int> pruneAutoBackups({required int keep}) async {
    final autos = (await availableBackupFiles()).where((f) => p.basename(f.path).startsWith('${autoBackupPrefix}_')).toList();
    if (autos.length <= keep) return 0;
    final doomed = autos.sublist(keep); // availableBackupFiles is newest first
    for (final f in doomed) {
      await f.delete();
      await (_db.delete(_db.localBackupRuns)..where((r) => r.filePath.equals(f.path))).go();
    }
    return doomed.length;
  }

  /// Copies a backup file from elsewhere (e.g. picked out of Google Drive or
  /// Downloads) into this device's backups folder, so it can be restored
  /// and also shows up in the restore list later. Only the file header is
  /// checked here: the password isn't known yet. A file with the same name
  /// already in the folder is kept, and the copy gets a numbered suffix.
  Future<File> importBackupFile(File source) async {
    final raf = await source.open();
    final header = await raf.read(_magic.length + _saltLength);
    await raf.close();
    if (header.length < _magic.length + _saltLength || !_startsWithMagic(header)) {
      throw InvalidBackupFileException();
    }

    final dir = await _backupDirectory();
    final base = p.basenameWithoutExtension(source.path);
    var target = File(p.join(dir.path, '$base.denc'));
    for (var n = 1; await target.exists(); n++) {
      target = File(p.join(dir.path, '${base}_$n.denc'));
    }
    return source.copy(target.path);
  }

  /// Replaces this device's data with the contents of [backupFile]. There
  /// is no path back into the running app after this succeeds — the
  /// caller must fully exit the process (see backups_screen.dart).
  ///
  /// The decrypted backup is parked as the "restore pending" file and the
  /// synced database is deleted; the next launch creates a fresh one and
  /// imports the backup into it (importIntoFreshDatabase). Importing rather
  /// than swapping files is what lets a backup from before cloud sync, or
  /// from any older version of the app, still restore.
  ///
  /// Before anything is touched, the *current* data is itself snapshotted
  /// and encrypted (with the same password, so restoring doesn't demand
  /// inventing a second one) as a safety net against picking the wrong
  /// file — it lands in the same backups folder, discoverable the same way
  /// as any other backup.
  Future<void> restoreFrom(File backupFile, {required String password}) async {
    final clearBytes = await decryptBackup(backupFile, password: password);

    final preRestorePayload = await _encrypt(await _snapshotDatabase(), password);
    final dir = await _backupDirectory();
    final safetyFile = File(p.join(dir.path, 'de_nest_pre_restore_${DateTime.now().millisecondsSinceEpoch}.denc'));
    await safetyFile.writeAsBytes(preRestorePayload);

    final pending = await restorePendingFile();
    await pending.parent.create(recursive: true);
    await pending.writeAsBytes(clearBytes, flush: true);

    // Must close before deleting the file out from under the live
    // connection (closing the app's database closes PowerSync too).
    await _db.close();

    final dbFile = await syncedDatabaseFile();
    for (final suffix in ['', '-wal', '-shm']) {
      final file = File('${dbFile.path}$suffix');
      if (await file.exists()) await file.delete();
    }
  }
}

final backupRepositoryProvider = Provider<BackupRepository>((ref) => BackupRepository(ref.watch(appDatabaseProvider)));
