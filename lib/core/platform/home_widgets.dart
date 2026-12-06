import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../followups/followups_repository.dart';

/// What the iPhone widgets show, handed over by the app (iOS only).
///
/// A widget runs in its own process and can't open CardKeep's database, so the
/// app writes a small snapshot into the App Group it shares with the widget
/// extension (`ios/Runner/HomeWidgets.swift`). It stays on the phone. The widget
/// works out "due today" from the dates itself, so the count moves on at
/// midnight without the app running.
class HomeWidgets {
  static const _channel = MethodChannel('cardkeep/widgets');
  static String? _last;

  /// Rows the widget can show by name (the large size shows six).
  static const maxRows = 8;

  /// Dates counted, earliest first: far more than anyone has open.
  static const maxDates = 1000;

  /// The follow-ups snapshot. [open] comes earliest first, as
  /// [FollowupsRepository.watchOpen] gives it. [private] (App lock or Hide in
  /// recent apps is on) leaves every name, company and id out: the widget then
  /// shows counts only, as the Home Screen and Lock Screen are outside the lock.
  static Map<String, Object?> followupsSnapshot(List<FollowupItem> open, {required bool private}) => {
    'v': 1,
    'private': private,
    'due': [for (final f in open.take(maxDates)) _seconds(f.due)],
    'rows': private
        ? const <Object>[]
        : [
            for (final f in open.take(maxRows))
              {
                'id': f.personId,
                'name': f.name,
                'company': ?f.company,
                'event': ?f.eventName,
                'due': _seconds(f.due),
              },
          ],
  };

  /// Sends the snapshot when it changed; the widget reloads straight away.
  static Future<void> publishFollowups(List<FollowupItem> open, {required bool private}) async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    final json = jsonEncode(followupsSnapshot(open, private: private));
    if (json == _last) return;
    _last = json;
    try {
      await _channel.invokeMethod<void>('followups', json);
    } catch (_) {
      _last = null; // try again on the next change
    }
  }

  static int _seconds(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;
}
