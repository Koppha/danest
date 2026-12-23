// Every backup runs the real 200k-iteration key derivation; the pruning
// test makes ten of them. Under full-suite load that can pass the default
// 30s, and a timed-out test keeps running into the next one's setUp.
@Timeout(Duration(minutes: 3))
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/auto_backup_service.dart';
import 'package:de_nest/data/local/backup_repository.dart';
import 'package:de_nest/data/local/cloud_backup_client.dart';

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

class _MemorySecrets implements SecretStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// An in-memory bucket. `files` keeps insertion order; list() returns
/// newest first like the real server's created_at sort.
class _FakeCloud extends CloudBackupClient {
  final files = <String, Uint8List>{};
  String email = 'owner@denest.test';
  String password = 'cloud-pass';
  bool failUploads = false;
  int signIns = 0;

  _FakeCloud() : super(baseUrl: 'https://fake', anonKey: 'k', bucket: 'backups');

  @override
  Future<String> signIn(String e, String pw) async {
    signIns++;
    if (e != email || pw != password) throw CloudSignInException('Wrong cloud backup email or password');
    return 'tok';
  }

  @override
  Future<void> upload(String token, File file, String name) async {
    if (failUploads) throw CloudBackupException('Could not reach the backup server.');
    files[name] = await file.readAsBytes();
  }

  @override
  Future<List<String>> listFolders(String token) async =>
      files.keys.where((k) => k.contains('/')).map((k) => k.split('/').first).toSet().toList();

  @override
  Future<List<CloudBackupEntry>> list(String token, {String folder = ''}) async => files.entries
      .toList()
      .reversed
      .where((e) => folder.isEmpty ? !e.key.contains('/') : e.key.startsWith('$folder/'))
      .map((e) => CloudBackupEntry(folder: folder, name: folder.isEmpty ? e.key : e.key.substring(folder.length + 1), sizeBytes: e.value.length))
      .toList();

  @override
  Future<Uint8List> download(String token, String name) async => files[name]!;

  @override
  Future<void> delete(String token, List<String> names) async => names.forEach(files.remove);
}

const _backupPw = 'backup-password-1';

void main() {
  late Directory tempDir;
  late AppDatabase db;
  late BackupRepository backups;
  late _MemorySecrets secrets;
  late _FakeCloud cloud;
  late AutoBackupService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('de_nest_auto_backup_test');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    backups = BackupRepository(db);
    secrets = _MemorySecrets();
    cloud = _FakeCloud();
    service = AutoBackupService(backups, secrets, cloud, keepOnDevice: 3, keepInCloud: 4);
  });

  tearDown(() async {
    await db.close();
    await tempDir.delete(recursive: true);
  });

  Future<List<String>> localNames() async => (await backups.availableBackupFiles()).map((f) => p.basename(f.path)).toList();

  test('does nothing until turned on', () async {
    await service.runIfDue();
    expect(await localNames(), isEmpty);
  });

  test('turning on requires a backup password', () async {
    await expectLater(service.configure(enabled: true), throwsA(isA<StateError>()));
    expect((await service.status()).enabled, isFalse);
  });

  test('cloud copies need a device name', () async {
    await expectLater(
      service.configure(enabled: true, backupPassword: _backupPw, cloudEmail: 'owner@denest.test', cloudPassword: 'cloud-pass'),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('name'))),
    );
    expect(AutoBackupService.folderFor('  Counter #1 '), 'counter-1');
  });

  test('wrong cloud credentials are rejected before anything is saved', () async {
    await expectLater(
      service.configure(enabled: true, backupPassword: _backupPw, cloudEmail: 'owner@denest.test', cloudPassword: 'wrong', deviceName: 'Counter'),
      throwsA(isA<CloudSignInException>()),
    );
    final s = await service.status();
    expect(s.enabled, isFalse);
    expect(s.cloudEmail, isNull);
    expect(s.hasBackupPassword, isFalse);
  });

  test('first run makes an automatic backup and uploads it into the device folder; a second run within the hour does neither', () async {
    await service.configure(enabled: true, backupPassword: _backupPw, cloudEmail: 'owner@denest.test', cloudPassword: 'cloud-pass', deviceName: 'Counter 1');

    await service.runIfDue();
    final names = await localNames();
    expect(names, hasLength(1));
    expect(names.single, startsWith('${BackupRepository.autoBackupPrefix}_'));
    expect(cloud.files.keys, ['counter-1/${names.single}']);

    final s = await service.status();
    expect(s.cloudReady, isTrue);
    expect(s.lastCloudUploadAt, isNotNull);
    expect(s.lastError, isNull);

    final signInsBefore = cloud.signIns;
    await service.runIfDue();
    expect(await localNames(), hasLength(1));
    expect(cloud.signIns, signInsBefore, reason: 'already uploaded — no need to contact the server');

    // The uploaded copy really is restorable with the backup password.
    final downloaded = await service.downloadCloudBackup('counter-1/${names.single}');
    await backups.decryptBackup(downloaded, password: _backupPw);
  });

  test('a backup is due again once the newest is an hour old', () async {
    await service.configure(enabled: true, backupPassword: _backupPw);
    await service.runIfDue();
    await Future<void>.delayed(const Duration(milliseconds: 5)); // distinct file timestamps

    await service.runIfDue(now: DateTime.now().add(const Duration(minutes: 59)));
    expect(await localNames(), hasLength(1));

    await service.runIfDue(now: DateTime.now().add(const Duration(minutes: 61)));
    expect(await localNames(), hasLength(2));
  });

  test('only the newest automatic backups stay on the device; manual ones are never pruned', () async {
    await service.configure(enabled: true, backupPassword: _backupPw);
    final manual = await backups.backupNow(password: _backupPw);
    for (var hour = 1; hour <= 5; hour++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await service.runIfDue(now: DateTime.now().add(Duration(hours: hour)));
    }

    final names = await localNames();
    expect(names.where((n) => n.startsWith('${BackupRepository.autoBackupPrefix}_')), hasLength(service.keepOnDevice));
    expect(names, contains(p.basename(manual.filePath)));
    // History rows of pruned files are gone too, so nothing offers to Share a missing file.
    final history = await backups.history();
    for (final run in history) {
      expect(File(run.filePath).existsSync(), isTrue);
    }
  });

  test('a failed upload is recorded and retried on the next tick without a new backup', () async {
    await service.configure(enabled: true, backupPassword: _backupPw, cloudEmail: 'owner@denest.test', cloudPassword: 'cloud-pass', deviceName: 'Counter 1');
    cloud.failUploads = true;

    await service.runIfDue();
    expect(cloud.files, isEmpty);
    expect((await service.status()).lastError, contains('Could not reach'));

    cloud.failUploads = false;
    await service.runIfDue();
    expect(await localNames(), hasLength(1));
    expect(cloud.files, hasLength(1));
    expect((await service.status()).lastError, isNull);
  });

  test('uploadLatestIfNeeded sends a manual backup straight away, once', () async {
    await service.configure(enabled: false, cloudEmail: 'owner@denest.test', cloudPassword: 'cloud-pass', deviceName: 'Counter 1');
    final run = await backups.backupNow(password: _backupPw);

    expect(await service.uploadLatestIfNeeded(), isTrue);
    expect(cloud.files.keys, ['counter-1/${p.basename(run.filePath)}']);
    expect(await service.uploadLatestIfNeeded(), isFalse);
  });

  test("the cloud keeps only this device's newest backups, and never touches other devices' folders", () async {
    await service.configure(enabled: false, cloudEmail: 'owner@denest.test', cloudPassword: 'cloud-pass', deviceName: 'Counter 1');
    for (var i = 0; i < 6; i++) {
      cloud.files['counter-1/old_$i.denc'] = Uint8List(1);
      cloud.files['admin/theirs_$i.denc'] = Uint8List(1);
    }
    await backups.backupNow(password: _backupPw);

    await service.uploadLatestIfNeeded();

    final mine = cloud.files.keys.where((k) => k.startsWith('counter-1/')).toList();
    expect(mine, hasLength(service.keepInCloud));
    expect(mine.last, startsWith('counter-1/de_nest_backup_'), reason: 'the new upload survives');
    expect(cloud.files.containsKey('counter-1/old_0.denc'), isFalse, reason: 'the oldest go first');
    expect(cloud.files.keys.where((k) => k.startsWith('admin/')), hasLength(6));
  });

  test('listing spans every device folder, newest first', () async {
    cloud.files['admin/a.denc'] = Uint8List(1);
    cloud.files['counter-1/b.denc'] = Uint8List(1);
    await service.configure(enabled: false, cloudEmail: 'owner@denest.test', cloudPassword: 'cloud-pass', deviceName: 'Counter 1');
    final entries = await service.listCloudBackups();
    expect(entries.map((e) => e.path).toSet(), {'admin/a.denc', 'counter-1/b.denc'});
  });

  test('a new device can list and download with credentials typed in, nothing saved', () async {
    await service.configure(enabled: false, cloudEmail: 'owner@denest.test', cloudPassword: 'cloud-pass', deviceName: 'Counter 1');
    await backups.backupNow(password: _backupPw);
    await service.uploadLatestIfNeeded();
    final path = cloud.files.keys.single;

    // Fresh device: empty settings, empty secrets, same cloud.
    SharedPreferences.setMockInitialValues({});
    final newDb = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(newDb.close);
    final newDevice = AutoBackupService(BackupRepository(newDb), _MemorySecrets(), cloud);

    await expectLater(newDevice.listCloudBackups(), throwsA(isA<CloudSignInException>()));
    final entries = await newDevice.listCloudBackups(email: 'owner@denest.test', password: 'cloud-pass');
    expect(entries.map((e) => e.path), [path]);

    final file = await newDevice.downloadCloudBackup(path, email: 'owner@denest.test', password: 'cloud-pass');
    await BackupRepository(newDb).decryptBackup(file, password: _backupPw);
  });

  test('an unreadable saved password is reported instead of failing silently', () async {
    await service.configure(enabled: true, backupPassword: _backupPw);
    secrets.values.clear(); // what a keystore loss after Android's own restore looks like

    await service.runIfDue();

    expect(await localNames(), isEmpty);
    expect((await service.status()).lastError, contains('backup password'));
  });
}
