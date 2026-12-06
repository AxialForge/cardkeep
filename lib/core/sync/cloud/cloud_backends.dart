import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'sync_folder.dart';

/// The iPhone's native cloud code (`ios/Runner/CloudSync.swift`).
const cloudChannel = MethodChannel('cardkeep/cloud');

/// Thrown when a cloud service is not there: iCloud signed out, iCloud Drive
/// off for CardKeep, no network for CloudKit.
class CloudUnavailableException implements Exception {
  final String message;
  const CloudUnavailableException(this.message);
  @override
  String toString() => message;
}

/// A sync folder kept by the native side: `icloud` (CardKeep's iCloud Drive
/// folder) or `cloudkit` (records in the owner's private CloudKit database).
class ChannelFolder implements SyncFolder {
  final String kind;
  final MethodChannel channel;
  ChannelFolder(this.kind, {this.channel = cloudChannel});

  @override
  String get label => kind == 'icloud' ? 'iCloud Drive › CardKeep › Sync' : 'iCloud (CloudKit)';

  Future<T?> _call<T>(String method, Map<String, Object?> args) async {
    try {
      return await channel.invokeMethod<T>('$kind.$method', args);
    } on PlatformException catch (e) {
      if (e.code == 'no_icloud') throw CloudUnavailableException(e.message ?? 'iCloud is not available.');
      final m = e.message ?? '';
      // CloudKit without network or account: say so plainly.
      if (m.contains('network') || m.contains('Network') || m.contains('not authenticated')) {
        throw CloudUnavailableException(m);
      }
      rethrow;
    }
  }

  @override
  Future<List<String>> list(String dir) async =>
      [for (final n in (await _call<List<Object?>>('list', {'path': dir})) ?? const []) n as String];

  @override
  Future<Uint8List?> read(String path) => _call<Uint8List>('read', {'path': path});

  @override
  Future<void> write(String path, Uint8List bytes) => _call<void>('write', {'path': path, 'bytes': bytes});

  @override
  Future<void> delete(String path) => _call<void>('delete', {'path': path});

  /// {available: bool, signedIn: bool?}
  Future<bool> available() async {
    try {
      final s = await channel.invokeMapMethod<String, Object?>('$kind.status');
      return s?['available'] == true;
    } on MissingPluginException {
      return false;
    }
  }
}

/// The sync passphrase in iCloud Keychain (iPhone and Mac): it follows the
/// owner's Apple Account to their other Apple devices.
class KeychainPassphrase {
  static Future<bool> save(String value) async {
    if (!Platform.isIOS && !Platform.isMacOS) return false;
    try {
      return await cloudChannel.invokeMethod<bool>('passphrase.save', {'value': value}) ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<String?> load() async {
    if (!Platform.isIOS && !Platform.isMacOS) return null;
    try {
      return await cloudChannel.invokeMethod<String>('passphrase.load');
    } on MissingPluginException {
      return null;
    }
  }

  static Future<void> delete() async {
    if (!Platform.isIOS && !Platform.isMacOS) return;
    try {
      await cloudChannel.invokeMethod<void>('passphrase.delete');
    } on MissingPluginException {
      // nothing saved
    }
  }
}

/// Where Google Drive for desktop and iCloud for Windows keep their folders
/// on this PC, so the folder picker can offer them first.
class DesktopCloudFolders {
  /// [env] and [exists] are for tests.
  static List<({String name, String path})> find({
    Map<String, String>? env,
    bool Function(String path)? exists,
    List<String>? driveLetters,
  }) {
    final e = env ?? Platform.environment;
    final has = exists ?? (String s) => Directory(s).existsSync();
    final home = e['USERPROFILE'] ?? e['HOME'] ?? '';
    final out = <({String name, String path})>[];
    // iCloud for Windows: CardKeep's own folder (its iCloud container's Documents).
    for (final root in [p.join(home, 'iCloudDrive'), p.join(home, 'iCloud Drive')]) {
      final ck = p.join(root, 'iCloud~com~axialforge~cardkeep');
      if (has(ck)) out.add((name: 'iCloud Drive › CardKeep', path: p.join(ck, 'Sync')));
    }
    // Google Drive for desktop: a drive letter (G: by default) or a folder in the profile.
    for (final letter in driveLetters ?? const ['G', 'H', 'I', 'J', 'K']) {
      for (final my in ['My Drive', 'Meine Ablage', 'Mon Drive', 'Mi unidad']) {
        final d = '$letter:${Platform.isWindows ? r'\' : '/'}$my';
        if (has(d)) out.add((name: 'Google Drive ($letter:)', path: p.join(d, 'CardKeep Sync')));
      }
    }
    final gHome = p.join(home, 'Google Drive', 'My Drive');
    if (has(gHome)) out.add((name: 'Google Drive', path: p.join(gHome, 'CardKeep Sync')));
    return out;
  }
}
