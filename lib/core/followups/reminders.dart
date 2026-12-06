import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:timezone/timezone.dart' as tz;

import 'followups_repository.dart';

/// Follow-up notifications (S11.4-S11.9). Local only: nothing leaves the phone.
/// One notification per open follow-up, on its day at the reminder time chosen in
/// Settings (08:00 unless changed). Inexact delivery
/// (allowed while idle), so no exact-alarm permission is needed; a reminder
/// can arrive a few minutes late. The plugin's boot receiver re-schedules after
/// a reboot, and [sync] re-schedules everything on every app start.
///
/// iPhone: the same reminders through iOS notifications. iOS keeps at most 64
/// scheduled, so only the [iosLimit] soonest are set; the rest follow as the app
/// re-schedules on each start and change. On a locked iPhone the name shows
/// only if the user allows previews when locked (iOS hides them by default).
class Reminders {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static bool _asked = false;

  /// Called with the person id when a reminder is tapped.
  static void Function(String personId)? onOpen;

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get _ios => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get _supported => _android || _ios;

  /// iOS keeps 64 scheduled notifications per app; a few spare.
  static const iosLimit = 60;

  static Future<void> init() async {
    if (_ready || !_supported) return;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        // Asked later, when the first follow-up is set (requestPermission), not at launch.
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: (r) {
        final id = r.payload;
        if (id != null && id.isNotEmpty) onOpen?.call(id);
      },
    );
    _ready = true;
  }

  /// The person whose reminder launched the app, if any (S11.9).
  static Future<String?> launchPerson() async {
    if (!_supported) return null;
    await init();
    final d = await _plugin.getNotificationAppLaunchDetails();
    if (d?.didNotificationLaunchApp ?? false) return d!.notificationResponse?.payload;
    return null;
  }

  /// Android 13+ and iPhone ask once (S11.7); returns whether reminders can show.
  static Future<bool> requestPermission() async {
    if (!_supported) return false;
    await init();
    if (_ios) {
      final i = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
      return await i?.requestPermissions(alert: true, sound: true) ?? false;
    }
    final a = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    return await a?.requestNotificationsPermission() ?? false;
  }

  /// Stable across launches and Dart versions (String.hashCode is not): FNV-1a
  /// over the uuid (audit MOB-REL-0007).
  static int idFor(String personId) {
    var h = 0x811c9dc5;
    for (final c in personId.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h & 0x3fffffff;
  }

  /// When each open follow-up should remind: at its time if that is still ahead;
  /// one due earlier today that has not been caught up yet ([caughtUp] holds
  /// "personId|date") a minute from now, so setting a follow-up for today still
  /// gives a reminder (phone test F31). Older ones stay in the Follow-ups list only.
  @visibleForTesting
  static List<(FollowupItem, DateTime)> plan(
    List<FollowupItem> open,
    DateTime now,
    Set<String> caughtUp, {
    int minutes = defaultReminderMinutes,
  }) => [
    for (final f in open)
      if (remindAt(f.due, minutes).isAfter(now))
        (f, remindAt(f.due, minutes))
      else if (_sameDay(f.due, now) && !caughtUp.contains(_key(f, now)))
        (f, now.add(const Duration(minutes: 1))),
  ];

  /// The [limit] reminders due first (iOS schedules at most 64).
  @visibleForTesting
  static List<(FollowupItem, DateTime)> soonest(List<(FollowupItem, DateTime)> planned, int limit) =>
      ([...planned]..sort((a, b) => a.$2.compareTo(b.$2))).take(limit).toList();

  /// 08:00, in minutes after midnight.
  static const defaultReminderMinutes = 8 * 60;

  /// The moment a follow-up due on [due]'s day reminds: [minutes] after midnight.
  static DateTime remindAt(DateTime due, int minutes) {
    final d = due.toLocal();
    return DateTime(d.year, d.month, d.day, minutes ~/ 60, minutes % 60);
  }

  static bool _sameDay(DateTime a, DateTime b) {
    final x = a.toLocal(), y = b.toLocal();
    return x.year == y.year && x.month == y.month && x.day == y.day;
  }

  static String _key(FollowupItem f, DateTime day) {
    final d = day.toLocal();
    return '${f.personId}|${d.year}-${d.month}-${d.day}';
  }

  /// Same-day catch-ups already given, so reopening the app does not repeat them.
  static Future<File> _caughtUpFile() async =>
      File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}reminders_caught_up.txt');

  /// Replaces every scheduled reminder with [open].
  static Future<void> sync(List<FollowupItem> open, {DateTime? now, int minutes = defaultReminderMinutes}) async {
    if (!_supported) return;
    await init();
    final t = now ?? DateTime.now();
    // Asked as soon as any follow-up is set, today's included (phone test F31).
    if (open.isNotEmpty && !_asked) {
      _asked = true;
      await requestPermission();
    }
    final file = await _caughtUpFile();
    final today = '|${t.year}-${t.month}-${t.day}';
    final caughtUp = {
      for (final l in file.existsSync() ? await file.readAsLines() : const <String>[])
        if (l.endsWith(today)) l,
    };
    final all = plan(open, t, caughtUp, minutes: minutes);
    final planned = _ios ? soonest(all, iosLimit) : all;
    final added = [
      for (final (f, _) in planned)
        if (!remindAt(f.due, minutes).isAfter(t)) _key(f, t),
    ];
    if (added.isNotEmpty) await file.writeAsString([...caughtUp, ...added].join('\n'));
    // Cancel only scheduled reminders no longer wanted; cancelAll also cleared
    // today's reminder already showing (audit MOB-REL-0007).
    // A catch-up scheduled on an earlier open this minute is still wanted.
    final wanted = {
      for (final (f, _) in planned) idFor(f.personId),
      for (final f in open)
        if (caughtUp.contains(_key(f, t))) idFor(f.personId),
    };
    for (final p in await _plugin.pendingNotificationRequests()) {
      if (!wanted.contains(p.id)) await _plugin.cancel(id: p.id);
    }
    for (final (f, at) in planned) {
      await _plugin.zonedSchedule(
        id: idFor(f.personId),
        title: 'Follow up with ${f.name.isEmpty ? 'a contact' : f.name}',
        body: [if (f.company != null) f.company!, if (f.eventName != null) 'met at ${f.eventName}'].join(' · '),
        scheduledDate: tz.TZDateTime.from(at, tz.UTC), // an exact instant; the UTC label only carries it
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'followups',
            'Follow-up reminders',
            channelDescription: 'On the day you planned to follow up with someone',
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            // On the lock screen only "CardKeep" shows, not who or where (MOB-SEC-0002).
            visibility: NotificationVisibility.private,
          ),
          iOS: DarwinNotificationDetails(threadIdentifier: 'followups', interruptionLevel: InterruptionLevel.active),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: f.personId,
      );
    }
  }
}
