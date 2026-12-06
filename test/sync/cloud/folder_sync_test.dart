import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:card_organizer/core/sync/blob_transfer.dart';
import 'package:card_organizer/core/sync/cloud/folder_crypto.dart';
import 'package:card_organizer/core/sync/cloud/folder_sync.dart';
import 'package:card_organizer/core/sync/cloud/sync_folder.dart';
import 'package:card_organizer/core/sync/sync_engine.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';

import '../sync_helpers.dart';

/// A device in a test: a node plus its folder sync.
class Device {
  final Node node;
  final MemoryBlobStore blobs = MemoryBlobStore();
  late final SyncEngine engine;
  late FolderSync sync;
  Device(this.node, SyncFolder folder, {String name = 'Phone'}) {
    engine = SyncEngine(node.db, blobs: blobs, clock: () => DateTime.fromMillisecondsSinceEpoch(node.t * 1000));
    sync = FolderSync(
      engine: engine,
      raw: folder,
      transport: 'test',
      blobSource: blobs,
      blobSink: blobs,
      deviceName: name,
      clock: () => DateTime.fromMillisecondsSinceEpoch(node.t * 1000),
    );
  }
  Future<FolderRoundResult> round() async {
    node.world.advance(1);
    return sync.sync();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late World w;
  late Node a, b;
  late MemoryFolder folder;

  setUp(() async {
    w = World();
    a = Node('A', w);
    b = Node('B', w);
    await a.init();
    await b.init();
    folder = MemoryFolder();
  });

  tearDown(() async {
    await a.close();
    await b.close();
  });

  test('two devices that never paired find each other and end up with the same contacts', () async {
    final pa = Device(a, folder, name: 'iPhone');
    final pb = Device(b, folder, name: 'Windows PC');
    await a.person('Dana', company: 'Acme');
    await b.person('Eli', company: 'Globex');

    await pa.round(); // A: announces, sees nobody yet
    final r1 = await pb.round(); // B: meets A, sends its batch
    expect(r1.devices, 1);
    expect(r1.sent, greaterThan(0));
    final r2 = await pa.round(); // A: applies B's batch and acks, sends its own
    expect(r2.received, greaterThan(0));
    await pb.round(); // B: applies A's, acks; sees A's ack of its own batch
    await pa.round(); // A: sees B's ack

    expect(firstDiff(await dump(a.db), await dump(b.db)), 'same');
    final names = (await a.engine.peers()).map((p) => p.name);
    expect(names, ['Windows PC']);
    expect(folder.files.keys.where((k) => k.startsWith('outbox/')), isEmpty, reason: 'acked batches are cleared up');

    // Nothing changed: rounds move nothing and write no new batches.
    final quiet = await pb.round();
    expect(quiet.sent, 0);
    expect((await pa.round()).sent, 0);
    expect(folder.files.keys.where((k) => k.startsWith('outbox/')), isEmpty);
  });

  test('an edit on either side arrives; one batch per device at a time', () async {
    final pa = Device(a, folder);
    final pb = Device(b, folder);
    final dana = await a.person('Dana');
    for (var i = 0; i < 4; i++) {
      await pa.round();
      await pb.round();
    }
    w.advance(600);
    await a.set('people', dana, {'notes': 'Met at the expo'});
    final first = await pa.round();
    expect(first.sent, greaterThan(0));
    w.advance(600);
    await a.set('people', dana, {'middle': 'J'});
    final second = await pa.round();
    expect(second.sent, 0, reason: 'the first batch is still waiting for B');
    expect(second.waiting, 1);
    for (var i = 0; i < 3; i++) {
      await pb.round();
      await pa.round();
    }
    final row = (await b.row('people', dana))!;
    expect(row['notes'], 'Met at the expo');
    expect(row['middle'], 'J');
  });

  test('card photos travel through blobs/ and arrive whole', () async {
    final pa = Device(a, folder);
    final pb = Device(b, folder);
    final front = pa.blobs.put(Uint8List.fromList(List<int>.generate(5000, (i) => i % 251)));
    final p = await a.person('Dana');
    await a.db.customStatement(
      'INSERT INTO cards (uuid, person_id, front_sha256, status) VALUES (?, ?, ?, ?)',
      ['card1', p, front, 'saved'],
    );
    await pb.round();
    final up = await pa.round();
    expect(up.imagesUp, 1);
    expect(folder.files['blobs/$front'], isNotNull);
    final down = await pb.round();
    expect(down.imagesDown, 1);
    expect(pb.blobs.get(front), pa.blobs.get(front));
  });

  test('a device that leaves takes its files out; the other stops writing for it', () async {
    final pa = Device(a, folder);
    final pb = Device(b, folder);
    await a.person('Dana');
    await pb.round();
    await pa.round(); // batch for B is waiting
    expect(folder.files.keys.any((k) => k.startsWith('outbox/${a.id}/')), isTrue);
    await pa.sync.leave();
    expect(folder.files.containsKey('devices/${a.id}.json'), isFalse);
    expect(folder.files.keys.any((k) => k.startsWith('outbox/${a.id}/')), isFalse);
    final r = await pb.round();
    expect(r.devices, 0);
  });

  test('wipe empties the folder; both sides start over and still agree', () async {
    final pa = Device(a, folder);
    final pb = Device(b, folder);
    await a.person('Dana');
    for (var i = 0; i < 3; i++) {
      await pa.round();
      await pb.round();
    }
    await b.person('Eli');
    await pb.round(); // Eli's batch is waiting
    await pa.sync.wipe();
    expect(folder.files, isEmpty);
    for (var i = 0; i < 3; i++) {
      await pa.round();
      await pb.round();
    }
    expect(await a.count('SELECT COUNT(*) AS n FROM people'), 2);
    expect(firstDiff(await dump(a.db), await dump(b.db)), 'same');
  });

  test('a folder started over is noticed and everything is sent again', () async {
    final pa = Device(a, folder);
    final pb = Device(b, folder);
    await a.person('Dana');
    await pb.round();
    await pa.round(); // batch waiting for B
    folder.files.clear(); // the owner emptied the folder
    await pa.round(); // new header, re-announce
    await pb.round();
    final r = await pa.round();
    expect(r.sent, greaterThan(0), reason: 'the lost batch is built again from the watermark');
    await pb.round();
    expect(await b.count('SELECT COUNT(*) AS n FROM people'), 1);
  });

  group('encryption', () {
    test('files are unreadable without the passphrase; the right one opens them', () async {
      final (header, key) = await FolderHeader.encryptedWith('correct horse battery staple', iterations: 1000);
      final pa = Device(a, folder)..sync.encryptWith = () async => (header, key);
      await a.person('Dana', company: 'Acme');
      final pb = Device(b, folder);

      await pa.round();
      expect(() => pb.round(), throwsA(isA<FolderLockedException>()));

      final stored = FolderHeader.decode(folder.files[FolderHeader.path])!;
      expect(stored.encrypted, isTrue);
      expect(await stored.unlock('wrong horse'), isNull);
      pb.sync.key = await stored.unlock('  correct   horse battery staple ');
      expect(pb.sync.key, isNotNull, reason: 'spaces typed differently still match');

      await pb.round();
      await pa.round();
      await pb.round();
      expect(await b.count("SELECT COUNT(*) AS n FROM people WHERE first = 'Dana'"), 1);

      for (final e in folder.files.entries) {
        if (e.key == FolderHeader.path) continue;
        final text = latin1.decode(e.value);
        expect(text.contains('Dana'), isFalse, reason: '${e.key} must not hold names in the clear');
        expect(text.contains('Acme'), isFalse);
        expect(text.startsWith('CKE1'), isTrue);
      }
    });

    test('a file moved to another name or changed does not open', () {
      final key = FolderKey(FolderKey.randomBytes(32));
      final sealed = key.seal(Uint8List.fromList(utf8.encode('hello')), 'devices/a.json');
      expect(utf8.decode(key.open(sealed, 'devices/a.json')), 'hello');
      expect(() => key.open(sealed, 'devices/b.json'), throwsA(isA<FolderCryptoException>()));
      final tampered = Uint8List.fromList(sealed)..[20] ^= 1;
      expect(() => key.open(tampered, 'devices/a.json'), throwsA(isA<FolderCryptoException>()));
      final other = FolderKey(FolderKey.randomBytes(32));
      expect(() => other.open(sealed, 'devices/a.json'), throwsA(isA<FolderCryptoException>()));
    });

    test('PBKDF2-HMAC-SHA256 matches the RFC 7914 test vector', () {
      final out = FolderKey.deriveSync('passwd', Uint8List.fromList(utf8.encode('salt')), 1);
      // RFC 7914 section 11: PBKDF2-HMAC-SHA256 (P="passwd", S="salt", c=1), first 32 bytes.
      expect(
        out.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc',
      );
    });
  });

  test('a folder on disk: atomic writes, hidden temp files skipped, missing things are empty', () async {
    final dir = await Directory.systemTemp.createTemp('ck_folder');
    addTearDown(() => dir.delete(recursive: true));
    final f = DirectoryFolder(dir);
    expect(await f.list('outbox/x'), isEmpty);
    expect(await f.read('nope.json'), isNull);
    await f.delete('nope.json');
    await f.write('outbox/x/y/b1.0.json', Uint8List.fromList([1, 2, 3]));
    await f.write('outbox/x/y/b1.0.json', Uint8List.fromList([4, 5]));
    File('${dir.path}/outbox/x/y/.partial.tmp').writeAsStringSync('x');
    expect(await f.list('outbox/x/y'), ['b1.0.json']);
    expect(await f.read('outbox/x/y/b1.0.json'), [4, 5]);
    await f.delete('outbox/x/y/b1.0.json');
    expect(await f.list('outbox/x/y'), isEmpty);

    // Two devices over the same folder on disk.
    final pa = Device(a, f);
    final pb = Device(b, f);
    await a.person('Dana');
    for (var i = 0; i < 3; i++) {
      await pa.round();
      await pb.round();
    }
    expect(await b.count('SELECT COUNT(*) AS n FROM people'), 1);
  });
}
