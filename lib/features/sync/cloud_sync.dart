import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../../app/app_links.dart';
import '../../app/providers.dart';
import '../../core/db/database.dart';
import '../../core/sync/cloud/cloud_backends.dart';
import '../../core/sync/cloud/folder_crypto.dart';
import '../../core/sync/cloud/folder_sync.dart';
import '../../core/sync/cloud/google_drive.dart';
import '../../core/sync/cloud/sync_folder.dart';
import 'sync_providers.dart';

/// The ways CardKeep can sync through the cloud (roadmap S18). Each is off
/// until the owner turns it on in Settings > Cloud sync.
enum CloudTransport {
  /// CardKeep's iCloud Drive folder (iPhone, Mac). iCloud for Windows shows it on a PC.
  icloud('iCloud Drive folder'),

  /// CloudKit: Apple's database, quicker than files (iPhone, Mac).
  cloudkit('iCloud fast sync'),

  /// Google Drive through its web API, after Google sign-in (Android, iPhone).
  gdrive('Google Drive'),

  /// A folder on this PC that a cloud app keeps in step: Google Drive for
  /// desktop or iCloud for Windows (Windows).
  folder('Cloud folder on this PC');

  final String title;
  const CloudTransport(this.title);

  /// The transports this device offers.
  static List<CloudTransport> forThisDevice() {
    if (Platform.isIOS || Platform.isMacOS) return const [icloud, cloudkit, gdrive];
    if (Platform.isAndroid) return const [gdrive];
    if (Platform.isWindows || Platform.isLinux) return const [folder];
    return const [];
  }
}

String get _platform => Platform.isIOS
    ? 'ios'
    : Platform.isMacOS
    ? 'macos'
    : Platform.isAndroid
    ? 'android'
    : Platform.isWindows
    ? 'windows'
    : 'other';

String get defaultDeviceName => switch (_platform) {
  'ios' => 'iPhone',
  'macos' => 'Mac',
  'android' => 'Android phone',
  'windows' => 'Windows PC (${Platform.localHostname})',
  _ => 'CardKeep',
};

/// Cloud sync settings, in `app_settings` (they stay on this device).
class CloudSettings {
  final Set<CloudTransport> on;
  final String? folderPath;
  final bool encrypt;
  final String? passphrase;
  final bool googleSignedIn;

  /// Copy each automatic backup to iCloud Drive / the cloud folder / Google Drive.
  final bool backupCopy;

  const CloudSettings({
    this.on = const {},
    this.folderPath,
    this.encrypt = false,
    this.passphrase,
    this.googleSignedIn = false,
    this.backupCopy = false,
  });
}

class CloudSettingsStore {
  final AppDatabase db;
  CloudSettingsStore(this.db);

  static const _prefix = 'cloud.';

  Future<Map<String, String>> _all() async => {
    for (final r in await db
        .customSelect("SELECT key, value FROM app_settings WHERE key LIKE 'cloud.%'")
        .get())
      r.read<String>('key'): r.read<String>('value'),
  };

  CloudSettings _of(Map<String, String> m) => CloudSettings(
    on: {
      for (final t in CloudTransport.values)
        if (m['${_prefix}on.${t.name}'] == '1') t,
    },
    folderPath: m['${_prefix}folder'],
    encrypt: m['${_prefix}encrypt'] == '1',
    passphrase: m['${_prefix}passphrase'],
    googleSignedIn: (m['${_prefix}google.refresh'] ?? '').isNotEmpty,
    backupCopy: m['${_prefix}backup_copy'] == '1',
  );

  Future<CloudSettings> load() async => _of(await _all());

  Stream<CloudSettings> watch() => db
      .customSelect("SELECT key, value FROM app_settings WHERE key LIKE 'cloud.%'", readsFrom: {db.appSettings})
      .watch()
      .map((rows) => _of({for (final r in rows) r.read<String>('key'): r.read<String>('value')}));

  Future<void> set(String key, String? value) async {
    if (value == null) {
      await db.customStatement('DELETE FROM app_settings WHERE key = ?', ['$_prefix$key']);
    } else {
      await db.customStatement('INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)', ['$_prefix$key', value]);
    }
    db.markTablesUpdated([db.appSettings]);
  }

  Future<String?> get(String key) async => (await _all())['$_prefix$key'];
}

/// How one transport is doing, for the screen.
class TransportStatus {
  final bool running;
  final DateTime? last;
  final String? error;

  /// The folder is encrypted and this device needs the passphrase.
  final FolderHeader? locked;
  final int devices;
  final int waiting;
  final String? progress;
  final FolderRoundResult? lastResult;
  const TransportStatus({
    this.running = false,
    this.last,
    this.error,
    this.locked,
    this.devices = 0,
    this.waiting = 0,
    this.progress,
    this.lastResult,
  });
}

class CloudSyncState {
  final Map<CloudTransport, TransportStatus> status;
  const CloudSyncState([this.status = const {}]);
  bool get running => status.values.any((s) => s.running);
  CloudSyncState put(CloudTransport t, TransportStatus s) => CloudSyncState({...status, t: s});
}

final cloudSettingsStoreProvider = Provider((ref) => CloudSettingsStore(ref.watch(databaseProvider)));
final cloudSettingsProvider = StreamProvider<CloudSettings>((ref) => ref.watch(cloudSettingsStoreProvider).watch());

/// Runs cloud sync while CardKeep is open: when it starts or comes back to
/// the front, a little after you change something, every few minutes, and on
/// "Sync now". Nothing runs while every transport is off.
class CloudSyncController extends Notifier<CloudSyncState> {
  final Map<CloudTransport, FolderSync> _syncs = {};
  final Map<CloudTransport, String> _folderKeys = {}; // how each FolderSync was built
  Timer? _timer;
  Timer? _soon;
  StreamSubscription<Set<TableUpdate>>? _edits;
  AppLifecycleListener? _life;
  bool _busy = false;
  bool _again = false;
  GoogleTokens? _google;

  /// Rounds while open, and the pause after an edit.
  static const every = Duration(minutes: 3);
  static const afterEdit = Duration(seconds: 20);

  /// Tests: build folders without the platform.
  static SyncFolder Function(CloudTransport t, CloudSettings s)? folderOverride;

  CloudSettingsStore get _store => ref.read(cloudSettingsStoreProvider);

  @override
  CloudSyncState build() {
    ref.onDispose(() {
      _timer?.cancel();
      _soon?.cancel();
      _edits?.cancel();
      _life?.dispose();
    });
    ref.listen(cloudSettingsProvider, (_, next) {
      final s = next.value;
      if (s != null) _arm(s);
    });
    return const CloudSyncState();
  }

  void _arm(CloudSettings s) {
    final active = s.on.isNotEmpty;
    if (!active) {
      _timer?.cancel();
      _timer = null;
      _edits?.cancel();
      _edits = null;
      _life?.dispose();
      _life = null;
      return;
    }
    if (_timer != null) return;
    _timer = Timer.periodic(every, (_) => unawaited(syncNow()));
    _life = AppLifecycleListener(onResume: () => unawaited(syncNow()));
    final db = ref.read(databaseProvider);
    _edits = db.tableUpdates(const TableUpdateQuery.any()).listen((_) {
      if (_busy) return; // our own apply
      _soon?.cancel();
      _soon = Timer(afterEdit, () => unawaited(syncNow()));
    });
    unawaited(syncNow());
  }

  /// Starts watching settings (from the app root).
  void start() => ref.read(cloudSettingsProvider);

  // -------------------------------------------------------------- the round

  Future<void> syncNow() async {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        final s = await _store.load();
        for (final t in s.on) {
          if (!CloudTransport.forThisDevice().contains(t)) continue;
          await _round(t, s);
        }
      } while (_again);
    } finally {
      _busy = false;
    }
  }

  void _set(CloudTransport t, TransportStatus Function(TransportStatus old) f) {
    if (!ref.mounted) return;
    state = state.put(t, f(state.status[t] ?? const TransportStatus()));
  }

  Future<void> _round(CloudTransport t, CloudSettings s, {bool retried = false}) async {
    _set(t, (o) => TransportStatus(running: true, last: o.last, devices: o.devices, progress: 'Checking…'));
    try {
      final fs = await _sync(t, s);
      final r = await fs.sync(onProgress: (m) => _set(t, (o) => TransportStatus(running: true, last: o.last, progress: m)));
      _set(t, (_) => TransportStatus(last: DateTime.now(), devices: r.devices, waiting: r.waiting, lastResult: r));
      if (r.movedAnything) ref.read(databaseProvider).markTablesUpdated(ref.read(databaseProvider).allTables);
    } on FolderLockedException catch (e) {
      // Try the passphrase this device already knows (settings, iCloud Keychain).
      if (!retried && await _unlockWithKnown(t, e.header)) return _round(t, s, retried: true);
      _set(t, (o) => TransportStatus(last: o.last, locked: e.header));
    } on CloudUnavailableException catch (e) {
      _set(t, (o) => TransportStatus(last: o.last, error: e.message));
    } on GoogleDriveException catch (e) {
      if (e.needsSignIn) _google = null;
      _set(t, (o) => TransportStatus(last: o.last, error: e.message));
    } on FolderCryptoException catch (e) {
      _set(t, (o) => TransportStatus(last: o.last, error: e.message));
    } on SocketException {
      _set(t, (o) => TransportStatus(last: o.last, error: 'No internet connection. CardKeep tries again later.'));
    } catch (e) {
      _set(t, (o) => TransportStatus(last: o.last, error: 'Sync stopped: $e'));
    }
  }

  Future<FolderSync> _sync(CloudTransport t, CloudSettings s) async {
    final shape = '${s.folderPath}|${s.encrypt}|${s.passphrase?.hashCode}';
    final have = _syncs[t];
    if (have != null && _folderKeys[t] == shape) return have;
    final engine = await ref.read(syncEngineProvider.future);
    final blobs = await ref.read(syncBlobsProvider.future);
    final pass = s.passphrase;
    final fs = FolderSync(
      engine: engine,
      raw: _folder(t, s),
      transport: t.name,
      blobSource: blobs,
      blobSink: blobs,
      deviceName: (await _store.get('device_name')) ?? defaultDeviceName,
      platform: _platform,
      key: have?.key,
      encryptWith: s.encrypt && pass != null ? () => FolderHeader.encryptedWith(pass) : null,
    );
    _syncs[t] = fs;
    _folderKeys[t] = shape;
    return fs;
  }

  SyncFolder _folder(CloudTransport t, CloudSettings s) {
    final o = folderOverride;
    if (o != null) return o(t, s);
    return switch (t) {
      CloudTransport.icloud => ChannelFolder('icloud'),
      CloudTransport.cloudkit => ChannelFolder('cloudkit'),
      CloudTransport.gdrive => GoogleDriveFolder(GoogleDriveApi(http.Client(), _googleToken)),
      CloudTransport.folder => s.folderPath == null
          ? throw const CloudUnavailableException('Choose a folder first.')
          : DirectoryFolder(Directory(s.folderPath!)),
    };
  }

  Future<bool> _unlockWithKnown(CloudTransport t, FolderHeader header) async {
    final candidates = <String>{
      ?(await _store.get('passphrase')),
      ?(await KeychainPassphrase.load()),
    };
    for (final pass in candidates) {
      final key = await header.unlock(pass);
      if (key != null) {
        _syncs[t]?.key = key;
        await _remember(pass, encrypt: true);
        return true;
      }
    }
    return false;
  }

  Future<void> _remember(String pass, {required bool encrypt}) async {
    await _store.set('passphrase', pass);
    await _store.set('encrypt', encrypt ? '1' : null);
  }

  // ------------------------------------------------------------ the screen

  Future<void> setOn(CloudTransport t, bool on) async {
    if (!on) {
      final fs = _syncs.remove(t);
      _folderKeys.remove(t);
      try {
        await fs?.leave();
      } catch (_) {
        // Offline: the others keep a stale announcement until it is cleared up.
      }
      state = CloudSyncState({...state.status}..remove(t));
    }
    await _store.set('on.${t.name}', on ? '1' : null);
    if (on) unawaited(syncNow());
  }

  Future<void> setFolder(String path) async {
    _syncs.remove(CloudTransport.folder);
    await _store.set('folder', path);
    await _store.set('on.${CloudTransport.folder.name}', '1');
    unawaited(syncNow());
  }

  Future<void> setDeviceName(String name) async {
    await _store.set('device_name', name.trim().isEmpty ? null : name.trim());
    _syncs.clear();
  }

  Future<void> setBackupCopy(bool on) => _store.set('backup_copy', on ? '1' : null);

  /// The passphrase for a folder another device encrypted. False: it does not open it.
  Future<bool> unlock(CloudTransport t, String passphrase) async {
    final header = state.status[t]?.locked;
    if (header == null) return false;
    final key = await header.unlock(passphrase);
    if (key == null) return false;
    final s = await _store.load();
    (await _sync(t, s)).key = key;
    await _remember(passphrase, encrypt: true);
    _syncs[t]?.key = key; // _remember changed the settings shape: keep the key on the new one
    unawaited(syncNow());
    return true;
  }

  /// Switches encryption on (with [passphrase]) or off. Every cloud folder
  /// this device uses is emptied and started again; the other devices notice
  /// and send everything again (and ask for the passphrase when it is on).
  Future<void> setEncryption({required bool on, String? passphrase}) async {
    final s = await _store.load();
    for (final t in s.on) {
      try {
        await (await _sync(t, s)).wipe();
      } catch (_) {
        // A folder that cannot be reached now gets a new header on its next round.
      }
    }
    if (on) {
      await _remember(passphrase!, encrypt: true);
    } else {
      await _store.set('encrypt', null);
      await _store.set('passphrase', null);
    }
    _syncs.clear();
    unawaited(syncNow());
  }

  /// Removes CardKeep's files from [t] for every device (and turns it off here).
  Future<void> removeFromCloud(CloudTransport t) async {
    final s = await _store.load();
    await (await _sync(t, s)).wipe();
    await setOn(t, false);
  }

  // ------------------------------------------------------------- Google

  Future<String> _googleToken() async {
    final g = _google;
    if (g != null && g.expires.isAfter(DateTime.now())) return g.access;
    final refresh = await _store.get('google.refresh');
    final client = GoogleConfig.clientFor(_platform);
    if (refresh == null || client.isEmpty) {
      throw const GoogleDriveException(401, 'Sign in to Google Drive first.');
    }
    _google = await GoogleOAuth(client).refresh(refresh);
    return _google!.access;
  }

  /// Opens Google's sign-in page in the browser and waits for it to come back.
  Future<void> googleSignIn() async {
    final client = GoogleConfig.clientFor(_platform);
    if (client.isEmpty) throw const GoogleDriveException(0, 'Google sign-in is not set up in this build of CardKeep.');
    final oauth = GoogleOAuth(client);
    final back = oauthRedirects.stream.map(oauth.codeFrom).firstWhere((c) => c != null);
    await launchUrl(oauth.authorizeUrl(), mode: LaunchMode.externalApplication);
    final code = await back.timeout(const Duration(minutes: 5));
    _google = await oauth.exchange(code!);
    await _store.set('google.refresh', _google!.refresh);
  }

  Future<void> googleSignOut() async {
    final refresh = await _store.get('google.refresh');
    final client = GoogleConfig.clientFor(_platform);
    if (refresh != null && client.isNotEmpty) await GoogleOAuth(client).revoke(refresh);
    _google = null;
    await _store.set('google.refresh', null);
    await setOn(CloudTransport.gdrive, false);
  }

  // ------------------------------------------------------------- backups

  /// Copies a finished backup to the owner's cloud when "Keep a copy in the
  /// cloud" is on. Returns where it went, or null.
  Future<String?> copyBackup(File zip) async {
    final s = await _store.load();
    if (!s.backupCopy) return null;
    final name = p.basename(zip.path);
    final bytes = await zip.readAsBytes();
    final places = <String>[];
    if (Platform.isIOS || Platform.isMacOS) {
      final where = await cloudChannel.invokeMethod<String>('icloud.saveFile', {
        'name': name,
        'folder': 'Backups',
        'bytes': bytes,
      });
      if (where != null) places.add(where);
    } else if (s.folderPath != null) {
      final dir = Directory(p.join(p.dirname(s.folderPath!), 'CardKeep Backups'));
      await dir.create(recursive: true);
      await File(p.join(dir.path, name)).writeAsBytes(bytes, flush: true);
      places.add(dir.path);
    }
    if (s.googleSignedIn) {
      await GoogleDriveBackups(GoogleDriveApi(http.Client(), _googleToken)).upload(name, bytes);
      places.add('Google Drive › CardKeep Backups');
    }
    return places.isEmpty ? null : places.join(' and ');
  }
}

final cloudSyncProvider = NotifierProvider<CloudSyncController, CloudSyncState>(CloudSyncController.new);
