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

  test('the Follow-ups widget opens the list or one contact', () {
    expect(appLinkLocation('cardkeep:///followups'), '/followups');
    const id = '3f2b8c1e-9a4d-4e7b-8f01-2c3d4e5f6a7b';
    expect(appLinkLocation('cardkeep:///contact/$id'), '/contact/$id');
    expect(appLinkLocation('cardkeep:///contact/${id.toUpperCase()}'), '/contact/$id');
    expect(appLinkLocation('cardkeep:///contact/$id/edit'), isNull, reason: 'never straight into editing');
    expect(appLinkLocation('cardkeep:///contact/new'), isNull);
    expect(appLinkLocation('cardkeep:///contact/../settings'), isNull);
  });

  test('anything else is ignored rather than routed', () {
    expect(appLinkLocation('cardkeep:///scan?mode=nonsense'), '/scan?mode=single');
    expect(appLinkLocation('cardkeep:///scan?mode=batch&pick=1'), '/scan?mode=batch', reason: 'pick is single only');
    expect(appLinkLocation('cardkeep:///contact/abc'), isNull);
    expect(appLinkLocation('cardkeep:///settings/lock'), isNull);
    expect(appLinkLocation('https://example.com/scan'), isNull);
    expect(appLinkLocation('file:///private/var/mobile/a.vcf'), isNull);
    expect(appLinkLocation('not a link'), isNull);
  });
}
