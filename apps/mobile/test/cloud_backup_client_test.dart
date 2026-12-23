import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:de_nest/data/local/cloud_backup_client.dart';

/// Records each request and answers from [respond].
class _FakeAdapter implements HttpClientAdapter {
  final ResponseBody Function(RequestOptions options) respond;
  final List<RequestOptions> requests = [];
  _FakeAdapter(this.respond);

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    if (requestStream != null) await requestStream.drain<void>();
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, [int status = 200]) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );

void main() {
  late _FakeAdapter adapter;
  late CloudBackupClient client;

  CloudBackupClient make(ResponseBody Function(RequestOptions o) respond) {
    adapter = _FakeAdapter(respond);
    final dio = Dio()..httpClientAdapter = adapter;
    return CloudBackupClient(baseUrl: 'https://proj.supabase.co/', anonKey: 'anon-key', bucket: 'backups', dio: dio);
  }

  test('signIn posts the password grant with the anon key and returns the access token', () async {
    client = make((_) => _json({'access_token': 'tok-123'}));

    expect(await client.signIn('owner@example.com', 'pw'), 'tok-123');

    final r = adapter.requests.single;
    expect(r.uri.toString(), 'https://proj.supabase.co/auth/v1/token?grant_type=password');
    expect(r.headers['apikey'], 'anon-key');
    expect(r.data, {'email': 'owner@example.com', 'password': 'pw'});
  });

  test('signIn turns a 400 into a plain "wrong email or password" error', () async {
    client = make((_) => _json({'error': 'invalid_grant', 'error_description': 'Invalid login credentials'}, 400));

    await expectLater(
      client.signIn('owner@example.com', 'nope'),
      throwsA(isA<CloudSignInException>().having((e) => e.message, 'message', contains('Wrong cloud backup email or password'))),
    );
  });

  test('upload sends the file bytes to the bucket path with the bearer token', () async {
    client = make((_) => _json({'Key': 'backups/x.denc'}));
    final dir = await Directory.systemTemp.createTemp('cloud_client_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/x.denc').writeAsBytes([1, 2, 3, 4]);

    await client.upload('tok', file, 'de_nest_auto_1.denc');

    final r = adapter.requests.single;
    expect(r.method, 'POST');
    expect(r.uri.toString(), 'https://proj.supabase.co/storage/v1/object/backups/de_nest_auto_1.denc');
    expect(r.headers['Authorization'], 'Bearer tok');
    expect(r.headers['apikey'], 'anon-key');
    expect(r.headers['Content-Length'], 4);
  });

  test('list keeps only backup files, newest first as the server sorted them, with sizes', () async {
    client = make((_) => _json([
          {'name': 'de_nest_auto_2.denc', 'id': 'a', 'created_at': '2026-12-16T08:00:00Z', 'metadata': {'size': 2048}},
          {'name': 'some_folder', 'id': null},
          {'name': 'notes.txt', 'id': 'b', 'metadata': {'size': 5}},
          {'name': 'de_nest_auto_1.denc', 'id': 'c', 'created_at': '2026-12-15T08:00:00Z', 'metadata': {'size': 1024}},
        ]));

    final entries = await client.list('tok');

    expect(entries.map((e) => e.name), ['de_nest_auto_2.denc', 'de_nest_auto_1.denc']);
    expect(entries.first.sizeBytes, 2048);
    expect(entries.first.createdAt, DateTime.utc(2026, 12, 16, 8).toLocal());
    expect(adapter.requests.single.uri.path, '/storage/v1/object/list/backups');
  });

  test('device folders: listFolders returns id-less entries; list(folder:) scopes by prefix and keeps the folder in each path', () async {
    client = make((o) {
      final prefix = (o.data as Map)['prefix'];
      if (prefix == '') {
        return _json([
          {'name': 'admin', 'id': null},
          {'name': 'counter-1', 'id': null},
          {'name': 'loose.denc', 'id': 'x', 'metadata': {'size': 1}},
        ]);
      }
      return _json([
        {'name': 'de_nest_auto_9.denc', 'id': 'y', 'created_at': '2026-12-20T15:00:00Z', 'metadata': {'size': 10}},
      ]);
    });

    expect(await client.listFolders('tok'), ['admin', 'counter-1']);
    final entries = await client.list('tok', folder: 'counter-1');
    expect(entries.single.path, 'counter-1/de_nest_auto_9.denc');
    expect((adapter.requests.last.data as Map)['prefix'], 'counter-1');
  });

  test('object paths keep their folder separator but encode each segment', () async {
    client = make((_) => ResponseBody.fromBytes([1], 200));
    await client.download('tok', 'counter 1/a b.denc');
    expect(adapter.requests.single.uri.toString(), 'https://proj.supabase.co/storage/v1/object/authenticated/backups/counter%201/a%20b.denc');
  });

  test('download fetches the authenticated object and returns its bytes', () async {
    client = make((_) => ResponseBody.fromBytes([9, 8, 7], 200));

    expect(await client.download('tok', 'b.denc'), [9, 8, 7]);
    expect(adapter.requests.single.uri.path, '/storage/v1/object/authenticated/backups/b.denc');
  });

  test('delete sends the names as prefixes; an empty list makes no request', () async {
    client = make((_) => _json([]));

    await client.delete('tok', []);
    expect(adapter.requests, isEmpty);

    await client.delete('tok', ['old1.denc', 'old2.denc']);
    final r = adapter.requests.single;
    expect(r.method, 'DELETE');
    expect(r.data, {'prefixes': ['old1.denc', 'old2.denc']});
  });

  test('a storage error surfaces the server message', () async {
    client = make((_) => _json({'statusCode': '403', 'error': 'Unauthorized', 'message': 'new row violates row-level security policy'}, 400));

    await expectLater(
      client.list('tok'),
      throwsA(isA<CloudBackupException>().having((e) => e.message, 'message', contains('row-level security'))),
    );
  });
}
