import 'dart:io';

/*
 * Router backups kept on this phone, in the app's private storage. A backup holds the router's
 * settings, including Wi-Fi passwords and its private keys, so it never leaves the phone unless
 * you share it yourself.
 */

class SavedBackup {
  const SavedBackup(this.file, this.taken, this.size, this.label);
  final File file;
  final DateTime taken;
  final int size;

  /// The router's name when the backup was taken.
  final String label;
}

class BackupStore {
  BackupStore(this._root, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// The app's private folder (path_provider's support directory in the app).
  final Future<Directory> Function() _root;
  final DateTime Function() _now;

  static const keepPerRouter = 10;

  Future<Directory> _dir(String routerId) async {
    final safe = routerId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final d = Directory('${(await _root()).path}/backups/$safe');
    await d.create(recursive: true);
    return d;
  }

  static String fileName(DateTime t, String label) {
    String two(int n) => n.toString().padLeft(2, '0');
    final name = label.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    final stamp = '${t.year}-${two(t.month)}-${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}';
    return 'backup_${stamp}_${name.isEmpty ? 'router' : name}.tar.gz';
  }

  static final _pattern = RegExp(r'^backup_(\d{4})-(\d{2})-(\d{2})_(\d{2})(\d{2})(\d{2})_(.+)\.tar\.gz$');

  /// Saves an archive and keeps only the newest [keepPerRouter] for this router.
  Future<SavedBackup> save(String routerId, String routerName, List<int> archive) async {
    final dir = await _dir(routerId);
    final now = _now();
    final file = File('${dir.path}/${fileName(now, routerName)}');
    await file.writeAsBytes(archive, flush: true);
    final all = await list(routerId);
    for (final old in all.skip(keepPerRouter)) {
      try {
        await old.file.delete();
      } catch (_) {}
    }
    return SavedBackup(file, now, archive.length, routerName);
  }

  /// Newest first.
  Future<List<SavedBackup>> list(String routerId) async {
    final dir = await _dir(routerId);
    final out = <SavedBackup>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final m = _pattern.firstMatch(e.uri.pathSegments.last);
      if (m == null) continue;
      final g = [for (var i = 1; i <= 6; i++) int.parse(m[i]!)];
      out.add(SavedBackup(e, DateTime(g[0], g[1], g[2], g[3], g[4], g[5]), await e.length(), m[7]!));
    }
    out.sort((a, b) => b.taken.compareTo(a.taken));
    return out;
  }

  Future<void> delete(SavedBackup b) => b.file.delete();
}

/// Groups a tar listing for the restore screen: "Wi-Fi", "Network" and so on, plus other files.
List<(String, int)> summariseBackup(List<String> files) {
  const names = {
    'wireless': 'Wi-Fi',
    'network': 'Network',
    'firewall': 'Firewall and parental rules',
    'dhcp': 'Fixed addresses and DHCP',
    'system': 'Router name and time',
    'dropbear': 'Remote login',
    'uhttpd': 'Web server',
    'adguardhome': 'AdGuard Home',
    'sqm': 'Smart Queue',
    'ddns': 'Dynamic DNS',
    'upnpd': 'UPnP',
  };
  final counts = <String, int>{};
  for (final f in files) {
    if (f.endsWith('/')) continue;
    final path = f.startsWith('./') ? f.substring(2) : f;
    final config = path.startsWith('etc/config/') ? path.substring('etc/config/'.length) : null;
    final label = config != null ? (names[config] ?? 'Other settings') : 'Other files';
    counts[label] = (counts[label] ?? 0) + 1;
  }
  final order = [...names.values, 'Other settings', 'Other files'];
  final out = counts.entries.map((e) => (e.key, e.value)).toList()
    ..sort((a, b) => order.indexOf(a.$1).compareTo(order.indexOf(b.$1)));
  return out;
}
