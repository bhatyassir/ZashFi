import 'dart:convert';

import '../../core/util/json.dart';

/*
 * The router's software, as an app store: parsers for the two package formats, and a short,
 * hand-picked catalogue of add-ons that make sense for a home network.
 *
 * Formats (as LuCI's package manager reads them, luci-app-package-manager package-manager.js):
 * - apk (OpenWrt 25.12 and newer): `apk query --format json` prints a JSON array of objects with
 *   name, version, description, file-size, installed-size, depends, provides, url, license.
 * - opkg: control blocks ("Package: x", "Version: y", indented continuation lines, a blank line
 *   between packages), from /usr/lib/opkg/status (installed) or the feed lists (available).
 */

class PackageInfo {
  const PackageInfo({
    required this.name,
    required this.version,
    this.description = '',
    this.size,
    this.installedSize,
    this.depends = const [],
    this.essential = false,
    this.user = false,
  });
  final String name, version, description;

  /// Download size and size once installed, in bytes, when known.
  final int? size, installedSize;
  final List<String> depends;

  /// opkg marks a few packages essential: removing them breaks the router.
  final bool essential;

  /// Installed on purpose (opkg "user"), rather than pulled in by another package.
  final bool user;
}

class PackageParsers {
  PackageParsers._();

  /// Either format: JSON (apk) when the text starts with "[", else opkg control blocks.
  static Map<String, PackageInfo> parse(String text) {
    final t = text.trimLeft();
    if (t.isEmpty) return const {};
    return t.startsWith('[') ? parseApkJson(t) : parseControl(text);
  }

  static Map<String, PackageInfo> parseApkJson(String text) {
    final Object? root;
    try {
      root = jsonDecode(text);
    } catch (_) {
      return const {};
    }
    final out = <String, PackageInfo>{};
    for (final o in (asArr(root) ?? const []).mapNotNull(asObj)) {
      final name = contentOf(o['name']);
      if (name == null || name.isEmpty) continue;
      out[name] = PackageInfo(
        name: name,
        version: contentOf(o['version']) ?? '',
        description: contentOf(o['description']) ?? '',
        size: asIntOrNull(o['file-size']),
        installedSize: asIntOrNull(o['installed-size']),
        depends: _depends(o['depends']),
      );
    }
    return out;
  }

  static List<String> _depends(Object? v) {
    final list = asArr(v)?.mapNotNull(contentOf) ?? (contentOf(v)?.split(RegExp(r'\s*,\s*')) ?? const <String>[]);
    // "libc", "libubox (>= 2024)", "so:libc.so" -> bare names, without libraries named by file.
    return list
        .map((d) => d.split(RegExp(r'[\s(<>=~]')).first.trim())
        .where((d) => d.isNotEmpty && !d.startsWith('so:'))
        .toList();
  }

  static Map<String, PackageInfo> parseControl(String text) {
    final out = <String, PackageInfo>{};
    var fields = <String, String>{};
    String? lastKey;

    void flush() {
      final name = fields['package'];
      if (name != null && name.isNotEmpty) {
        final status = (fields['status'] ?? '').split(RegExp(r'\s+'));
        // In the status file, a package that was removed keeps a block marked "not-installed".
        final listed = !fields.containsKey('status') || status.contains('installed');
        if (listed) {
          out[name] = PackageInfo(
            name: name,
            version: fields['version'] ?? '',
            description: fields['description'] ?? '',
            size: int.tryParse(fields['size'] ?? ''),
            installedSize: int.tryParse(fields['installed-size'] ?? ''),
            depends: _depends(fields['depends']),
            essential: fields['essential'] == 'yes',
            user: status.contains('user'),
          );
        }
      }
      fields = {};
      lastKey = null;
    }

    for (final line in const LineSplitter().convert(text)) {
      if (line.trim().isEmpty) {
        flush();
        continue;
      }
      if ((line.startsWith(' ') || line.startsWith('\t')) && lastKey != null) {
        fields[lastKey!] = '${fields[lastKey!]}\n${line.trim()}';
        continue;
      }
      final i = line.indexOf(':');
      if (i <= 0) continue;
      lastKey = line.substring(0, i).trim().toLowerCase();
      fields[lastKey!] = line.substring(i + 1).trim();
    }
    flush();
    return out;
  }
}

/// Packages the store never offers to remove: the router needs them to start, to be reached, or
/// to run this app. A user who really means it has LuCI or a terminal.
class ProtectedPackages {
  ProtectedPackages._();

  static const _exact = {
    'base-files', 'busybox', 'dropbear', 'uhttpd', 'uhttpd-mod-ubus', 'rpcd', 'rpcd-mod-file', //
    'rpcd-mod-luci', 'rpcd-mod-iwinfo', 'rpcd-mod-ucode', 'cgi-io', 'firewall', 'firewall4', 'fw4', //
    'dnsmasq', 'dnsmasq-full', 'netifd', 'procd', 'procd-ujail', 'procd-seccomp', 'ubus', 'ubusd', 'ubox', //
    'uci', 'opkg', 'apk', 'apk-mbedtls', 'apk-openssl', 'kernel', 'libc', 'mtd', 'fstools', 'fwtool', //
    'logd', 'urandom-seed', 'urngd', 'odhcpd', 'odhcpd-ipv6only', 'odhcp6c', 'ppp', 'ppp-mod-pppoe', //
    'nftables', 'jshn', 'jsonfilter', 'libubox', 'libuci', 'iwinfo', 'ucode', 'wireless-regdb', //
    'luci', 'luci-light', 'luci-base', 'luci-app-package-manager', 'luci-app-opkg', 'luci-mod-admin-full',
  };
  static const _prefixes = ['kmod-', 'wpad', 'hostapd', 'libc', 'luci-mod-', 'luci-theme-', 'luci-lib-', 'ca-'];

  static bool isProtected(PackageInfo p) =>
      p.essential || _exact.contains(p.name) || _prefixes.any((prefix) => p.name.startsWith(prefix));
}

enum StoreCategory {
  protection('Protection'),
  speed('Speed and quality'),
  remote('Remote access'),
  insight('Insights'),
  home('Home and media'),
  tools('Handy tools');

  const StoreCategory(this.label);
  final String label;
}

/// One hand-picked add-on. [packages] are installed together; the first decides "installed".
class StoreApp {
  const StoreApp({
    required this.id,
    required this.title,
    required this.tagline,
    required this.about,
    required this.category,
    required this.packages,
    this.unlocks,
    this.featured = false,
  });
  final String id, title, tagline, about;
  final StoreCategory category;
  final List<String> packages;

  /// The ZashFi screen this add-on brings to life (a feature id), if any.
  final String? unlocks;
  final bool featured;

  String get primary => packages.first;
}

class StoreCatalogue {
  StoreCatalogue._();

  static const apps = [
    StoreApp(
      id: 'adguardhome',
      title: 'AdGuard Home',
      tagline: 'Block ads and trackers for every device',
      about: 'Filters ads, trackers and harmful sites for the whole home, phones and TVs included, with no app on '
          'each device. ZashFi\'s AdGuard tab shows what it blocks and lets you control it.',
      category: StoreCategory.protection,
      packages: ['adguardhome'],
      featured: true,
    ),
    StoreApp(
      id: 'sqm',
      title: 'Smart Queue',
      tagline: 'Smooth calls and games when the line is busy',
      about: 'Stops one big download from making video calls and games lag (it fixes "bufferbloat"). '
          'Set your line speed once on the Smart Queue screen.',
      category: StoreCategory.speed,
      packages: ['sqm-scripts', 'luci-app-sqm'],
      unlocks: 'qos',
      featured: true,
    ),
    StoreApp(
      id: 'nlbwmon',
      title: 'Usage tracker',
      tagline: 'See how much data each device uses',
      about: 'Counts the data every device downloads and uploads, per day. Shows up in ZashFi under '
          '"Who is using the internet" and "Usage history".',
      category: StoreCategory.insight,
      packages: ['nlbwmon', 'luci-app-nlbwmon'],
      unlocks: 'usage',
      featured: true,
    ),
    StoreApp(
      id: 'tailscale',
      title: 'Tailscale',
      tagline: 'Reach your home network from anywhere',
      about: 'A private, encrypted link between your phone and your home, with no ports opened to the internet. '
          'ZashFi can then manage the router while you are away.',
      category: StoreCategory.remote,
      packages: ['tailscale'],
      unlocks: 'tailscale',
      featured: true,
    ),
    StoreApp(
      id: 'wireguard',
      title: 'WireGuard VPN',
      tagline: 'Your own fast VPN back home',
      about: 'A modern VPN built into the router. Connect your phone or laptop to home from any Wi-Fi.',
      category: StoreCategory.remote,
      packages: ['wireguard-tools', 'luci-proto-wireguard'],
      unlocks: 'vpn',
    ),
    StoreApp(
      id: 'vnstat',
      title: 'Traffic history',
      tagline: 'Internet use by day and month',
      about: 'Keeps a running total of your internet use, so you can see busy days and stay under a data cap.',
      category: StoreCategory.insight,
      packages: ['vnstat2', 'luci-app-vnstat2'],
      unlocks: 'traffic',
    ),
    StoreApp(
      id: 'banip',
      title: 'banIP',
      tagline: 'Shut out known bad addresses',
      about: 'Blocks traffic to and from addresses on public lists of attackers, spammers and malware servers.',
      category: StoreCategory.protection,
      packages: ['banip', 'luci-app-banip'],
      unlocks: 'protection',
    ),
    StoreApp(
      id: 'adblock',
      title: 'Adblock (lightweight)',
      tagline: 'Simple ad blocking without AdGuard',
      about: 'A small ad blocker that works with the router\'s own DNS. Pick this or AdGuard Home, not both.',
      category: StoreCategory.protection,
      packages: ['adblock', 'luci-app-adblock'],
      unlocks: 'protection',
    ),
    StoreApp(
      id: 'ddns',
      title: 'Dynamic DNS',
      tagline: 'A fixed name for your home',
      about: 'Gives your home connection a name that follows your address when your provider changes it.',
      category: StoreCategory.remote,
      packages: ['ddns-scripts', 'luci-app-ddns'],
      unlocks: 'ddns',
    ),
    StoreApp(
      id: 'upnp',
      title: 'UPnP for games',
      tagline: 'Open NAT for consoles and calls',
      about: 'Lets games consoles and call apps open the ports they need by themselves. Turn it on or off on the '
          'UPnP screen.',
      category: StoreCategory.speed,
      packages: ['luci-app-upnp'],
      unlocks: 'upnp',
    ),
    StoreApp(
      id: 'usbshare',
      title: 'USB file sharing',
      tagline: 'Share a USB drive with the whole home',
      about: 'Plug a USB drive into the router and open it from computers and phones on your Wi-Fi.',
      category: StoreCategory.home,
      packages: ['kmod-usb-storage', 'block-mount', 'kmod-fs-exfat', 'ksmbd-server', 'luci-app-ksmbd'],
      unlocks: 'usb',
    ),
    StoreApp(
      id: 'minidlna',
      title: 'Media server',
      tagline: 'Play videos and music on your TV',
      about: 'Shares the films, music and photos on a USB drive with smart TVs and consoles.',
      category: StoreCategory.home,
      packages: ['minidlna', 'luci-app-minidlna'],
      unlocks: 'usb',
    ),
    StoreApp(
      id: 'wol',
      title: 'Wake on LAN',
      tagline: 'Turn on a computer from your phone',
      about: 'Wakes a sleeping computer on your network. Use it from the computer\'s page in Devices.',
      category: StoreCategory.tools,
      packages: ['etherwake'],
    ),
    StoreApp(
      id: 'iperf3',
      title: 'iPerf3',
      tagline: 'Measure Wi-Fi speed to the router',
      about: 'A speed test server on the router, for checking how fast your Wi-Fi is without the internet in the way.',
      category: StoreCategory.tools,
      packages: ['iperf3'],
    ),
    StoreApp(
      id: 'dawn',
      title: 'Smart roaming',
      tagline: 'Phones hop to the best Wi-Fi spot by themselves',
      about: 'With more than one router or access point, this nudges each phone and laptop to the strongest '
          'one and the faster band as you move around the home, so calls and videos don\'t stall.',
      category: StoreCategory.speed,
      packages: ['dawn', 'luci-app-dawn'],
    ),
    StoreApp(
      id: 'untangled',
      title: 'UnTangled Mesh',
      tagline: 'One Wi-Fi name across all your routers',
      about: 'Joins extra routers into one mesh with a single Wi-Fi name and password. Manage it from Mesh Wi-Fi '
          'in ZashFi. It comes from the UnTangled feed, so it is only offered on routers that have that feed.',
      category: StoreCategory.home,
      packages: ['untangled-mesh', 'untangled'],
      unlocks: 'mesh',
    ),
  ];

  static StoreApp? byId(String id) => apps.firstWhereOrNull((a) => a.id == id);
}

enum AppStatus { installed, updatable, available, unavailable }

/// What the store knows after reading both lists.
class StoreState {
  StoreState(this.installed, this.available);
  final Map<String, PackageInfo> installed, available;

  bool get catalogueEmpty => available.isEmpty;

  AppStatus statusOf(StoreApp app) {
    final have = installed[app.primary];
    if (have != null) return hasUpdate(app.primary) ? AppStatus.updatable : AppStatus.installed;
    return available.containsKey(app.primary) ? AppStatus.available : AppStatus.unavailable;
  }

  bool hasUpdate(String name) {
    final have = installed[name], next = available[name];
    return have != null && next != null && next.version.isNotEmpty && compareVersions(next.version, have.version) > 0;
  }

  /// Installed packages with a newer version in the catalogue.
  List<PackageInfo> get updates => installed.values.where((p) => hasUpdate(p.name)).toList()
    ..sort((a, b) => a.name.compareTo(b.name));

  /// The packages an install would add (the app's own that are missing).
  List<String> toInstall(StoreApp app) => app.packages.where((p) => !installed.containsKey(p)).toList();

  /// Download size of what [toInstall] lists, in bytes, when the catalogue says.
  int? downloadSize(StoreApp app) {
    var total = 0;
    for (final p in toInstall(app)) {
      final s = available[p]?.size;
      if (s == null) return null;
      total += s;
    }
    return total;
  }

  /// Every package by name or description, installed ones first.
  List<PackageInfo> search(String query, {int limit = 60}) {
    final q = query.trim().toLowerCase();
    if (q.length < 2) return const [];
    final names = {...installed.keys, ...available.keys};
    final hits = <PackageInfo>[];
    for (final n in names) {
      final p = available[n] ?? installed[n]!;
      if (n.contains(q) || p.description.toLowerCase().contains(q)) hits.add(installed[n] ?? p);
    }
    int rank(PackageInfo p) => (p.name == q ? 0 : p.name.startsWith(q) ? 1 : p.name.contains(q) ? 2 : 3);
    hits.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      if (r != 0) return r;
      final i = (installed.containsKey(a.name) ? 0 : 1).compareTo(installed.containsKey(b.name) ? 0 : 1);
      return i != 0 ? i : a.name.compareTo(b.name);
    });
    return hits.take(limit).toList();
  }
}

/// Compares package versions such as "1.2.3-r4" and "1.10.0-1": numbers by value, the rest as text.
int compareVersions(String a, String b) {
  final re = RegExp(r'\d+|[^\d]+');
  final pa = re.allMatches(a).map((m) => m[0]!).toList();
  final pb = re.allMatches(b).map((m) => m[0]!).toList();
  for (var i = 0; i < pa.length && i < pb.length; i++) {
    final na = int.tryParse(pa[i]), nb = int.tryParse(pb[i]);
    final c = (na != null && nb != null) ? na.compareTo(nb) : pa[i].compareTo(pb[i]);
    if (c != 0) return c;
  }
  return pa.length.compareTo(pb.length);
}

String sizeText(int? bytes) {
  if (bytes == null) return '';
  if (bytes < 1000) return '$bytes B';
  if (bytes < 1000 * 1000) return '${(bytes / 1000).toStringAsFixed(0)} KB';
  return '${(bytes / 1000 / 1000).toStringAsFixed(1)} MB';
}
