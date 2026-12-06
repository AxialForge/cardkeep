import 'package:card_organizer/core/links/link_launcher.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<Uri> opened(TargetPlatform platform) async {
    late Uri seen;
    debugDefaultTargetPlatformOverride = platform;
    try {
      await LinkLauncher((u) async {
        seen = u;
        return true;
      }).map('1 Infinite Loop, Cupertino');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    return seen;
  }

  test('iPhone: an address opens Apple Maps, not whatever claims geo: (Google Earth)', () async {
    expect((await opened(TargetPlatform.iOS)).toString(), 'maps://?q=1%20Infinite%20Loop%2C%20Cupertino');
  });

  test('Android: the geo: link, which opens the default maps app', () async {
    expect((await opened(TargetPlatform.android)).toString(), 'geo:0,0?q=1%20Infinite%20Loop%2C%20Cupertino');
  });
}
