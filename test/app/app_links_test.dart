import 'package:card_organizer/app/app_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the widget opens the camera for one card', () {
    expect(appLinkLocation('cardkeep:///scan?mode=single'), '/scan?mode=single');
    expect(appLinkLocation('cardkeep://scan?mode=single'), '/scan?mode=single');
    expect(appLinkLocation('cardkeep:///scan'), '/scan?mode=single');
  });

  test('batch, from photos and the review queue', () {
    expect(appLinkLocation('cardkeep:///scan?mode=batch'), '/scan?mode=batch');
    expect(appLinkLocation('cardkeep:///scan?mode=single&pick=1'), '/scan?mode=single&pick=1');
    expect(appLinkLocation('cardkeep:///queue'), '/queue');
    expect(appLinkLocation('cardkeep://'), '/');
  });

  test('anything else is ignored rather than routed', () {
    expect(appLinkLocation('cardkeep:///scan?mode=nonsense'), '/scan?mode=single');
    expect(appLinkLocation('cardkeep:///scan?mode=batch&pick=1'), '/scan?mode=batch', reason: 'pick is single only');
    expect(appLinkLocation('cardkeep:///contact/abc/edit'), isNull);
    expect(appLinkLocation('cardkeep:///settings/lock'), isNull);
    expect(appLinkLocation('https://example.com/scan'), isNull);
    expect(appLinkLocation('file:///private/var/mobile/a.vcf'), isNull);
    expect(appLinkLocation('not a link'), isNull);
  });
}
