import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'sync_folder.dart';

/// Thrown when a file in the sync folder cannot be decrypted: a wrong
/// passphrase, or a file that was changed or swapped for another.
class FolderCryptoException implements Exception {
  final String message;
  const FolderCryptoException(this.message);
  @override
  String toString() => message;
}

/// The key that encrypts a sync folder, made from the sync passphrase.
///
/// PBKDF2-HMAC-SHA256 turns the passphrase and the folder's salt into a
/// 256-bit AES key. The salt and the iteration count sit in the folder's
/// header in plain text (they are not secret); the passphrase never leaves
/// the device except where the owner saves it (iCloud Keychain, a note).
class FolderKey {
  final Uint8List bytes;
  const FolderKey(this.bytes);

  /// 2023 OWASP figure for PBKDF2-HMAC-SHA256. About a second on a phone, once.
  static const defaultIterations = 600000;

  static Uint8List randomBytes(int n) {
    final r = Random.secure();
    return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
  }

  /// Derives the key off the main thread (it takes about a second on purpose).
  static Future<FolderKey> derive(String passphrase, Uint8List salt, int iterations) async =>
      FolderKey(await Isolate.run(() => deriveSync(passphrase, salt, iterations)));

  static Uint8List deriveSync(String passphrase, Uint8List salt, int iterations) {
    final kdf = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))..init(Pbkdf2Parameters(salt, iterations, 32));
    return kdf.process(Uint8List.fromList(utf8.encode(passphrase.normalizeSpaces())));
  }

  static const _magic = [0x43, 0x4B, 0x45, 0x31]; // "CKE1"

  /// `CKE1` + 12-byte nonce + AES-256-GCM ciphertext and tag. The file's path
  /// is authenticated too, so a file moved to another name will not open.
  Uint8List seal(Uint8List plain, String path) {
    final nonce = randomBytes(12);
    final gcm = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(bytes), 128, nonce, Uint8List.fromList(utf8.encode(path))));
    final sealed = gcm.process(plain);
    return Uint8List.fromList([..._magic, ...nonce, ...sealed]);
  }

  Uint8List open(Uint8List data, String path) {
    if (data.length < 4 + 12 + 16 || !_startsWithMagic(data)) {
      throw const FolderCryptoException('A file in the sync folder is not encrypted the way CardKeep expects.');
    }
    final nonce = Uint8List.sublistView(data, 4, 16);
    final gcm = GCMBlockCipher(AESEngine())
      ..init(false, AEADParameters(KeyParameter(bytes), 128, nonce, Uint8List.fromList(utf8.encode(path))));
    try {
      return gcm.process(Uint8List.sublistView(data, 16));
    } on InvalidCipherTextException {
      throw const FolderCryptoException('The sync passphrase does not open this folder.');
    }
  }

  static bool _startsWithMagic(Uint8List d) =>
      d.length >= 4 && d[0] == _magic[0] && d[1] == _magic[1] && d[2] == _magic[2] && d[3] == _magic[3];
}

extension on String {
  /// The same passphrase typed on two keyboards: trimmed, inner runs of
  /// spaces as one. Case and everything else count.
  String normalizeSpaces() => trim().replaceAll(RegExp(r'\s+'), ' ');
}

/// What the folder says about itself: `cardkeep-sync.json`, never encrypted.
class FolderHeader {
  static const path = 'cardkeep-sync.json';
  static const _check = 'CardKeep sync folder';

  final int version;
  final bool encrypted;
  final Uint8List salt;
  final int iterations;

  /// The words above, sealed with the key: proves a passphrase before any
  /// change file is touched.
  final Uint8List? check;

  /// A random id for this folder; a device that sees it change starts over.
  final String folderId;

  FolderHeader({
    this.version = 1,
    required this.encrypted,
    required this.folderId,
    Uint8List? salt,
    this.iterations = 0,
    this.check,
  }) : salt = salt ?? Uint8List(0);

  static FolderHeader plain() => FolderHeader(encrypted: false, folderId: _id());

  /// A new encrypted header and its key.
  static Future<(FolderHeader, FolderKey)> encryptedWith(
    String passphrase, {
    int iterations = FolderKey.defaultIterations,
  }) async {
    final salt = FolderKey.randomBytes(16);
    final key = await FolderKey.derive(passphrase, salt, iterations);
    final header = FolderHeader(
      encrypted: true,
      folderId: _id(),
      salt: salt,
      iterations: iterations,
      check: key.seal(Uint8List.fromList(utf8.encode(_check)), path),
    );
    return (header, key);
  }

  /// The key for this folder from [passphrase], or null when it does not open it.
  Future<FolderKey?> unlock(String passphrase) async {
    if (!encrypted) return null;
    final key = await FolderKey.derive(passphrase, salt, iterations);
    return opens(key) ? key : null;
  }

  bool opens(FolderKey key) {
    if (!encrypted || check == null) return false;
    try {
      return utf8.decode(key.open(check!, path)) == _check;
    } catch (_) {
      return false;
    }
  }

  static String _id() => base64Url.encode(FolderKey.randomBytes(12));

  Map<String, Object?> toJson() => {
    'app': 'CardKeep',
    'v': version,
    'folder_id': folderId,
    'encrypted': encrypted,
    if (encrypted) 'kdf': 'pbkdf2-sha256',
    if (encrypted) 'salt': base64.encode(salt),
    if (encrypted) 'iterations': iterations,
    if (encrypted) 'check': base64.encode(check!),
  };

  Uint8List encode() => Uint8List.fromList(utf8.encode(const JsonEncoder.withIndent(' ').convert(toJson())));

  /// Null for something that is not a CardKeep header.
  static FolderHeader? decode(Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      final j = (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
      if (j['app'] != 'CardKeep') return null;
      final enc = j['encrypted'] == true;
      return FolderHeader(
        version: (j['v'] as num?)?.toInt() ?? 1,
        folderId: j['folder_id'] as String? ?? '',
        encrypted: enc,
        salt: enc ? base64.decode(j['salt'] as String) : null,
        iterations: enc ? (j['iterations'] as num).toInt() : 0,
        check: enc ? base64.decode(j['check'] as String) : null,
      );
    } catch (_) {
      return null;
    }
  }
}

/// A [SyncFolder] whose files are encrypted with [key] on the way in and
/// decrypted on the way out. File names are not secret: they are device ids,
/// batch numbers and image hashes.
class EncryptedFolder implements SyncFolder {
  final SyncFolder inner;
  final FolderKey key;
  EncryptedFolder(this.inner, this.key);

  @override
  String get label => inner.label;

  @override
  Future<List<String>> list(String dir) => inner.list(dir);

  @override
  Future<Uint8List?> read(String path) async {
    final data = await inner.read(path);
    return data == null ? null : key.open(data, path);
  }

  @override
  Future<void> write(String path, Uint8List bytes) => inner.write(path, key.seal(bytes, path));

  @override
  Future<void> delete(String path) => inner.delete(path);
}
