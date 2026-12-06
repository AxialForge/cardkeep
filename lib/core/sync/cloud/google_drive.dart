import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'sync_folder.dart';

/// CardKeep's Google Cloud project (roadmap S18 phase 6). Empty until the owner
/// creates the project and its OAuth clients: every Google sign-in option in
/// Settings is then shown as "not set up in this build" and nothing calls Google.
/// See docs/GOOGLE-SETUP.md for the steps and where each value goes.
class GoogleConfig {
  /// OAuth client of type iOS (its reversed id is the redirect scheme).
  static const iosClientId = String.fromEnvironment('CARDKEEP_GOOGLE_IOS_CLIENT');

  /// OAuth client of type Android, with "custom URI scheme" enabled.
  static const androidClientId = String.fromEnvironment('CARDKEEP_GOOGLE_ANDROID_CLIENT');

  static String clientFor(String platform) => switch (platform) {
    'ios' => iosClientId,
    'android' => androidClientId,
    _ => '',
  };

  static bool configuredFor(String platform) => clientFor(platform).isNotEmpty;

  /// Only files CardKeep made: never the rest of the owner's Drive.
  static const scope = 'https://www.googleapis.com/auth/drive.file';
}

class GoogleDriveException implements Exception {
  final int status;
  final String message;
  const GoogleDriveException(this.status, this.message);

  /// The sign-in ran out or was withdrawn: sign in again.
  bool get needsSignIn => status == 401 || status == 403;
  @override
  String toString() => message;
}

/// Google's OAuth 2.0 for an installed app: authorization code with PKCE, no
/// client secret. The browser shows Google's own sign-in page; CardKeep never
/// sees the password. The redirect comes back to the app as
/// `<reversed client id>:/oauth2redirect?code=…`.
class GoogleOAuth {
  final String clientId;
  final http.Client client;
  GoogleOAuth(this.clientId, {http.Client? client}) : client = client ?? http.Client();

  static const authHost = 'accounts.google.com';
  static const tokenUrl = 'https://oauth2.googleapis.com/token';
  static const revokeUrl = 'https://oauth2.googleapis.com/revoke';

  /// com.googleusercontent.apps.123-abc (from 123-abc.apps.googleusercontent.com).
  String get redirectScheme => clientId.split('.').reversed.join('.');
  String get redirectUri => '$redirectScheme:/oauth2redirect';

  late final String verifier = _verifier();
  late final String state = _random(16);

  static String _random(int n) {
    final r = Random.secure();
    return base64Url.encode([for (var i = 0; i < n; i++) r.nextInt(256)]).replaceAll('=', '');
  }

  static String _verifier() => _random(48);

  /// The page to open in the browser.
  Uri authorizeUrl() => Uri.https(authHost, '/o/oauth2/v2/auth', {
    'client_id': clientId,
    'redirect_uri': redirectUri,
    'response_type': 'code',
    'scope': GoogleConfig.scope,
    'code_challenge': base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', ''),
    'code_challenge_method': 'S256',
    'state': state,
    'access_type': 'offline',
    'prompt': 'consent',
  });

  /// The code from the redirect, or null when it is not ours or was refused.
  String? codeFrom(Uri redirect) {
    if (redirect.scheme != redirectScheme) return null;
    if (redirect.queryParameters['state'] != state) return null;
    return redirect.queryParameters['code'];
  }

  /// Exchanges the code for tokens: (access token, refresh token, expires).
  Future<GoogleTokens> exchange(String code) async {
    final r = await client.post(
      Uri.parse(tokenUrl),
      body: {
        'client_id': clientId,
        'code': code,
        'code_verifier': verifier,
        'grant_type': 'authorization_code',
        'redirect_uri': redirectUri,
      },
    );
    return GoogleTokens._from(r, null);
  }

  Future<GoogleTokens> refresh(String refreshToken) async {
    final r = await client.post(
      Uri.parse(tokenUrl),
      body: {'client_id': clientId, 'refresh_token': refreshToken, 'grant_type': 'refresh_token'},
    );
    return GoogleTokens._from(r, refreshToken);
  }

  /// Signs out at Google too: the token stops working everywhere.
  Future<void> revoke(String token) async {
    try {
      await client.post(Uri.parse(revokeUrl), body: {'token': token});
    } catch (_) {
      // Offline: the local sign-out still stands.
    }
  }
}

class GoogleTokens {
  final String access;
  final String refresh;
  final DateTime expires;
  const GoogleTokens(this.access, this.refresh, this.expires);

  static GoogleTokens _from(http.Response r, String? oldRefresh) {
    if (r.statusCode != 200) {
      throw GoogleDriveException(r.statusCode == 400 ? 401 : r.statusCode, 'Google sign-in did not work. Sign in again.');
    }
    final j = (jsonDecode(r.body) as Map).cast<String, Object?>();
    return GoogleTokens(
      j['access_token'] as String,
      (j['refresh_token'] as String?) ?? oldRefresh ?? '',
      DateTime.now().add(Duration(seconds: ((j['expires_in'] as num?) ?? 3600).toInt() - 60)),
    );
  }
}

/// The bits of the Drive API v3 CardKeep uses, inside one folder it made.
class GoogleDriveApi {
  final http.Client client;
  final Future<String> Function() token;
  GoogleDriveApi(this.client, this.token);

  static const _files = 'https://www.googleapis.com/drive/v3/files';
  static const _upload = 'https://www.googleapis.com/upload/drive/v3/files';
  static const folderMime = 'application/vnd.google-apps.folder';

  Future<Map<String, String>> _auth() async => {'Authorization': 'Bearer ${await token()}'};

  Never _fail(http.BaseResponse r, String what) => throw GoogleDriveException(
    r.statusCode,
    r.statusCode == 401 || r.statusCode == 403
        ? 'Google Drive needs you to sign in again.'
        : 'Google Drive could not $what (error ${r.statusCode}).',
  );

  static String _q(String s) => s.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  /// The id of the folder [name] CardKeep made (in [parent], or at the top),
  /// making it when it is not there.
  Future<String> folder(String name, {String? parent}) async {
    final q = "name = '${_q(name)}' and mimeType = '$folderMime' and trashed = false"
        "${parent == null ? '' : " and '$parent' in parents"}";
    final r = await client.get(
      Uri.parse(_files).replace(queryParameters: {'q': q, 'fields': 'files(id)', 'spaces': 'drive'}),
      headers: await _auth(),
    );
    if (r.statusCode != 200) _fail(r, 'open its folder');
    final files = ((jsonDecode(r.body) as Map)['files'] as List?) ?? const [];
    if (files.isNotEmpty) return (files.first as Map)['id'] as String;
    final c = await client.post(
      Uri.parse(_files),
      headers: {...await _auth(), 'Content-Type': 'application/json'},
      body: jsonEncode({
        'name': name,
        'mimeType': folderMime,
        'parents': ?(parent == null ? null : [parent]),
      }),
    );
    if (c.statusCode != 200) _fail(c, 'make its folder');
    return (jsonDecode(c.body) as Map)['id'] as String;
  }

  /// name -> (id, modified) of every file in [folderId].
  Future<Map<String, ({String id, DateTime modified})>> list(String folderId) async {
    final out = <String, ({String id, DateTime modified})>{};
    String? page;
    do {
      final r = await client.get(
        Uri.parse(_files).replace(
          queryParameters: {
            'q': "'$folderId' in parents and trashed = false",
            'fields': 'nextPageToken, files(id, name, modifiedTime)',
            'pageSize': '1000',
            'pageToken': ?page,
          },
        ),
        headers: await _auth(),
      );
      if (r.statusCode != 200) _fail(r, 'list its files');
      final j = (jsonDecode(r.body) as Map).cast<String, Object?>();
      for (final f in (j['files'] as List? ?? const [])) {
        final m = (f as Map).cast<String, Object?>();
        out[m['name'] as String] = (
          id: m['id'] as String,
          modified: DateTime.tryParse(m['modifiedTime'] as String? ?? '') ?? DateTime(2000),
        );
      }
      page = j['nextPageToken'] as String?;
    } while (page != null);
    return out;
  }

  Future<Uint8List?> download(String id) async {
    final r = await client.get(Uri.parse('$_files/$id?alt=media'), headers: await _auth());
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) _fail(r, 'read a file');
    return r.bodyBytes;
  }

  /// Uploads a new file and returns its id.
  Future<String> create(String folderId, String name, Uint8List bytes, {String mime = 'application/octet-stream'}) async {
    const boundary = 'cardkeep-part-boundary';
    final meta = jsonEncode({
      'name': name,
      'parents': [folderId],
    });
    final body = BytesBuilder()
      ..add(utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n$meta\r\n'))
      ..add(utf8.encode('--$boundary\r\nContent-Type: $mime\r\n\r\n'))
      ..add(bytes)
      ..add(utf8.encode('\r\n--$boundary--'));
    final r = await client.post(
      Uri.parse('$_upload?uploadType=multipart&fields=id'),
      headers: {...await _auth(), 'Content-Type': 'multipart/related; boundary=$boundary'},
      body: body.toBytes(),
    );
    if (r.statusCode != 200) _fail(r, 'save a file');
    return (jsonDecode(r.body) as Map)['id'] as String;
  }

  Future<void> replace(String id, Uint8List bytes) async {
    final r = await client.patch(
      Uri.parse('$_upload/$id?uploadType=media'),
      headers: {...await _auth(), 'Content-Type': 'application/octet-stream'},
      body: bytes,
    );
    if (r.statusCode != 200) _fail(r, 'update a file');
  }

  Future<void> remove(String id) async {
    final r = await client.delete(Uri.parse('$_files/$id'), headers: await _auth());
    if (r.statusCode != 204 && r.statusCode != 200 && r.statusCode != 404) _fail(r, 'delete a file');
  }
}

/// The sync folder in Google Drive ("CardKeep Sync"), for Android and iPhone
/// with Google sign-in. Drive has no paths, so each file is named by its whole
/// path ("outbox/a/b/b1.0.json") inside the one folder.
class GoogleDriveFolder implements SyncFolder {
  final GoogleDriveApi api;
  final String folderName;
  GoogleDriveFolder(this.api, {this.folderName = 'CardKeep Sync'});

  String? _folderId;
  Map<String, ({String id, DateTime modified})>? _index;
  DateTime _indexedAt = DateTime(2000);

  @override
  String get label => 'Google Drive › $folderName';

  Future<String> _folder() async => _folderId ??= await api.folder(folderName);

  Future<Map<String, ({String id, DateTime modified})>> _files({bool fresh = false}) async {
    if (fresh || _index == null || DateTime.now().difference(_indexedAt) > const Duration(seconds: 20)) {
      _index = await api.list(await _folder());
      _indexedAt = DateTime.now();
    }
    return _index!;
  }

  @override
  Future<List<String>> list(String dir) async {
    final prefix = dir.isEmpty ? '' : '$dir/';
    return [
      for (final name in (await _files(fresh: true)).keys)
        if (name.startsWith(prefix) && !name.substring(prefix.length).contains('/')) name.substring(prefix.length),
    ]..sort();
  }

  @override
  Future<Uint8List?> read(String path) async {
    var f = (await _files())[path];
    f ??= (await _files(fresh: true))[path];
    if (f == null) return null;
    return api.download(f.id);
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    final files = await _files();
    final f = files[path];
    if (f != null) {
      await api.replace(f.id, bytes);
    } else {
      final id = await api.create(await _folder(), path, bytes);
      files[path] = (id: id, modified: DateTime.now());
    }
  }

  @override
  Future<void> delete(String path) async {
    final files = await _files();
    final f = files.remove(path);
    if (f != null) await api.remove(f.id);
  }
}

/// Automatic backups to Google Drive ("CardKeep Backups"), keeping the newest few.
class GoogleDriveBackups {
  final GoogleDriveApi api;
  final String folderName;
  GoogleDriveBackups(this.api, {this.folderName = 'CardKeep Backups'});

  Future<void> upload(String name, Uint8List zip, {int keep = 4}) async {
    final folder = await api.folder(folderName);
    await api.create(folder, name, zip, mime: 'application/zip');
    final all = (await api.list(folder)).entries.where((e) => e.key.endsWith('.zip')).toList()
      ..sort((a, b) => b.value.modified.compareTo(a.value.modified));
    for (final old in all.skip(keep)) {
      await api.remove(old.value.id);
    }
  }
}
