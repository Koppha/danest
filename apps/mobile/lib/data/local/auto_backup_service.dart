import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/cloud_config.dart';
import 'app_database.dart';
import 'backup_repository.dart';
import 'cloud_backup_client.dart';

/// Where the two passwords automatic backups need are kept. An interface
/// so tests can swap in a plain map for the platform keystore.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class DeviceSecretStore implements SecretStore {
  final _storage = const FlutterSecureStorage();

  /// After Android's own backup restores app data onto a new phone, the
  /// keystore key that encrypted these values doesn't come along, so they
  /// can't be decrypted. Treat that as "not set" — the owner just enters
  /// the passwords again.
  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      try {
        await _storage.delete(key: key);
      } catch (_) {}
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class AutoBackupStatus {
  final bool enabled;
  final bool hasBackupPassword;
  final bool cloudAvailable;
  final String? cloudEmail;
  final bool hasCloudPassword;
  final DateTime? lastBackupAt;
  final DateTime? lastCloudUploadAt;
  final String? lastError;
  final DateTime? lastErrorAt;
  final String? deviceName;

  const AutoBackupStatus({
    required this.enabled,
    required this.hasBackupPassword,
    required this.cloudAvailable,
    required this.cloudEmail,
    required this.hasCloudPassword,
    required this.lastBackupAt,
    required this.lastCloudUploadAt,
    required this.lastError,
    required this.lastErrorAt,
    required this.deviceName,
  });

  bool get cloudReady => cloudAvailable && cloudEmail != null && hasCloudPassword && deviceName != null;
}

/// Makes a backup every hour by itself and copies backups to this device's
/// folder in the Supabase bucket. Hourly, so the newest cloud copy is never
/// more than an hour behind — what the admin's end-of-day merge pulls in.
/// Runs from two places: a timer while the app is open
/// ([autoBackupTimerProvider]) and an Android WorkManager job while it's
/// closed (background_backup.dart). Both call [runIfDue], which only backs
/// up when the newest backup is an hour old, so they don't double up.
class AutoBackupService {
  static const backupInterval = Duration(hours: 1);
  static const defaultKeepOnDevice = 24;
  /// Per device folder: three days of hourly backups.
  static const defaultKeepInCloud = 72;

  static const _enabledKey = 'auto_backup_enabled';
  static const _cloudEmailKey = 'cloud_backup_email';
  static const _lastUploadAtKey = 'cloud_backup_last_upload_at';
  static const _lastUploadedFileKey = 'cloud_backup_last_uploaded_file';
  static const _lastErrorKey = 'auto_backup_last_error';
  static const _lastErrorAtKey = 'auto_backup_last_error_at';
  static const _backupPasswordSecret = 'auto_backup_password';
  static const _cloudPasswordSecret = 'cloud_backup_password';
  static const _deviceNameKey = 'device_name';

  final BackupRepository _backups;
  final SecretStore _secrets;
  final CloudBackupClient? _cloud;
  final int keepOnDevice;
  final int keepInCloud;
  bool _running = false;

  AutoBackupService(
    this._backups,
    this._secrets,
    this._cloud, {
    this.keepOnDevice = defaultKeepOnDevice,
    this.keepInCloud = defaultKeepInCloud,
  });

  /// The saved backup password, so a merge can try it before asking —
  /// devices that merge each other's backups share one password.
  Future<String?> savedBackupPassword() => _secrets.read(_backupPasswordSecret);

  bool get cloudAvailable => _cloud != null;

  /// The bucket folder for a device name: "Counter 1" → "counter-1".
  static String folderFor(String deviceName) =>
      deviceName.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');

  Future<String?> deviceName() async => (await SharedPreferences.getInstance()).getString(_deviceNameKey);

  Future<AutoBackupStatus> status() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload(); // the background job writes from another isolate
    final lastUpload = prefs.getString(_lastUploadAtKey);
    final lastErrorAt = prefs.getString(_lastErrorAtKey);
    return AutoBackupStatus(
      enabled: prefs.getBool(_enabledKey) ?? false,
      hasBackupPassword: await _secrets.read(_backupPasswordSecret) != null,
      cloudAvailable: cloudAvailable,
      cloudEmail: prefs.getString(_cloudEmailKey),
      hasCloudPassword: await _secrets.read(_cloudPasswordSecret) != null,
      lastBackupAt: (await _latestSuccessfulRun())?.createdAt,
      lastCloudUploadAt: lastUpload == null ? null : DateTime.tryParse(lastUpload),
      lastError: prefs.getString(_lastErrorKey),
      lastErrorAt: lastErrorAt == null ? null : DateTime.tryParse(lastErrorAt),
      deviceName: prefs.getString(_deviceNameKey),
    );
  }

  /// Saves the settings. A null password keeps the saved one. New cloud
  /// credentials are checked by actually signing in before anything is
  /// saved, so a typo shows up here rather than as a silent nightly failure.
  /// [deviceName] names this device's folder in the cloud (and is how the
  /// admin picks it when merging) — required once cloud copies are on.
  Future<void> configure({
    required bool enabled,
    String? backupPassword,
    String? cloudEmail,
    String? cloudPassword,
    String? deviceName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final email = cloudEmail?.trim();
    final name = deviceName?.trim();

    if (email != null && email.isNotEmpty) {
      final effectiveName = (name != null && name.isNotEmpty) ? name : prefs.getString(_deviceNameKey);
      if (effectiveName == null || folderFor(effectiveName).isEmpty) {
        throw StateError('Give this device a name (e.g. Counter or Admin) so its cloud backups can be told apart');
      }
    }

    if (email != null && email.isNotEmpty && _cloud != null) {
      final passwordToCheck = cloudPassword ?? await _secrets.read(_cloudPasswordSecret);
      if (passwordToCheck == null) throw CloudSignInException('Enter the cloud backup password');
      await _cloud.signIn(email, passwordToCheck);
    }

    if (enabled && backupPassword == null && await _secrets.read(_backupPasswordSecret) == null) {
      throw StateError('Choose a backup password to turn on automatic backups');
    }

    if (backupPassword != null) await _secrets.write(_backupPasswordSecret, backupPassword);
    if (name != null && name.isNotEmpty) await prefs.setString(_deviceNameKey, name);
    if (email != null) {
      if (email.isEmpty) {
        await prefs.remove(_cloudEmailKey);
        await _secrets.delete(_cloudPasswordSecret);
      } else {
        await prefs.setString(_cloudEmailKey, email);
        if (cloudPassword != null) await _secrets.write(_cloudPasswordSecret, cloudPassword);
      }
    }
    await prefs.setBool(_enabledKey, enabled);
  }

  Future<LocalBackupRun?> _latestSuccessfulRun() async {
    final runs = await _backups.history(); // newest first
    for (final r in runs) {
      if (r.status == 'SUCCESS') return r;
    }
    return null;
  }

  Future<void> _recordError(Object e) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastErrorKey, e.toString());
    await prefs.setString(_lastErrorAtKey, DateTime.now().toIso8601String());
  }

  Future<void> _clearError() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_lastErrorKey);
    await prefs.remove(_lastErrorAtKey);
  }

  /// The periodic tick: makes a backup if the newest one (automatic or
  /// not) is an hour old, then makes sure the newest backup is in the cloud.
  /// Never throws — failures are recorded for the Backups screen to show.
  Future<void> runIfDue({DateTime? now}) async {
    if (_running) return;
    _running = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload(); // settings may have changed in the other isolate
      if (!(prefs.getBool(_enabledKey) ?? false)) return;
      final password = await _secrets.read(_backupPasswordSecret);
      if (password == null) {
        await _recordError('Automatic backups need the backup password to be set again');
        return;
      }

      final latest = await _latestSuccessfulRun();
      final due = latest == null || (now ?? DateTime.now()).difference(latest.createdAt) >= backupInterval;
      if (due) {
        await _backups.backupNow(password: password, prefix: BackupRepository.autoBackupPrefix);
        await _backups.pruneAutoBackups(keep: keepOnDevice);
        await _clearError();
      }
      await _uploadLatestIfNeeded();
    } catch (e) {
      await _recordError(e);
    } finally {
      _running = false;
    }
  }

  /// Uploads the newest backup if it isn't in the cloud yet — called after
  /// a manual "Back up now" too, so those reach the cloud straight away.
  /// Returns whether anything was uploaded; throws on failure.
  Future<bool> uploadLatestIfNeeded() async {
    try {
      final uploaded = await _uploadLatestIfNeeded();
      return uploaded;
    } catch (e) {
      await _recordError(e);
      rethrow;
    }
  }

  Future<bool> _uploadLatestIfNeeded() async {
    final cloud = _cloud;
    if (cloud == null) return false;
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString(_cloudEmailKey);
    final cloudPassword = await _secrets.read(_cloudPasswordSecret);
    final device = prefs.getString(_deviceNameKey);
    if (email == null || cloudPassword == null || device == null) return false;
    final folder = folderFor(device);

    final latest = await _latestSuccessfulRun();
    if (latest == null) return false;
    final file = File(latest.filePath);
    final name = p.basename(file.path);
    if (prefs.getString(_lastUploadedFileKey) == name || !await file.exists()) return false;

    final token = await cloud.signIn(email, cloudPassword);
    await cloud.upload(token, file, '$folder/$name');
    await prefs.setString(_lastUploadedFileKey, name);
    await prefs.setString(_lastUploadAtKey, DateTime.now().toIso8601String());
    await _clearError();

    // Housekeeping only — a failure here doesn't undo a good upload.
    try {
      final remote = await cloud.list(token, folder: folder); // newest first, this device only
      if (remote.length > keepInCloud) {
        await cloud.delete(token, remote.sublist(keepInCloud).map((e) => e.path).toList());
      }
    } catch (_) {}
    return true;
  }

  /// Signs in with the given credentials, or the saved ones when omitted —
  /// a brand-new device has nothing saved yet, so restore asks for them.
  /// Whether a cloud login is saved — cloud sync connects only then.
  Future<bool> hasCloudLogin() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getString(_cloudEmailKey) != null && await _secrets.read(_cloudPasswordSecret) != null;
  }

  /// A fresh Supabase access token for the saved cloud login — the same
  /// account backs cloud backups and cloud sync.
  Future<String> cloudAccessToken() => _signIn();

  Future<String> _signIn({String? email, String? password}) async {
    final cloud = _cloud;
    if (cloud == null) throw CloudBackupException('Cloud backup is not set up in this build of the app');
    final prefs = await SharedPreferences.getInstance();
    final e = email ?? prefs.getString(_cloudEmailKey);
    final pw = password ?? await _secrets.read(_cloudPasswordSecret);
    if (e == null || pw == null) throw CloudSignInException('Enter the cloud backup email and password');
    return cloud.signIn(e, pw);
  }

  /// Every device's backups (each device folder, plus any loose files at
  /// the bucket root), newest first.
  Future<List<CloudBackupEntry>> listCloudBackups({String? email, String? password}) async {
    final token = await _signIn(email: email, password: password);
    final cloud = _cloud!;
    final all = <CloudBackupEntry>[...await cloud.list(token)];
    for (final folder in await cloud.listFolders(token)) {
      all.addAll(await cloud.list(token, folder: folder));
    }
    all.sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    return all;
  }

  /// One cloud backup's encrypted bytes, without keeping a copy on this
  /// device — what a merge needs.
  Future<Uint8List> downloadCloudBackupBytes(String path, {String? email, String? password}) async {
    final token = await _signIn(email: email, password: password);
    return _cloud!.download(token, path);
  }

  /// Downloads one cloud backup ([CloudBackupEntry.path]) into this
  /// device's backups folder, ready to restore or merge.
  Future<File> downloadCloudBackup(String path, {String? email, String? password}) async {
    final token = await _signIn(email: email, password: password);
    final bytes = await _cloud!.download(token, path);
    final tempDir = await getTemporaryDirectory();
    // Keep the device folder in the name, so the copy says where it came from.
    final temp = File(p.join(tempDir.path, path.replaceAll('/', '__')));
    await temp.writeAsBytes(bytes, flush: true);
    try {
      return await _backups.importBackupFile(temp);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}

final secretStoreProvider = Provider<SecretStore>((ref) => DeviceSecretStore());

/// Also used by the background job, which has no provider container.
CloudBackupClient? defaultCloudBackupClient() =>
    cloudBackupAvailable ? CloudBackupClient(baseUrl: supabaseUrl, anonKey: supabaseAnonKey, bucket: supabaseBackupBucket) : null;

final cloudBackupClientProvider = Provider<CloudBackupClient?>((ref) => defaultCloudBackupClient());

final autoBackupServiceProvider = Provider<AutoBackupService>(
  (ref) => AutoBackupService(ref.watch(backupRepositoryProvider), ref.watch(secretStoreProvider), ref.watch(cloudBackupClientProvider)),
);

/// Checks a minute after launch (so startup isn't slowed), then hourly.
/// Watched once from the app root, like smsRetryTimerProvider.
final autoBackupTimerProvider = Provider<void>((ref) {
  final service = ref.watch(autoBackupServiceProvider);
  Timer? periodic;
  final first = Timer(const Duration(minutes: 1), () {
    service.runIfDue();
    periodic = Timer.periodic(const Duration(hours: 1), (_) => service.runIfDue());
  });
  ref.onDispose(() {
    first.cancel();
    periodic?.cancel();
  });
});
