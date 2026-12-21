import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../router/router_reader.dart';
import '../backup_store.dart';
import '../router_toolbox.dart';

/// Saves the router's settings to this phone, and puts them back.
class BackupScreen extends StatefulWidget {
  const BackupScreen({
    super.key,
    required this.toolbox,
    required this.store,
    required this.routerId,
    required this.routerName,
    required this.onRestarting,
    this.onActivity,
  });
  final RouterToolbox toolbox;
  final BackupStore store;
  final String routerId, routerName;

  /// The router is restarting with restored settings; the app should wait and reconnect.
  final VoidCallback onRestarting;
  final void Function(String title, String result)? onActivity;

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

enum _Step { idle, backingUp, uploading, checking, review, restoring, restarting }

class _BackupScreenState extends State<BackupScreen> {
  List<SavedBackup>? saved;
  _Step step = _Step.idle;
  String? error;
  String? done;
  List<String>? archiveFiles;
  String? archiveLabel;

  bool get busy => step != _Step.idle && step != _Step.review;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final list = await widget.store.list(widget.routerId);
      if (mounted) setState(() => saved = list);
    } catch (_) {
      if (mounted) setState(() => saved = const []);
    }
  }

  String _explain(Object e) => switch (e) {
        FeatureNotPermitted() => "The router's access rules do not allow this. Signing in as root, or installing the "
            "app's router permission file (docs/router), allows it.",
        FeatureUnreachable() => "Can't reach the router. Check that this phone is on its Wi-Fi or VPN.",
        FeatureNotInstalled() => 'This router does not offer backups through its web server (cgi-io is missing).',
        FormatException(:final message) => message,
        _ => 'Something went wrong (${e.runtimeType}).',
      };

  Future<SavedBackup?> _backUp({bool quiet = false}) async {
    if (!quiet) {
      setState(() {
        step = _Step.backingUp;
        error = null;
        done = null;
      });
    }
    try {
      final bytes = await widget.toolbox.downloadBackup();
      final b = await widget.store.save(widget.routerId, widget.routerName, bytes);
      await _reload();
      if (!quiet && mounted) {
        setState(() => done = 'Backup saved on this phone.');
        widget.onActivity?.call('Backed up router settings', 'Saved on this phone');
      }
      return b;
    } catch (e) {
      if (!quiet && mounted) setState(() => error = _explain(e));
      if (quiet) rethrow;
      return null;
    } finally {
      if (!quiet && mounted) setState(() => step = _Step.idle);
    }
  }

  Future<void> _share(SavedBackup b) async {
    final ok = await confirmDialog(context,
        title: 'Share this backup?',
        message: 'It holds your Wi-Fi passwords and the router\'s private keys. Only send it somewhere you trust, '
            'such as your own cloud drive.',
        confirm: 'Share');
    if (!ok) return;
    try {
      await SharePlus.instance.share(ShareParams(files: [XFile(b.file.path, mimeType: 'application/gzip')], title: 'Router backup'));
    } on PlatformException {
      if (mounted) setState(() => error = "Couldn't open sharing for this file.");
    }
  }

  Future<void> _delete(SavedBackup b) async {
    final ok = await confirmDialog(context, title: 'Delete this backup?', message: _when(b.taken), confirm: 'Delete', destructive: true);
    if (!ok) return;
    await widget.store.delete(b);
    await _reload();
  }

  Future<void> _pickFile() async {
    try {
      final files = await FilePicker.pickFiles(dialogTitle: 'Choose a router backup');
      if (files.isEmpty) return;
      final bytes = await files.first.xFile.readAsBytes();
      await _check(bytes, files.first.name);
    } on PlatformException {
      setState(() => error = "Couldn't open the file.");
    }
  }

  /// Sends the archive to the router and lets the router's own tar list it.
  Future<void> _check(List<int> bytes, String label) async {
    setState(() {
      step = _Step.uploading;
      error = null;
      done = null;
      archiveFiles = null;
    });
    try {
      await widget.toolbox.uploadBackup(bytes);
      if (mounted) setState(() => step = _Step.checking);
      final files = await widget.toolbox.listUploadedBackup();
      if (!files.any((f) => f.contains('etc/config/'))) {
        await widget.toolbox.discardUpload();
        throw const FormatException('This archive has no router settings in it.');
      }
      if (mounted) {
        setState(() {
          archiveFiles = files;
          archiveLabel = label;
          step = _Step.review;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = _explain(e);
          step = _Step.idle;
        });
      }
    }
  }

  Future<void> _cancelRestore() async {
    await widget.toolbox.discardUpload();
    if (mounted) {
      setState(() {
        archiveFiles = null;
        step = _Step.idle;
      });
    }
  }

  Future<void> _restore() async {
    final typed = await _typeToConfirm();
    if (typed != true) return;
    setState(() {
      step = _Step.restoring;
      error = null;
    });
    try {
      // A copy of what is on the router now, in case the restored settings are not what you wanted.
      try {
        await _backUp(quiet: true);
      } catch (_) {
        // The restore can still go ahead; the owner was told a copy would be attempted.
      }
      await widget.toolbox.applyUploadedBackup();
      widget.onActivity?.call('Restored router settings', 'From $archiveLabel; router restarting');
      if (mounted) setState(() => step = _Step.restarting);
      await widget.toolbox.reboot();
      if (mounted) widget.onRestarting();
    } catch (e) {
      if (mounted) {
        setState(() {
          error = _explain(e);
          step = _Step.review;
        });
      }
    }
  }

  Future<bool?> _typeToConfirm() {
    final input = TextEditingController();
    return showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setDialog) {
        final ok = input.text.trim().toUpperCase() == 'RESTORE';
        final c = SfTheme.of(context);
        return AlertDialog(
          title: const Text('Restore and restart?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(
                'The router\'s current settings are replaced with this backup, then it restarts. The internet and '
                'Wi-Fi are off for about 2 minutes. If the backup has a different Wi-Fi name or password, reconnect '
                'this phone to it afterwards. The app first saves a copy of the current settings.',
                style: SfText.sub.copyWith(color: c.muted)),
            const SizedBox(height: 12),
            TextField(
              controller: input,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              onChanged: (_) => setDialog(() {}),
              decoration: const InputDecoration(labelText: 'Type RESTORE to continue', border: OutlineInputBorder()),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(
                onPressed: ok ? () => Navigator.pop(context, true) : null,
                child: Text('Restore', style: TextStyle(color: ok ? c.bad : c.muted))),
          ],
        );
      }),
    ).whenComplete(input.dispose);
  }

  static String _when(DateTime t) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.day} ${months[t.month - 1]} ${t.year}, ${two(t.hour)}:${two(t.minute)}';
  }

  static String _size(int b) => b < 1000 * 1000 ? '${(b / 1000).toStringAsFixed(0)} KB' : '${(b / 1e6).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final list = saved;
    return ColoredBox(
      color: c.bg,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 28), children: [
        PageHero(
          icon: SfIcons.archive,
          hue: SfHue.blue,
          title: 'Backup and restore',
          kicker: 'Router',
          summary: 'Keep a copy of all your router settings on this phone: Wi-Fi, parental rules, fixed addresses '
              'and the rest. Take one before big changes, and put it back if something goes wrong.',
        ),
        const SizedBox(height: 12),
        if (step == _Step.restarting)
          SfCard(spacing: 10, children: [
            Text('Router restarting', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
            Text('The restored settings are in place. The router comes back in about 2 minutes, and the app '
                'reconnects by itself.', style: SfText.sub.copyWith(color: c.muted)),
            const LinearProgressIndicator(),
          ])
        else if (step == _Step.review || step == _Step.restoring)
          _ReviewCard(
            files: archiveFiles ?? const [],
            label: archiveLabel ?? 'backup',
            busy: step == _Step.restoring,
            onRestore: _restore,
            onCancel: _cancelRestore,
          )
        else
          SfCard(spacing: 10, children: [
            Text('Back up now', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
            Text('Takes a few seconds. Nothing on the router changes.', style: SfText.sub.copyWith(color: c.muted)),
            PrimaryButton(step == _Step.backingUp ? 'Saving...' : 'Back up settings', enabled: !busy, onPressed: () => _backUp()),
            GhostButton(
                switch (step) {
                  _Step.uploading => 'Sending to the router...',
                  _Step.checking => 'Checking the archive...',
                  _ => 'Restore from a file',
                },
                enabled: !busy,
                onPressed: _pickFile),
          ]),
        if (error != null) ...[
          const SizedBox(height: 10),
          SfCard(children: [Text(error!, style: SfText.sub.copyWith(color: c.bad))]),
        ],
        if (done != null) ...[
          const SizedBox(height: 10),
          SfCard(children: [Text(done!, style: SfText.sub.copyWith(color: c.accent))]),
        ],
        const SizedBox(height: 16),
        SectionBar('Saved on this phone', SfHue.blue),
        const SizedBox(height: 8),
        if (list == null)
          const Padding(padding: EdgeInsets.all(16), child: LoadingView('Loading...'))
        else if (list.isEmpty)
          const Note('No backups yet. The newest 10 are kept for each router.')
        else
          SfList(children: [
            for (final (i, b) in list.indexed)
              SfListRow(
                title: _when(b.taken),
                subtitle: '${_size(b.size)}${i == 0 ? ' · newest' : ''}',
                icon: SfIcons.archive,
                hue: SfHue.blue,
                trailing: OverflowMenu(actions: [
                  TopBarAction('Restore this backup', () async {
                    try {
                      await _check(await b.file.readAsBytes(), _when(b.taken));
                    } catch (e) {
                      if (mounted) setState(() => error = _explain(e));
                    }
                  }),
                  TopBarAction('Share', () => _share(b)),
                  TopBarAction('Delete', () => _delete(b), destructive: true),
                ]),
              ),
          ]),
        const SizedBox(height: 12),
        const Note('A backup holds your Wi-Fi passwords and the router\'s private keys. It stays in the app\'s '
            'private storage and only leaves the phone if you share it.'),
      ]),
    );
  }
}

class _ReviewCard extends StatelessWidget {
  const _ReviewCard({required this.files, required this.label, required this.busy, required this.onRestore, required this.onCancel});
  final List<String> files;
  final String label;
  final bool busy;
  final VoidCallback onRestore, onCancel;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final groups = summariseBackup(files);
    return SfCard(spacing: 10, children: [
      Row(children: [
        Expanded(child: Text('Ready to restore', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink))),
        const Pill('Checked', tone: PillTone.ok),
      ]),
      Text('The router read "$label" and found ${files.where((f) => !f.endsWith('/')).length} files:',
          style: SfText.sub.copyWith(color: c.muted)),
      SfList(children: [
        for (final (name, n) in groups)
          SfListRow(title: name, trailing: Text('$n', style: SfText.mono.copyWith(color: c.muted))),
      ]),
      PrimaryButton(busy ? 'Restoring...' : 'Restore and restart', enabled: !busy, onPressed: onRestore),
      GhostButton('Cancel', enabled: !busy, onPressed: onCancel),
    ]);
  }
}
