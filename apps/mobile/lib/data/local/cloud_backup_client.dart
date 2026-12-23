import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

class CloudSignInException implements Exception {
  final String message;
  CloudSignInException(this.message);
  @override
  String toString() => message;
}

class CloudBackupException implements Exception {
  final String message;
  CloudBackupException(this.message);
  @override
  String toString() => message;
}

class CloudBackupEntry {
  /// The device folder it sits in ('' for the bucket root).
  final String folder;
  final String name;
  final int sizeBytes;
  final DateTime? createdAt;
  const CloudBackupEntry({this.folder = '', required this.name, required this.sizeBytes, this.createdAt});

  /// Object path within the bucket.
  String get path => folder.isEmpty ? name : '$folder/$name';
}

/// Encodes each path segment but keeps the '/' separators.
String _encodePath(String path) => path.split('/').map(Uri.encodeComponent).join('/');

/// Talks to Supabase Auth + Storage over their plain REST APIs — no SDK, so
/// no extra native plugin to build. Each operation takes an access token
/// from [signIn]; tokens last an hour, and every caller here signs in fresh
/// right before a short burst of calls, so there's no refresh logic.
class CloudBackupClient {
  final Dio _dio;
  final String _baseUrl;
  final String anonKey;
  final String bucket;

  CloudBackupClient({required String baseUrl, required this.anonKey, required this.bucket, Dio? dio})
      : _dio = dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(minutes: 2))),
        _baseUrl = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;

  Map<String, String> _headers(String token) => {'apikey': anonKey, 'Authorization': 'Bearer $token'};

  /// Supabase reports errors under a few different field names depending
  /// on the service and version.
  String _errorText(DioException e, String fallback) {
    final data = e.response?.data;
    if (data is Map) {
      for (final key in ['error_description', 'msg', 'message', 'error']) {
        final v = data[key];
        if (v is String && v.isNotEmpty) return v;
      }
    }
    if (e.response == null) return 'Could not reach the backup server. Check the internet connection.';
    return '$fallback (HTTP ${e.response?.statusCode})';
  }

  Future<String> signIn(String email, String password) async {
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '$_baseUrl/auth/v1/token',
        queryParameters: {'grant_type': 'password'},
        data: {'email': email, 'password': password},
        options: Options(headers: {'apikey': anonKey}),
      );
      final token = res.data?['access_token'];
      if (token is! String) throw CloudSignInException('Unexpected sign-in response from the backup server');
      return token;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 400 || status == 401) throw CloudSignInException('Wrong cloud backup email or password');
      throw CloudSignInException(_errorText(e, 'Cloud sign-in failed'));
    }
  }

  Future<void> upload(String token, File file, String name) async {
    final bytes = await file.readAsBytes();
    try {
      await _dio.post<dynamic>(
        '$_baseUrl/storage/v1/object/$bucket/${_encodePath(name)}',
        data: Stream.fromIterable([bytes]),
        options: Options(headers: {
          ..._headers(token),
          'Content-Type': 'application/octet-stream',
          'Content-Length': bytes.length,
          'x-upsert': 'true',
        }),
      );
    } on DioException catch (e) {
      throw CloudBackupException(_errorText(e, 'Upload failed'));
    }
  }

  Future<List<Map>> _listRaw(String token, String prefix) async {
    final res = await _dio.post<List<dynamic>>(
      '$_baseUrl/storage/v1/object/list/$bucket',
      data: {
        'prefix': prefix,
        'limit': 1000,
        'offset': 0,
        'sortBy': {'column': 'created_at', 'order': 'desc'},
      },
      options: Options(headers: _headers(token)),
    );
    return (res.data ?? []).whereType<Map>().toList();
  }

  /// Device folders at the top of the bucket (entries without an id).
  Future<List<String>> listFolders(String token) async {
    try {
      return (await _listRaw(token, '')).where((o) => o['id'] == null).map((o) => o['name'] as String).toList();
    } on DioException catch (e) {
      throw CloudBackupException(_errorText(e, 'Could not list cloud backups'));
    }
  }

  /// Backups in one [folder] ('' = bucket root), newest first. Folder
  /// placeholders (no id) and anything that isn't a backup are skipped.
  Future<List<CloudBackupEntry>> list(String token, {String folder = ''}) async {
    try {
      final res = await _dio.post<List<dynamic>>(
        '$_baseUrl/storage/v1/object/list/$bucket',
        data: {
          'prefix': folder,
          'limit': 1000,
          'offset': 0,
          'sortBy': {'column': 'created_at', 'order': 'desc'},
        },
        options: Options(headers: _headers(token)),
      );
      return (res.data ?? [])
          .whereType<Map>()
          .where((o) => o['id'] != null && (o['name'] as String? ?? '').endsWith('.denc'))
          .map((o) => CloudBackupEntry(
                folder: folder,
                name: o['name'] as String,
                sizeBytes: ((o['metadata'] as Map?)?['size'] as num?)?.toInt() ?? 0,
                createdAt: DateTime.tryParse(o['created_at'] as String? ?? '')?.toLocal(),
              ))
          .toList();
    } on DioException catch (e) {
      throw CloudBackupException(_errorText(e, 'Could not list cloud backups'));
    }
  }

  Future<Uint8List> download(String token, String name) async {
    try {
      final res = await _dio.get<List<int>>(
        '$_baseUrl/storage/v1/object/authenticated/$bucket/${_encodePath(name)}',
        options: Options(headers: _headers(token), responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(res.data ?? const []);
    } on DioException catch (e) {
      throw CloudBackupException(_errorText(e, 'Download failed'));
    }
  }

  /// [paths] are object paths ([CloudBackupEntry.path]).
  Future<void> delete(String token, List<String> paths) async {
    if (paths.isEmpty) return;
    try {
      await _dio.delete<dynamic>(
        '$_baseUrl/storage/v1/object/$bucket',
        data: {'prefixes': paths},
        options: Options(headers: _headers(token)),
      );
    } on DioException catch (e) {
      throw CloudBackupException(_errorText(e, 'Could not delete old cloud backups'));
    }
  }
}
