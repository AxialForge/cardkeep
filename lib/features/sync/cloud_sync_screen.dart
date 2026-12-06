import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../../core/sync/cloud/cloud_backends.dart';
import '../../core/sync/cloud/google_drive.dart';
import 'cloud_sync.dart';
import 'sync_providers.dart';

/// Settings > Cloud sync (roadmap S18): iCloud Drive, iCloud fast sync
/// (CloudKit), Google Drive, or a cloud folder on a PC, each off until turned
/// on, with optional encryption.
class CloudSyncScreen extends ConsumerWidget {
  const CloudSyncScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(cloudSettingsProvider).value ?? const CloudSettings();
    final state = ref.watch(cloudSyncProvider);
    final ctl = ref.read(cloudSyncProvider.notifier);
    final conflicts = ref.watch(openConflictsProvider).value ?? 0;
    final transports = CloudTransport.forThisDevice();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cloud sync'),
        actions: [
          if (settings.on.isNotEmpty)
            state.running
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                  )
                : IconButton(tooltip: 'Sync now', icon: const Icon(Icons.sync), onPressed: ctl.syncNow),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          Panel(
            child: Text(
              'Keeps your contacts and card photos the same on your own devices through your own cloud account. '
              'Everything here is off until you turn it on. CardKeep has no server and no account of its own.',
              style: AppText.body,
            ),
          ),
          if (conflicts > 0)
            Panel(
              padding: EdgeInsets.zero,
              child: ListTile(
                leading: Icon(Icons.call_split, color: Tokens.brass),
                title: Text(
                  '$conflicts field${conflicts == 1 ? '' : 's'} changed on both devices',
                  style: AppText.bodyStrong,
                ),
                subtitle: Text('You choose which to keep.', style: AppText.secondary),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/sync/conflicts'),
              ),
            ),
          const Padding(padding: EdgeInsets.fromLTRB(20, 14, 20, 6), child: Overline('Sync through')),
          for (final t in transports) _TransportPanel(t: t, settings: settings, status: state.status[t]),
          if (transports.isEmpty)
            Panel(child: Text('Cloud sync is not available on this device yet.', style: AppText.secondary)),
          const Padding(padding: EdgeInsets.fromLTRB(20, 18, 20, 6), child: Overline('Encryption')),
          _EncryptionPanel(settings: settings),
          const Padding(padding: EdgeInsets.fromLTRB(20, 18, 20, 6), child: Overline('This device')),
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                const _DeviceNameTile(),
                const Divider(indent: 16, endIndent: 16),
                SwitchListTile(
                  value: settings.backupCopy,
                  activeThumbColor: Tokens.brass,
                  onChanged: ctl.setBackupCopy,
                  title: Text('Keep a copy of each backup in the cloud', style: AppText.body),
                  subtitle: Text(_backupWhere(settings), style: AppText.secondary),
                ),
              ],
            ),
          ),
          const Padding(padding: EdgeInsets.fromLTRB(20, 18, 20, 6), child: Overline('What happens to your data')),
          Panel(
            child: Text(
              'Changes travel as small files in your own iCloud or Google Drive, and card photos as images. Apple or '
              'Google store them like any of your files; with encryption on they only ever see scrambled data. Each '
              'device keeps its own full copy, so a device that is offline catches up the next time CardKeep is open. '
              'Turning an option off here takes this device out; the others keep their contacts.',
              style: AppText.secondary,
            ),
          ),
        ],
      ),
    );
  }

  static String _backupWhere(CloudSettings s) {
    if (Platform.isIOS || Platform.isMacOS) {
      return 'Each backup CardKeep makes also goes to iCloud Drive › CardKeep › Backups'
          '${s.googleSignedIn ? ' and Google Drive › CardKeep Backups' : ''}.';
    }
    if (s.folderPath != null) return 'Each backup also goes to a "CardKeep Backups" folder beside your sync folder.';
    if (s.googleSignedIn) return 'Each backup also goes to Google Drive › CardKeep Backups.';
    return 'Turn on a sync option above first, so CardKeep knows where to put them.';
  }
}

String _when(DateTime? t) {
  if (t == null) return 'Not synced yet';
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 60) return 'Synced just now';
  if (d.inMinutes < 60) return 'Synced ${d.inMinutes} min ago';
  return 'Synced ${DateFormat.MMMd().add_jm().format(t)}';
}

class _TransportPanel extends ConsumerWidget {
  final CloudTransport t;
  final CloudSettings settings;
  final TransportStatus? status;
  const _TransportPanel({required this.t, required this.settings, required this.status});

  String get _about => switch (t) {
    CloudTransport.icloud =>
      'Change files in iCloud Drive › CardKeep. A Windows PC with Apple\'s iCloud for Windows sees the same folder.',
    CloudTransport.cloudkit =>
      'Quicker, through Apple\'s iCloud database. iPhone and Mac only; can run alongside the iCloud Drive folder.',
    CloudTransport.gdrive =>
      GoogleConfig.configuredFor(Platform.isIOS ? 'ios' : 'android')
          ? 'Change files in Google Drive › CardKeep Sync, after you sign in with Google. CardKeep can only see '
                'the files it made.'
          : 'Not set up in this build yet: it needs CardKeep\'s Google Cloud project. Wi-Fi sync and "Save to…" '
                'work meanwhile.',
    CloudTransport.folder =>
      'A folder that Google Drive for desktop or iCloud for Windows keeps in step. Pick the same cloud as your phone.',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctl = ref.read(cloudSyncProvider.notifier);
    final on = settings.on.contains(t);
    final googleReady = GoogleConfig.configuredFor(Platform.isIOS ? 'ios' : 'android');
    final usable = t != CloudTransport.gdrive || googleReady;
    final s = status;
    return Panel(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            value: on,
            activeThumbColor: Tokens.brass,
            onChanged: !usable
                ? null
                : (v) async {
                    if (v && t == CloudTransport.folder && settings.folderPath == null) {
                      await _pickFolder(context, ctl);
                      return;
                    }
                    if (v && t == CloudTransport.gdrive && !settings.googleSignedIn) {
                      try {
                        await ctl.googleSignIn();
                      } catch (e) {
                        if (context.mounted) showMessage(context, '$e');
                        return;
                      }
                    }
                    if (!v && (!context.mounted || !await _confirmOff(context))) return;
                    await ctl.setOn(t, v);
                  },
            title: Text(t.title, style: AppText.bodyStrong),
            subtitle: Text(_about, style: AppText.secondary),
          ),
          if (t == CloudTransport.folder && settings.folderPath != null)
            ListTile(
              dense: true,
              leading: const Icon(Icons.folder_outlined),
              title: Text(settings.folderPath!, style: AppText.secondary),
              trailing: TextButton(onPressed: () => _pickFolder(context, ctl), child: const Text('Change')),
            ),
          if (on && s != null) ...[
            const Divider(indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: _StatusLine(t: t, s: s),
            ),
          ],
          if (on)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Wrap(
                spacing: 4,
                children: [
                  if (t == CloudTransport.gdrive && settings.googleSignedIn)
                    TextButton(onPressed: ctl.googleSignOut, child: const Text('Sign out of Google')),
                  TextButton(
                    onPressed: () => _remove(context, ctl),
                    child: Text('Remove CardKeep\'s files from ${t == CloudTransport.folder ? 'the folder' : 'the cloud'}'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<bool> _confirmOff(BuildContext context) => confirm(
    context,
    title: 'Turn off ${t.title}?',
    message:
        'This device stops syncing this way and takes its own change files out. Your contacts stay on every device.',
    action: 'Turn off',
  );

  Future<void> _remove(BuildContext context, CloudSyncController ctl) async {
    final ok = await confirm(
      context,
      title: 'Remove CardKeep\'s files?',
      message:
          'Deletes the change files and card photos CardKeep keeps in ${t.title} for all your devices, and turns it off '
          'here. Every device keeps its own contacts. Another device that still has it on starts again from scratch.',
      action: 'Remove',
      destructive: true,
    );
    if (!ok) return;
    try {
      await ctl.removeFromCloud(t);
      if (context.mounted) showMessage(context, 'Removed');
    } catch (e) {
      if (context.mounted) showMessage(context, 'Could not reach ${t.title}: $e');
    }
  }

  Future<void> _pickFolder(BuildContext context, CloudSyncController ctl) async {
    final found = DesktopCloudFolders.find();
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Sync folder'),
        children: [
          for (final f in found)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, f.path),
              child: ListTile(title: Text(f.name), subtitle: Text(f.path), leading: const Icon(Icons.cloud_outlined)),
            ),
          if (found.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                'No Google Drive or iCloud folder found on this PC. Install Google Drive for desktop or iCloud for '
                'Windows, or choose any folder a cloud app keeps in step.',
                style: AppText.secondary,
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, ''),
            child: const ListTile(leading: Icon(Icons.folder_open), title: Text('Choose another folder…')),
          ),
        ],
      ),
    );
    if (choice == null) return;
    final path = choice.isNotEmpty ? choice : await FilePicker.getDirectoryPath(dialogTitle: 'CardKeep sync folder');
    if (path == null || path.isEmpty) return;
    await ctl.setFolder(path);
  }
}

class _StatusLine extends ConsumerWidget {
  final CloudTransport t;
  final TransportStatus s;
  const _StatusLine({required this.t, required this.s});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (s.running) {
      return Row(
        children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Text(s.progress ?? 'Syncing…', style: AppText.secondary),
        ],
      );
    }
    if (s.locked != null) {
      return Row(
        children: [
          Icon(Icons.lock_outline, color: Tokens.brass, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text('Another device encrypted this. Enter the sync passphrase.', style: AppText.secondary),
          ),
          TextButton(onPressed: () => _unlock(context, ref), child: const Text('Enter')),
        ],
      );
    }
    if (s.error != null) {
      return Row(
        children: [
          Icon(Icons.cloud_off_outlined, color: Tokens.ink2, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(s.error!, style: AppText.secondary)),
        ],
      );
    }
    final parts = [
      _when(s.last),
      if (s.devices == 0) 'no other device yet' else '${s.devices} other device${s.devices == 1 ? '' : 's'}',
      if (s.waiting > 0) 'waiting for ${s.waiting == 1 ? 'one device' : '${s.waiting} devices'} to pick up changes',
    ];
    return Row(
      children: [
        Icon(Icons.cloud_done_outlined, color: Tokens.brass, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Text(parts.join(' · '), style: AppText.secondary)),
      ],
    );
  }

  Future<void> _unlock(BuildContext context, WidgetRef ref) async {
    final pass = await _askPassphrase(context, title: 'Sync passphrase', confirmTwice: false);
    if (pass == null) return;
    final ok = await ref.read(cloudSyncProvider.notifier).unlock(t, pass);
    if (!context.mounted) return;
    showMessage(context, ok ? 'Unlocked. Syncing…' : 'That passphrase does not open this folder.');
    if (ok) await KeychainPassphrase.save(pass);
  }
}

class _EncryptionPanel extends ConsumerWidget {
  final CloudSettings settings;
  const _EncryptionPanel({required this.settings});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctl = ref.read(cloudSyncProvider.notifier);
    final apple = Platform.isIOS || Platform.isMacOS;
    return Panel(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          SwitchListTile(
            value: settings.encrypt,
            activeThumbColor: Tokens.brass,
            onChanged: (v) => v ? _turnOn(context, ref) : _turnOff(context, ctl),
            title: Text('Encrypt synced files', style: AppText.body),
            subtitle: Text(
              'Files are locked on this device with a sync passphrase before they go up (AES-256). Every device asks '
              'for the passphrase once. Lose it and the cloud copy cannot be opened; each device still keeps its '
              'contacts.',
              style: AppText.secondary,
            ),
          ),
          if (settings.encrypt && settings.passphrase != null) ...[
            const Divider(indent: 16, endIndent: 16),
            if (apple)
              ListTile(
                leading: const Icon(Icons.key_outlined),
                title: Text('Saved in iCloud Keychain', style: AppText.body),
                subtitle: Text(
                  'Your other Apple devices find it there by themselves when you sign in with the same Apple Account.',
                  style: AppText.secondary,
                ),
                trailing: TextButton(
                  onPressed: () async {
                    final ok = await KeychainPassphrase.save(settings.passphrase!);
                    if (context.mounted) showMessage(context, ok ? 'Saved in iCloud Keychain' : 'Could not save it');
                  },
                  child: const Text('Save again'),
                ),
              ),
            ListTile(
              leading: const Icon(Icons.ios_share),
              title: Text('Keep a copy of the passphrase', style: AppText.body),
              subtitle: Text(
                apple
                    ? 'Share it to Notes (lock the note) or copy it into the Passwords app. A plain note is not '
                          'encrypted.'
                    : 'Share it to your password manager. A plain note or email is not a safe place for it.',
                style: AppText.secondary,
              ),
              onTap: () => _share(context, settings.passphrase!),
            ),
            ListTile(
              leading: const Icon(Icons.visibility_outlined),
              title: Text('Show the passphrase', style: AppText.body),
              onTap: () => _show(context, settings.passphrase!),
            ),
            ListTile(
              leading: const Icon(Icons.password),
              title: Text('Change the passphrase', style: AppText.body),
              onTap: () => _turnOn(context, ref, changing: true),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _turnOn(BuildContext context, WidgetRef ref, {bool changing = false}) async {
    final ok = await confirm(
      context,
      title: changing ? 'Change the passphrase?' : 'Encrypt synced files?',
      message:
          'CardKeep empties its cloud folders and sends everything again, encrypted. Your other devices then ask for '
          'the new passphrase once.',
      action: 'Continue',
    );
    if (!ok || !context.mounted) return;
    final pass = await _askPassphrase(context, title: 'New sync passphrase', confirmTwice: true);
    if (pass == null) return;
    await ref.read(cloudSyncProvider.notifier).setEncryption(on: true, passphrase: pass);
    final saved = await KeychainPassphrase.save(pass);
    if (!context.mounted) return;
    showMessage(
      context,
      saved ? 'Encrypted. The passphrase is saved in iCloud Keychain.' : 'Encrypted. Keep a copy of the passphrase.',
    );
    await _share(context, pass);
  }

  Future<void> _turnOff(BuildContext context, CloudSyncController ctl) async {
    final ok = await confirm(
      context,
      title: 'Stop encrypting?',
      message: 'CardKeep empties its cloud folders and sends everything again without encryption.',
      action: 'Stop encrypting',
      destructive: true,
    );
    if (!ok) return;
    await ctl.setEncryption(on: false);
    await KeychainPassphrase.delete();
  }

  Future<void> _share(BuildContext context, String pass) async {
    final box = context.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        text: 'CardKeep sync passphrase: $pass',
        subject: 'CardKeep sync passphrase',
        sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }

  Future<void> _show(BuildContext context, String pass) => showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Sync passphrase'),
      content: SelectableText(pass, style: AppText.heading),
      actions: [
        TextButton(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: pass));
            Navigator.pop(c);
          },
          child: const Text('Copy'),
        ),
        FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
      ],
    ),
  );
}

/// A passphrase easy to type on a phone: five words from a short list, plus a number.
String suggestPassphrase([Random? random]) {
  const words = [
    'amber', 'anchor', 'apple', 'arrow', 'basil', 'beacon', 'birch', 'bison', 'bridge', 'cactus', 'canyon', 'cedar',
    'cobalt', 'comet', 'copper', 'coral', 'delta', 'ember', 'falcon', 'fern', 'fjord', 'flint', 'garnet', 'glacier',
    'harbor', 'hazel', 'heron', 'indigo', 'island', 'jasper', 'juniper', 'kayak', 'kestrel', 'lagoon', 'lantern',
    'lemon', 'linen', 'maple', 'marble', 'meadow', 'meteor', 'mint', 'nectar', 'nickel', 'oasis', 'olive', 'orbit',
    'otter', 'pebble', 'pepper', 'pine', 'plum', 'prairie', 'quartz', 'quill', 'raven', 'reef', 'river', 'saffron',
    'sage', 'sierra', 'silver', 'sparrow', 'spruce', 'summit', 'tango', 'thistle', 'tide', 'timber', 'topaz',
    'tulip', 'tundra', 'velvet', 'violet', 'walnut', 'willow', 'zephyr', 'zinc',
  ];
  final r = random ?? Random.secure();
  return [for (var i = 0; i < 5; i++) words[r.nextInt(words.length)], '${r.nextInt(90) + 10}'].join('-');
}

Future<String?> _askPassphrase(BuildContext context, {required String title, required bool confirmTwice}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _PassphraseDialog(title: title, confirmTwice: confirmTwice),
    );

class _PassphraseDialog extends StatefulWidget {
  final String title;
  final bool confirmTwice;
  const _PassphraseDialog({required this.title, required this.confirmTwice});

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final _a = TextEditingController();
  final _b = TextEditingController();
  bool _hide = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.confirmTwice) {
      _a.text = suggestPassphrase();
      _b.text = _a.text;
      _hide = false;
    }
  }

  @override
  void dispose() {
    _a.dispose();
    _b.dispose();
    super.dispose();
  }

  void _ok() {
    final a = _a.text.trim();
    if (widget.confirmTwice) {
      if (a.length < 12) return setState(() => _error = 'Use at least 12 characters.');
      if (a != _b.text.trim()) return setState(() => _error = 'The two do not match.');
    }
    if (a.isEmpty) return;
    Navigator.pop(context, a);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.confirmTwice)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'A suggestion is filled in; type your own if you like. You will need it on each device.',
              style: AppText.secondary,
            ),
          ),
        TextField(
          controller: _a,
          autofocus: !widget.confirmTwice,
          obscureText: _hide,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'Passphrase',
            suffixIcon: IconButton(
              icon: Icon(_hide ? Icons.visibility : Icons.visibility_off),
              onPressed: () => setState(() => _hide = !_hide),
            ),
          ),
          onSubmitted: (_) => widget.confirmTwice ? null : _ok(),
        ),
        if (widget.confirmTwice)
          TextField(
            controller: _b,
            obscureText: _hide,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'Again'),
            onSubmitted: (_) => _ok(),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!, style: AppText.secondary.copyWith(color: Tokens.hotFg)),
          ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _ok, child: const Text('OK')),
    ],
  );
}

class _DeviceNameTile extends ConsumerStatefulWidget {
  const _DeviceNameTile();

  @override
  ConsumerState<_DeviceNameTile> createState() => _DeviceNameTileState();
}

class _DeviceNameTileState extends ConsumerState<_DeviceNameTile> {
  String? _name;

  @override
  void initState() {
    super.initState();
    unawaited(
      ref.read(cloudSettingsStoreProvider).get('device_name').then((n) {
        if (mounted) setState(() => _name = n ?? defaultDeviceName);
      }),
    );
  }

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.devices_outlined),
    title: Text('Name on your other devices', style: AppText.body),
    subtitle: Text(_name ?? defaultDeviceName, style: AppText.secondary),
    trailing: const Icon(Icons.edit_outlined),
    onTap: () async {
      final c = TextEditingController(text: _name ?? defaultDeviceName);
      final v = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Device name'),
          content: TextField(controller: c, autofocus: true, onSubmitted: (s) => Navigator.pop(d, s)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Save')),
          ],
        ),
      );
      if (v == null) return;
      await ref.read(cloudSyncProvider.notifier).setDeviceName(v);
      setState(() => _name = v.trim().isEmpty ? defaultDeviceName : v.trim());
    },
  );
}
