import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:powersync/powersync.dart';

import '../../../core/cloud_config.dart';

/// Connects PowerSync to the Supabase project.
///
/// Downloads come from the PowerSync service, which reads Supabase's
/// Postgres and authenticates the device with its Supabase access token.
/// Uploads go straight to Supabase's REST API (PostgREST), one row change
/// at a time, as the signed-in cloud user — row-level security only lets
/// signed-in users in, and public sign-ups are off.
class SupabaseConnector extends PowerSyncBackendConnector {
  final Future<String> Function() accessToken;
  final void Function(String message)? onRejectedUpload;
  final Dio _dio;
  String? _token;

  SupabaseConnector({required this.accessToken, this.onRejectedUpload, Dio? dio})
    : _dio = dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(seconds: 30)));

  @override
  Future<PowerSyncCredentials?> fetchCredentials() async {
    final token = await accessToken();
    _token = token;
    return PowerSyncCredentials(endpoint: powerSyncUrl, token: token);
  }

  @override
  Future<void> uploadData(PowerSyncDatabase database) async {
    final transaction = await database.getNextCrudTransaction();
    if (transaction == null) return;
    final token = _token ??= await accessToken();
    try {
      for (final op in transaction.crud) {
        await _apply(op, token);
      }
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401) {
        _token = null; // expired — PowerSync retries, and we sign in again
        rethrow;
      }
      final code = _postgresCode(e);
      // A row Postgres will never accept (bad data, broken constraint) would
      // otherwise block every later change behind it forever. Drop it and
      // say so; anything else (offline, server trouble, a missing column)
      // is retried.
      if (status != null && status >= 400 && status < 500 && code != null && (code.startsWith('22') || code.startsWith('23'))) {
        final message = 'Cloud sync rejected a change to ${transaction.crud.first.table}: ${e.response?.data}';
        debugPrint(message);
        onRejectedUpload?.call(message);
      } else {
        rethrow;
      }
    }
    await transaction.complete();
  }

  Future<void> _apply(CrudEntry op, String token) async {
    final url = '$supabaseUrl/rest/v1/${op.table}';
    final headers = {'apikey': supabaseAnonKey, 'Authorization': 'Bearer $token', 'Content-Type': 'application/json'};
    switch (op.op) {
      case UpdateType.put:
        // The owner account every fresh install creates has a fixed id. A
        // second device must not overwrite the real one (its password may
        // have been changed), so that one row is insert-if-missing.
        final ignore = op.table == 'local_users' && op.id == 'default-owner';
        await _dio.post<void>(
          url,
          data: {...?op.opData, 'id': op.id},
          options: Options(headers: {...headers, 'Prefer': 'resolution=${ignore ? 'ignore' : 'merge'}-duplicates,return=minimal'}),
        );
      case UpdateType.patch:
        await _dio.patch<void>(
          url,
          queryParameters: {'id': 'eq.${op.id}'},
          data: op.opData ?? const <String, dynamic>{},
          options: Options(headers: {...headers, 'Prefer': 'return=minimal'}),
        );
      case UpdateType.delete:
        await _dio.delete<void>(
          url,
          queryParameters: {'id': 'eq.${op.id}'},
          options: Options(headers: {...headers, 'Prefer': 'return=minimal'}),
        );
    }
  }

  String? _postgresCode(DioException e) {
    final data = e.response?.data;
    if (data is Map && data['code'] is String) return data['code'] as String;
    return null;
  }
}
