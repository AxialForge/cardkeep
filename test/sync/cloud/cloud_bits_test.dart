import 'dart:math';

import 'package:card_organizer/core/sync/cloud/cloud_backends.dart';
import 'package:card_organizer/features/sync/cloud_sync_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('the PC folder picker offers iCloud for Windows and Google Drive for desktop when they are there', () {
    final home = p.join('home', 'joe');
    final present = {
      p.join(home, 'iCloudDrive', 'iCloud~com~axialforge~cardkeep'),
      'G:/My Drive',
      'G:\\My Drive',
    };
    final found = DesktopCloudFolders.find(
      env: {'USERPROFILE': home},
      exists: present.contains,
      driveLetters: const ['G'],
    );
    expect(found.map((f) => f.name), ['iCloud Drive › CardKeep', 'Google Drive (G:)']);
    expect(found.first.path, p.join(home, 'iCloudDrive', 'iCloud~com~axialforge~cardkeep', 'Sync'));
    expect(found.last.path, endsWith('CardKeep Sync'));
    expect(DesktopCloudFolders.find(env: {'USERPROFILE': home}, exists: (_) => false, driveLetters: const ['G']), isEmpty);
  });

  test('a suggested passphrase is five words and a number, long enough', () {
    final s = suggestPassphrase(Random(1));
    final parts = s.split('-');
    expect(parts, hasLength(6));
    expect(int.tryParse(parts.last), isNotNull);
    expect(s.length, greaterThanOrEqualTo(12));
    expect(suggestPassphrase(Random(2)), isNot(s));
  });
}
