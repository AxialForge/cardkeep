import 'dart:convert';
import 'dart:typed_data';

import 'package:card_organizer/core/sync/cloud/folder_sync.dart';
import 'package:card_organizer/core/sync/cloud/google_drive.dart';
import 'package:card_organizer/core/sync/sync_engine.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../sync_helpers.dart';

/// Just enough of Drive v3 to run CardKeep against: folders, multipart
/// upload, media update, download, list by parent, delete.
class FakeDrive {
  final Map<String, Map<String, Object?>> files = {};
  final Map<String, Uint8List> bytes = {};
  var _next = 0;
  final requests = <String>[];

  String _id() => 'id${_next++}';

  MockClient get client => MockClient((r) async {
    requests.add('${r.method} ${r.url.path}');
    if (r.headers['Authorization'] != 'Bearer good') return http.Response('{}', 401);
    final path = r.url.path;
    if (r.method == 'GET' && path == '/drive/v3/files') {
      final q = r.url.queryParameters['q']!;
      final parent = RegExp(r"'([^']+)' in parents").firstMatch(q)?.group(1);
      final name = RegExp(r"name = '([^']+)'").firstMatch(q)?.group(1);
      final folderOnly = q.contains('mimeType =');
      final hits = files.values.where(
        (f) =>
            (parent == null || (f['parents'] as List).contains(parent)) &&
            (name == null || f['name'] == name) &&
            (!folderOnly || f['mimeType'] == GoogleDriveApi.folderMime),
      );
      return http.Response(jsonEncode({'files': hits.toList()}), 200);
    }
    if (r.method == 'POST' && path == '/drive/v3/files') {
      final j = jsonDecode(r.body) as Map;
      final id = _id();
      files[id] = {
        'id': id,
        'name': j['name'],
        'mimeType': j['mimeType'],
        'parents': j['parents'] ?? ['root'],
        'modifiedTime': DateTime.now().toIso8601String(),
      };
      return http.Response(jsonEncode({'id': id}), 200);
    }
    if (r.method == 'POST' && path == '/upload/drive/v3/files') {
      final body = r.bodyBytes;
      final text = latin1.decode(body);
      final metaStart = text.indexOf('{');
      final metaEnd = text.indexOf('}\r\n') + 1;
      final meta = jsonDecode(text.substring(metaStart, metaEnd)) as Map;
      final dataStart = text.indexOf('\r\n\r\n', metaEnd) + 4;
      final dataEnd = text.lastIndexOf('\r\n--cardkeep-part-boundary--');
      final id = _id();
      files[id] = {
        'id': id,
        'name': meta['name'],
        'mimeType': 'application/octet-stream',
        'parents': meta['parents'],
        'modifiedTime': DateTime.now().add(Duration(milliseconds: _next)).toIso8601String(),
      };
      bytes[id] = Uint8List.sublistView(body, dataStart, dataEnd);
      return http.Response(jsonEncode({'id': id}), 200);
    }
    final m = RegExp(r'^/(upload/)?drive/v3/files/([^/]+)$').firstMatch(path);
    if (m != null) {
      final id = m.group(2)!;
      if (!files.containsKey(id)) return http.Response('{}', 404);
      switch (r.method) {
        case 'GET':
          return http.Response.bytes(bytes[id] ?? Uint8List(0), 200);
        case 'PATCH':
          bytes[id] = r.bodyBytes;
          return http.Response('{}', 200);
        case 'DELETE':
          files.remove(id);
          bytes.remove(id);
          return http.Response('', 204);
      }
    }
    return http.Response('not handled: ${r.method} $path', 500);
  });
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('two devices sync through the Drive API; files stay in the folder CardKeep made', () async {
    final drive = FakeDrive();
    final w = World();
    final a = Node('A', w), b = Node('B', w);
    await a.init();
    await b.init();
    addTearDown(() async {
      await a.close();
      await b.close();
    });
    FolderSync device(Node n) => FolderSync(
      engine: SyncEngine(n.db, clock: () => DateTime.fromMillisecondsSinceEpoch(n.t * 1000)),
      raw: GoogleDriveFolder(GoogleDriveApi(drive.client, () async => 'good')),
      transport: 'gdrive',
      platform: 'android',
      clock: () => DateTime.fromMillisecondsSinceEpoch(n.t * 1000),
    );
    final fa = device(a), fb = device(b);
    await a.person('Dana', company: 'Acme');
    await b.person('Eli');
    for (var i = 0; i < 3; i++) {
      w.advance(1);
      await fa.sync();
      w.advance(1);
      await fb.sync();
    }
    expect(firstDiff(await dump(a.db), await dump(b.db)), 'same');
    final folders = drive.files.values.where((f) => f['mimeType'] == GoogleDriveApi.folderMime).toList();
    expect(folders.map((f) => f['name']), ['CardKeep Sync'], reason: 'one folder, found again, not made twice');
    final folderId = folders.single['id'];
    for (final f in drive.files.values) {
      if (f['mimeType'] == GoogleDriveApi.folderMime) continue;
      expect(f['parents'], [folderId]);
    }
  });

  test('a lapsed sign-in says so instead of failing silently', () async {
    final drive = FakeDrive();
    final api = GoogleDriveApi(drive.client, () async => 'expired');
    await expectLater(
      GoogleDriveFolder(api).list('devices'),
      throwsA(isA<GoogleDriveException>().having((e) => e.needsSignIn, 'needsSignIn', isTrue)),
    );
  });

  test('backups keep the newest four', () async {
    final drive = FakeDrive();
    final backups = GoogleDriveBackups(GoogleDriveApi(drive.client, () async => 'good'));
    for (var i = 0; i < 6; i++) {
      await backups.upload('CardKeep backup $i.zip', Uint8List.fromList([i]));
    }
    final names = drive.files.values.where((f) => (f['name'] as String).endsWith('.zip')).map((f) => f['name']);
    expect(names.toSet(), {for (var i = 2; i < 6; i++) 'CardKeep backup $i.zip'});
  });

  test('sign-in: PKCE challenge, the redirect scheme, and a code only from our own request', () {
    final o = GoogleOAuth('123-abc.apps.googleusercontent.com');
    expect(o.redirectScheme, 'com.googleusercontent.apps.123-abc');
    final url = o.authorizeUrl();
    expect(url.host, 'accounts.google.com');
    expect(url.queryParameters['scope'], 'https://www.googleapis.com/auth/drive.file');
    expect(url.queryParameters['code_challenge_method'], 'S256');
    expect(url.queryParameters.containsKey('client_secret'), isFalse);
    final ok = Uri.parse('com.googleusercontent.apps.123-abc:/oauth2redirect?code=xyz&state=${o.state}');
    expect(o.codeFrom(ok), 'xyz');
    expect(o.codeFrom(Uri.parse('com.googleusercontent.apps.123-abc:/oauth2redirect?code=xyz&state=other')), isNull);
    expect(o.codeFrom(Uri.parse('cardkeep:///oauth2redirect?code=xyz&state=${o.state}')), isNull);
    expect(GoogleConfig.configuredFor('ios'), isFalse, reason: 'no Google project in this build');
  });
}
