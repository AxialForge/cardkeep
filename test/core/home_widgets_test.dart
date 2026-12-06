import 'dart:convert';

import 'package:card_organizer/core/followups/followups_repository.dart';
import 'package:card_organizer/core/platform/home_widgets.dart';
import 'package:flutter_test/flutter_test.dart';

FollowupItem item(String id, String name, DateTime due, {String? company, String? event}) =>
    FollowupItem(personId: id, name: name, first: name.split(' ').first, due: due, company: company, eventName: event);

void main() {
  final open = [
    item('a', 'Dana Whitfield', DateTime(2026, 12, 1, 8), company: 'Northwind Capital', event: 'Web Summit'),
    item('b', 'Marcus Lee', DateTime(2026, 12, 6, 8)),
    item('c', 'Priya Raman', DateTime(2026, 12, 9, 8), company: 'Helios'),
  ];

  test('every date for the counts, names for the rows', () {
    final s = HomeWidgets.followupsSnapshot(open, private: false);
    expect(s['private'], isFalse);
    expect(s['due'], [for (final f in open) f.due.millisecondsSinceEpoch ~/ 1000]);
    final rows = s['rows']! as List;
    expect(rows, hasLength(3));
    expect(rows.first, {
      'id': 'a',
      'name': 'Dana Whitfield',
      'company': 'Northwind Capital',
      'event': 'Web Summit',
      'due': DateTime(2026, 12, 1, 8).millisecondsSinceEpoch ~/ 1000,
    });
    expect((rows[1] as Map).containsKey('company'), isFalse, reason: 'no company: left out, not null');
  });

  test('App lock or Hide in recent apps: counts only, no name, company or id', () {
    final s = HomeWidgets.followupsSnapshot(open, private: true);
    expect(s['private'], isTrue);
    expect(s['rows'], isEmpty);
    expect((s['due']! as List), hasLength(3));
    final json = jsonEncode(s);
    for (final secret in ['Dana', 'Northwind', 'Web Summit', '"a"']) {
      expect(json, isNot(contains(secret)));
    }
  });

  test('a long list: eight rows by name, the earliest', () {
    final many = [for (var i = 0; i < 20; i++) item('p$i', 'Person $i', DateTime(2026, 12, 1 + i, 8))];
    final rows = HomeWidgets.followupsSnapshot(many, private: false)['rows']! as List;
    expect(rows, hasLength(HomeWidgets.maxRows));
    expect((rows.first as Map)['id'], 'p0');
  });
}
