import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../db/database.dart';

import '../blob_transfer.dart';
import '../change_set.dart';
import '../net/sync_server.dart' show KindAwareBlobSink;
import '../net/wire.dart';
import '../sync_engine.dart';
import 'folder_crypto.dart';
import 'sync_folder.dart';

/// Marks a device that CardKeep only knows through a cloud folder (no Wi-Fi
/// pairing). Kept in `devices.cert_fingerprint`; Wi-Fi pairing replaces it.
const cloudPeerMark = 'cloud';

/// Thrown when the folder is encrypted and this device has no key that opens it.
class FolderLockedException implements Exception {
  /// The header, so the screen can ask for the passphrase and unlock it.
  final FolderHeader header;
  const FolderLockedException(this.header);
  @override
  String toString() => 'The sync folder is encrypted. Enter the sync passphrase on this device.';
}

/// What one round did.
class FolderRoundResult {
  final int received, sent, imagesDown, imagesUp, conflicts, devices;

  /// Batches this device sent that the other device has not picked up yet.
  final int waiting;
  const FolderRoundResult({
    this.received = 0,
    this.sent = 0,
    this.imagesDown = 0,
    this.imagesUp = 0,
    this.conflicts = 0,
    this.devices = 0,
    this.waiting = 0,
  });

  bool get movedAnything => received + sent + imagesDown + imagesUp > 0;
}

/// Sync through a shared folder (iCloud Drive, CloudKit, Google Drive).
///
/// The same change sets and merge rules as Wi-Fi sync (S16); only the way they
/// travel differs. Each device writes, for each other device it sees, one batch
/// of change pages at a time, and the other device answers with an ack:
///
/// ```
/// cardkeep-sync.json                     the header (encrypted or not, salt)
/// devices/<id>.json                      "I sync through this folder"
/// outbox/<from>/<to>/<batch>.<n>.json    change pages for one device
/// outbox/<from>/<to>/<batch>.done        written last: the batch is whole
/// outbox/<from>/<to>/<batch>.ack         the receiver applied it (its conflicts)
/// blobs/<sha256>                          card photos and logos, by content
/// ```
///
/// The sender acknowledges a batch only when the ack arrives (so the
/// watermark moves only once the other device really has the rows), then
/// removes the batch. Applying is idempotent, so a batch read twice (a crash
/// between apply and ack, a cloud that delivered late) does no harm. No clock
/// offset is measured through a folder: the devices' own clocks are trusted,
/// which phones and PCs keep on network time anyway.
class FolderSync {
  final SyncEngine engine;

  /// The folder as stored (the header is read from here, unencrypted).
  final SyncFolder raw;

  /// Which transport this is ('icloud', 'cloudkit', 'gdrive', 'folder'): its
  /// own batches and settings, so two transports can run side by side.
  final String transport;
  final BlobSource? blobSource;
  final BlobSink? blobSink;
  final String deviceName;
  final String platform;

  /// Rows per page.
  final int pageRows;

  /// The key this device holds for an encrypted folder (null: none yet).
  FolderKey? key;

  /// Makes an encrypted header and its key, when this device wants a folder
  /// it creates to be encrypted (null: a new folder is plain). Only called
  /// for a new folder, as deriving the key takes a moment.
  Future<(FolderHeader, FolderKey)> Function()? encryptWith;

  final DateTime Function() clock;

  FolderSync({
    required this.engine,
    required this.raw,
    required this.transport,
    this.blobSource,
    this.blobSink,
    this.deviceName = 'CardKeep',
    this.platform = 'ios',
    this.pageRows = 2000,
    this.key,
    this.encryptWith,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  AppDatabase get _db => engine.db;
  String get _prefix => 'sync.cloud.$transport';

  // ------------------------------------------------------------------ header

  /// Reads the folder's header, making it when the folder is new. Returns the
  /// folder to work with (encrypted or plain).
  Future<SyncFolder> open() async {
    var header = FolderHeader.decode(await raw.read(FolderHeader.path));
    if (header == null) {
      if (encryptWith != null) {
        final (h, k) = await encryptWith!();
        header = h;
        key = k;
      } else {
        header = FolderHeader.plain();
      }
      await raw.write(FolderHeader.path, header.encode());
    }
    // A folder started over (encryption switched, or emptied): forget what
    // was in flight there; the watermarks still say what each device has.
    final known = await _get('folder_id');
    if (known != header.folderId) {
      await _clearState();
      await _set('folder_id', header.folderId);
    }
    if (!header.encrypted) return raw;
    final k = key;
    if (k == null || !header.opens(k)) throw FolderLockedException(header);
    return EncryptedFolder(raw, k);
  }

  // ------------------------------------------------------------------- round

  Future<FolderRoundResult> sync({void Function(String message)? onProgress}) async {
    final folder = await open();
    final me = await engine.myDeviceId();
    final now = clock().millisecondsSinceEpoch ~/ 1000;

    // 1. Say we are here, and meet the others.
    await folder.write(
      'devices/$me.json',
      _json({'id': me, 'name': deviceName, 'platform': platform, 'seen': now, 'format': syncFormatVersion}),
    );
    final others = <String>[];
    for (final name in await folder.list('devices')) {
      if (!name.endsWith('.json')) continue;
      final id = name.substring(0, name.length - 5);
      if (id == me) continue;
      final Map<String, Object?> info;
      try {
        info = _decode(await folder.read('devices/$name'));
      } on FolderCryptoException {
        rethrow;
      } catch (_) {
        continue; // half-synced or damaged; next round
      }
      if (info.isEmpty) continue;
      others.add(id);
      await _meet(id, info);
    }

    var received = 0, sent = 0, conflicts = 0, waiting = 0;
    final pending = await _pendingDownloads();

    // 2. Take what the others left for us.
    for (final from in others) {
      final dir = 'outbox/$from/$me';
      final names = await folder.list(dir);
      final batches = [
        for (final n in names)
          if (n.endsWith('.done')) n.substring(0, n.length - 5),
      ]..sort();
      for (final batch in batches) {
        if (names.contains('$batch.ack')) continue; // applied; the sender clears it up
        onProgress?.call('Receiving changes…');
        final done = _decode(await folder.read('$dir/$batch.done'));
        final pages = (done['pages'] as num?)?.toInt() ?? 0;
        final found = <SyncConflict>[];
        var whole = true;
        for (var i = 0; i < pages; i++) {
          final bytes = await folder.read('$dir/$batch.$i.json');
          if (bytes == null) {
            whole = false; // the cloud has not brought this page down yet
            break;
          }
          final cs = ChangeSet.decode(utf8.decode(bytes));
          final kinds = blobKindsOf(cs);
          final result = await engine.apply(cs);
          received += cs.rowCount;
          found.addAll(result.conflicts);
          for (final h in result.blobsNeeded) {
            pending[h] = kinds[h] ?? blobKindCard;
          }
        }
        if (!whole) continue;
        conflicts += found.length;
        await _savePendingDownloads(pending);
        await folder.write('$dir/$batch.ack', _json({'conflicts': [for (final c in found) conflictToJson(c)]}));
      }
    }

    // 3. Images we were told about.
    var down = 0;
    if (blobSink != null && pending.isNotEmpty) {
      onProgress?.call('Bringing down card photos…');
      for (final e in pending.entries.toList()) {
        if (await blobSink!.has(e.key)) {
          pending.remove(e.key);
          continue;
        }
        final bytes = await folder.read('blobs/${e.key}');
        if (bytes == null) continue; // not uploaded or not synced down yet
        if (sha256.convert(bytes).toString() != e.key) {
          pending.remove(e.key); // damaged copy: ignore it, never keep a wrong image
          continue;
        }
        final sink = blobSink!;
        if (sink is KindAwareBlobSink) (sink as KindAwareBlobSink).expect(e.key, e.value);
        if (await sink.received(e.key) > 0 && await sink.commit(e.key)) {
          // A Wi-Fi round had brought the whole image already.
          down++;
          pending.remove(e.key);
          continue;
        }
        await sink.write(e.key, 0, bytes);
        if (await sink.commit(e.key)) down++;
        pending.remove(e.key);
      }
      await _savePendingDownloads(pending);
    }

    // 4. Send ours, one batch per device at a time.
    var up = 0;
    final uploaded = (await folder.list('blobs')).toSet();
    for (final to in others) {
      final dir = 'outbox/$me/$to';
      final inFlight = await _get('out.$to');
      if (inFlight != null) {
        final names = await folder.list(dir);
        if (names.contains('$inFlight.ack')) {
          final ack = _decode(await folder.read('$dir/$inFlight.ack'));
          final peerConflicts = [
            for (final c in (ack['conflicts'] as List? ?? const [])) conflictFromJson((c as Map).cast<String, Object?>()),
          ];
          final pages = await _get('out.$to.pages');
          final n = int.tryParse(pages ?? '') ?? 0;
          for (var i = 0; i < n; i++) {
            final bytes = await folder.read('$dir/$inFlight.$i.json');
            if (bytes == null) continue;
            await engine.acknowledge(to, ChangeSet.decode(utf8.decode(bytes)), peerConflicts: peerConflicts);
          }
          for (var i = 0; i < n; i++) {
            await folder.delete('$dir/$inFlight.$i.json');
          }
          await folder.delete('$dir/$inFlight.done');
          await folder.delete('$dir/$inFlight.ack');
          await _set('out.$to.sent', await _get('out.$to.hash'));
          await _del('out.$to');
        } else if (!names.contains('$inFlight.done')) {
          // The batch is gone (folder emptied): send again from the watermark.
          await _del('out.$to');
        } else {
          waiting++;
          continue;
        }
      }

      // A new batch: everything this device has not seen yet.
      final pages = <ChangeSet>[];
      String? cursor;
      do {
        final cs = await engine.buildChanges(peerId: to, cursor: cursor, limit: pageRows);
        pages.add(cs);
        cursor = cs.next;
      } while (cursor != null);
      final rows = pages.fold<int>(0, (n, cs) => n + cs.rowCount);
      if (rows == 0) continue;
      // Rows on the watermark's edge are sent again by design (see
      // SyncEngine.buildChanges). The same rows as last time: nothing to do.
      final hash = sha256.convert(utf8.encode(jsonEncode([for (final cs in pages) cs.tables]))).toString();
      if (hash == await _get('out.$to.sent')) continue;

      onProgress?.call('Sending changes…');
      // Images first, so a device that sees the batch can fetch them.
      if (blobSource != null) {
        for (final cs in pages) {
          for (final h in cs.blobs) {
            if (uploaded.contains(h)) continue;
            final size = await blobSource!.size(h);
            if (size == null) continue;
            final bytes = await blobSource!.read(h, 0, size);
            if (bytes.length != size) continue;
            await folder.write('blobs/$h', bytes);
            uploaded.add(h);
            up++;
          }
        }
      }
      // Time first (batches sort in order), then random: a name is never reused.
      final batch =
          'b${clock().millisecondsSinceEpoch.toString().padLeft(15, '0')}-${base64Url.encode(FolderKey.randomBytes(6))}';
      for (var i = 0; i < pages.length; i++) {
        await folder.write('$dir/$batch.$i.json', Uint8List.fromList(utf8.encode(pages[i].encode())));
      }
      await folder.write('$dir/$batch.done', _json({'pages': pages.length, 'rows': rows}));
      await _set('out.$to', batch);
      await _set('out.$to.pages', '${pages.length}');
      await _set('out.$to.hash', hash);
      sent += rows;
      waiting++;
    }

    await _set('last', '$now');
    return FolderRoundResult(
      received: received,
      sent: sent,
      imagesDown: down,
      imagesUp: up,
      conflicts: conflicts,
      devices: others.length,
      waiting: waiting,
    );
  }

  /// Takes this device out of the folder: its announcement and its outboxes
  /// go, so the others stop writing for it. The others' data is not touched.
  Future<void> leave() async {
    final me = await engine.myDeviceId();
    await raw.delete('devices/$me.json');
    for (final to in await _outboxTargets(me)) {
      final dir = 'outbox/$me/$to';
      for (final n in await raw.list(dir)) {
        await raw.delete('$dir/$n');
      }
    }
    await _clearState();
  }

  /// Empties the folder for every device: the owner switched encryption on or
  /// off, changed the passphrase, or asked to remove CardKeep's data from the
  /// cloud. Each device notices the new header and sends everything again.
  Future<void> wipe() async {
    final me = await engine.myDeviceId();
    final ids = <String>{me, for (final p in await engine.peers()) p.id};
    for (final n in await raw.list('devices')) {
      if (n.endsWith('.json')) ids.add(n.substring(0, n.length - 5));
    }
    for (final from in ids) {
      for (final to in ids) {
        if (from == to) continue;
        for (final n in await raw.list('outbox/$from/$to')) {
          await raw.delete('outbox/$from/$to/$n');
        }
      }
    }
    for (final dir in ['devices', 'blobs']) {
      for (final n in await raw.list(dir)) {
        await raw.delete('$dir/$n');
      }
    }
    await raw.delete(FolderHeader.path);
    await _clearState();
    await _del('folder_id');
  }

  Future<List<String>> _outboxTargets(String me) async {
    final targets = <String>{};
    for (final p in await engine.peers()) {
      targets.add(p.id);
    }
    return targets.toList();
  }

  /// When this device last finished a round through this transport.
  Future<DateTime?> lastRound() async {
    final s = int.tryParse(await _get('last') ?? '');
    return s == null ? null : DateTime.fromMillisecondsSinceEpoch(s * 1000);
  }

  // ------------------------------------------------------------------ peers

  Future<void> _meet(String id, Map<String, Object?> info) async {
    final name = (info['name'] as String?)?.trim();
    final platform = info['platform'] as String? ?? 'unknown';
    final known = await engine.peer(id);
    final row = await _db
        .customSelect('SELECT cert_fingerprint FROM devices WHERE uuid = ?', variables: [Variable.withString(id)])
        .getSingleOrNull();
    final cert = row?.read<String>('cert_fingerprint') ?? '';
    // A device also paired over Wi-Fi keeps its certificate and clock offset.
    if (known != null && cert.isNotEmpty && cert != cloudPeerMark) return;
    if (known != null && known.name == (name ?? known.name) && cert == cloudPeerMark) return;
    await engine.registerPeer(
      id,
      name: (name == null || name.isEmpty) ? 'Another device' : name,
      platform: platform,
      certFingerprint: cloudPeerMark,
    );
  }

  // ------------------------------------------------------------------ state

  Future<String?> _get(String k) async => (await _db
          .customSelect('SELECT value FROM app_settings WHERE key = ?', variables: [Variable.withString('$_prefix.$k')])
          .getSingleOrNull())
      ?.read<String>('value');

  Future<void> _set(String k, String? v) async {
    if (v == null) return _del(k);
    await _db.customStatement('INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)', ['$_prefix.$k', v]);
  }

  Future<void> _del(String k) => _db.customStatement('DELETE FROM app_settings WHERE key = ?', ['$_prefix.$k']);

  Future<void> _clearState() => _db.customStatement(
    "DELETE FROM app_settings WHERE key LIKE ? AND key NOT LIKE ?",
    ['$_prefix.%', '$_prefix.folder_id'],
  );

  Future<Map<String, String>> _pendingDownloads() async {
    final s = await _get('pending');
    if (s == null) return {};
    try {
      return (jsonDecode(s) as Map).cast<String, String>();
    } catch (_) {
      return {};
    }
  }

  Future<void> _savePendingDownloads(Map<String, String> p) => _set('pending', p.isEmpty ? null : jsonEncode(p));

  static Uint8List _json(Object o) => Uint8List.fromList(utf8.encode(jsonEncode(o)));

  static Map<String, Object?> _decode(Uint8List? bytes) {
    if (bytes == null) return const {};
    final j = jsonDecode(utf8.decode(bytes));
    return j is Map ? j.cast<String, Object?>() : const {};
  }
}
