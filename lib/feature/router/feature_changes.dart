import 'dart:convert';

import 'feature_mappers.dart';
import 'router_changes.dart';

/// Change plans for the feature screens. Pure and unit-tested; nothing here talks to the router.
/// Settings and follow-up service commands are the ones UnTangled uses for the same actions.
/// Every plan runs through [SafeChangeRunner].
class FeatureChanges {
  FeatureChanges._();

  static PlanResult _ready(ChangePlan p) => PlanReady(p);
  static PlanResult _invalid(String m) => PlanInvalid(m);
  static String _onOff(bool b) => b ? 'On' : 'Off';
  static String _flag(bool b) => b ? '1' : '0';

  static List<int>? _ipv4(String text) {
    final parts = text.trim().split('.');
    if (parts.length != 4) return null;
    final out = <int>[];
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255 || p != n.toString()) return null;
      out.add(n);
    }
    return out;
  }

  /// A device address for forwarding: private IPv4, not the router, not .0/.255.
  static String? _checkDeviceIp(String ip, String routerIp) {
    final n = _ipv4(ip);
    if (n == null) return "Enter the device's address, like 192.168.1.50.";
    final private = n[0] == 10 || (n[0] == 172 && n[1] >= 16 && n[1] <= 31) || (n[0] == 192 && n[1] == 168);
    if (!private) return 'Use a device address on your home network, like 192.168.1.50.';
    if (ip.trim() == routerIp) return "That is the router's own address.";
    if (n[3] == 0 || n[3] == 255) return "Addresses ending in .0 or .255 can't be used for a device.";
    return null;
  }

  /// "8443" or "6000-6010", each 1..65535, range low to high.
  static String? _port(String text) {
    final bits = text.trim().split('-');
    if (bits.isEmpty || bits.length > 2) return null;
    final nums = <int>[];
    for (final b in bits) {
      final n = int.tryParse(b.trim());
      if (n == null || n < 1 || n > 65535) return null;
      nums.add(n);
    }
    if (nums.length == 2 && nums[0] > nums[1]) return null;
    return nums.join('-');
  }

  // ---------------------------------------------------------------- Guest Wi-Fi

  static PlanResult guestEnabled(String section, String ssid, bool on) => _ready(ChangePlan(
        title: on ? 'Turn on the guest network?' : 'Turn off the guest network?',
        lines: [ChangeLine(ssid.nullIfBlankOr('Guest network'), _onOff(!on), _onOff(on))],
        ops: [
          UciSet('wireless', section, {'disabled': on ? '0' : '1'})
        ],
        note:
            'The router restarts Wi-Fi on that radio, so Wi-Fi may drop for a few seconds. The app waits for it before keeping the change.',
      ));

  static PlanResult wifiEnabled(String section, String ssid, bool on) => _ready(ChangePlan(
        title: 'Turn ${_onOff(on).toLowerCase()} $ssid?',
        lines: [ChangeLine(ssid, _onOff(!on), _onOff(on))],
        ops: [
          UciSet('wireless', section, {'disabled': on ? '0' : '1'})
        ],
        note: 'The radio may reconnect before the app can confirm the change.',
      ));

  // ------------------------------------------------------------ Port forwarding

  static PlanResult addPortForward(
      String name, String externalPort, String deviceIp, String internalPort, String proto, String routerIp) {
    final trimmed = name.trim();
    final cleanName = trimmed.length > 40 ? trimmed.substring(0, 40) : trimmed;
    if (cleanName.trim().isEmpty) return _invalid('Give the rule a name, like Camera.');
    final ext = _port(externalPort);
    if (ext == null) {
      return _invalid('The outside port must be a number from 1 to 65535 (or a range like 6000-6010).');
    }
    final inner = internalPort.trim().isEmpty ? ext : _port(internalPort);
    if (inner == null) return _invalid('The device port must be a number from 1 to 65535.');
    final ipError = _checkDeviceIp(deviceIp, routerIp);
    if (ipError != null) return _invalid(ipError);
    final Object protoValue;
    switch (proto.trim().toLowerCase()) {
      case 'tcp':
        protoValue = 'tcp';
      case 'udp':
        protoValue = 'udp';
      case 'both' || 'tcp udp' || 'tcp/udp' || '':
        protoValue = const ['tcp', 'udp'];
      default:
        return _invalid('Choose tcp, udp or both.');
    }
    final protoText = protoValue is List ? protoValue.join('/') : protoValue.toString();
    final ip = deviceIp.trim();
    return _ready(ChangePlan(
      title: 'Open port $ext to $ip?',
      lines: [ChangeLine('$cleanName ($protoText)', 'Closed', '$ext → $ip:$inner')],
      ops: [
        UciAdd('firewall', 'redirect', {
          'name': cleanName,
          'src': 'wan',
          'dest': 'lan',
          'target': 'DNAT',
          'proto': protoValue,
          'src_dport': ext,
          'dest_ip': ip,
          'dest_port': inner,
        })
      ],
      reloadFirewall: true,
      note: 'Anyone on the internet can then reach this device on this port. Only do this for something you trust.',
    ));
  }

  static PlanResult redirectEnabled(String section, String name, bool on) => _ready(ChangePlan(
        title: on ? 'Open $name again?' : 'Close $name?',
        lines: [ChangeLine(name, _onOff(!on), _onOff(on))],
        ops: [
          UciSet('firewall', section, {'enabled': _flag(on)})
        ],
        reloadFirewall: true,
      ));

  static PlanResult removeRedirect(String section, String name) => _ready(ChangePlan(
        title: 'Remove $name?',
        lines: [ChangeLine(name, 'Open', 'Removed')],
        ops: [UciDelete('firewall', section)],
        reloadFirewall: true,
      ));

  // ------------------------------------------------------------------------ DMZ

  static PlanResult setDmz(String? existingSection, String deviceIp, String routerIp) {
    final err = _checkDeviceIp(deviceIp, routerIp);
    if (err != null) return _invalid(err);
    final ip = deviceIp.trim();
    final op = existingSection != null
        ? UciSet('firewall', existingSection, {'dest_ip': ip, 'enabled': '1'})
        : UciAdd('firewall', 'redirect',
            {'name': 'DMZ', 'src': 'wan', 'dest': 'lan', 'proto': 'all', 'target': 'DNAT', 'dest_ip': ip});
    return _ready(ChangePlan(
      title: 'Expose $ip to the whole internet?',
      lines: [ChangeLine('DMZ device', 'None', ip)],
      ops: [op],
      reloadFirewall: true,
      note:
          'Everything from the internet that no other rule handles goes to this device. Use it only for a device built for that, like a game console.',
    ));
  }

  static PlanResult dmzOff(String? section) {
    if (section == null) return _invalid('DMZ is already off.');
    return _ready(ChangePlan(
      title: 'Turn off DMZ?',
      lines: const [ChangeLine('DMZ', 'On', 'Off')],
      ops: [UciDelete('firewall', section)],
      reloadFirewall: true,
    ));
  }

  // ------------------------------------------------------------ Parental controls

  static final _mac = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');
  static const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static final _time = RegExp(r'^([01]?\d|2[0-3]):([0-5]\d)$');

  /// Finds a device by hardware address or by its name in [nameByMac].
  static (String, String)? _findDevice(String input, Map<String, String> nameByMac) {
    final t = input.trim();
    if (_mac.hasMatch(t)) {
      final mac = t.toUpperCase();
      return (mac, nameByMac[mac] ?? mac);
    }
    for (final e in nameByMac.entries) {
      if (e.value.toLowerCase() == t.toLowerCase()) return (e.key, e.value);
    }
    return null;
  }

  static Map<String, Object> _parentalBase(String mac, String name) => {
        'name': 'Parental: $name',
        'src': 'lan',
        'dest': 'wan',
        'src_mac': mac,
        'proto': 'all',
        'target': 'REJECT',
        'enabled': '1',
      };

  static const _noDevice = 'No device by that name. Type its name as shown in Devices, or its hardware address.';

  static PlanResult parentalPause(String device, Map<String, String> nameByMac) {
    final found = _findDevice(device, nameByMac);
    if (found == null) return _invalid(_noDevice);
    final (mac, name) = found;
    return _ready(ChangePlan(
      title: 'Pause the internet for $name?',
      lines: [ChangeLine(name, 'Allowed', 'Paused')],
      ops: [UciAdd('firewall', 'rule', _parentalBase(mac, name))],
      reloadFirewall: true,
      note: 'Stays paused until you turn it off here.',
    ));
  }

  static PlanResult parentalSchedule(
      String device, String daysText, String from, String to, Map<String, String> nameByMac) {
    final found = _findDevice(device, nameByMac);
    if (found == null) return _invalid(_noDevice);
    final (mac, name) = found;
    final dayList = <String>[];
    for (final d in daysText.split(RegExp('[ ,]')).where((s) => s.trim().isNotEmpty)) {
      final hit = days.where((x) => x.toLowerCase() == d.take(3).toLowerCase() && d.length <= 9).firstOrNull;
      if (hit == null) return _invalid('Days must be like: Mon Tue Wed (or leave empty for every day).');
      if (!dayList.contains(hit)) dayList.add(hit);
    }
    if (!_time.hasMatch(from.trim()) || !_time.hasMatch(to.trim())) {
      return _invalid('Enter the time as hours and minutes, like 21:30.');
    }
    final values = Map<String, Object>.of(_parentalBase(mac, name));
    values['start_time'] = from.trim().padLeft(5, '0');
    values['stop_time'] = to.trim().padLeft(5, '0');
    if (dayList.isNotEmpty && dayList.length < 7) {
      dayList.sort((a, b) => days.indexOf(a).compareTo(days.indexOf(b)));
      values['weekdays'] = dayList.join(' ');
    }
    return _ready(ChangePlan(
      title: 'Block the internet for $name on a schedule?',
      lines: [
        ChangeLine(name, 'Always allowed',
            '${values['weekdays'] as String? ?? 'Every day'} ${values['start_time']}–${values['stop_time']}')
      ],
      ops: [UciAdd('firewall', 'rule', values)],
      reloadFirewall: true,
      note:
          "Uses the router's clock. Times that cross midnight (like 21:30 to 06:30) are handled by the router's firewall. UNVERIFIED on this router: check at home.",
    ));
  }

  static PlanResult parentalEnabled(String section, String name, bool on) => _ready(ChangePlan(
        title: on ? "Turn $name's rule on?" : "Turn $name's rule off?",
        lines: [ChangeLine(name, _onOff(!on), _onOff(on))],
        ops: [
          UciSet('firewall', section, {'enabled': _flag(on)})
        ],
        reloadFirewall: true,
      ));

  static PlanResult removeParental(String section, String name) => _ready(ChangePlan(
        title: "Remove $name's rule?",
        lines: [ChangeLine(name, 'Rule', 'Removed')],
        ops: [UciDelete('firewall', section)],
        reloadFirewall: true,
      ));

  // ----------------------------------------------------------------- UPnP, DDNS, QoS

  static PlanResult upnpEnabled(String section, bool on) {
    final v = _flag(on);
    return _ready(ChangePlan(
      title: on ? 'Turn UPnP on?' : 'Turn UPnP off?',
      lines: [ChangeLine('UPnP', _onOff(!on), _onOff(on))],
      ops: [
        UciSet('upnpd', section, {'enabled': v, 'enable_upnp': v, 'enable_natpmp': v})
      ],
      extraServices: on
          ? const [
              ('/etc/init.d/miniupnpd', ['restart']),
              ('/etc/init.d/miniupnpd', ['enable'])
            ]
          : const [
              ('/etc/init.d/miniupnpd', ['stop'])
            ],
      note: on ? 'Apps and games on your network can then open ports by themselves.' : null,
    ));
  }

  static PlanResult ddnsEnabled(String section, String host, bool on) => _ready(ChangePlan(
        title: on ? 'Turn on $host?' : 'Turn off $host?',
        lines: [ChangeLine(host, _onOff(!on), _onOff(on))],
        ops: [
          UciSet('ddns', section, {'enabled': _flag(on)})
        ],
        extraServices: const [
          ('/etc/init.d/ddns', ['reload'])
        ],
      ));

  static PlanResult qosEnabled(String section, bool on) => _ready(ChangePlan(
        title: on ? 'Turn Smart Queue on?' : 'Turn Smart Queue off?',
        lines: [ChangeLine('Smart Queue', _onOff(!on), _onOff(on))],
        ops: [
          UciSet('sqm', section, {'enabled': _flag(on)})
        ],
        extraServices: const [
          ('/etc/init.d/sqm', ['restart'])
        ],
      ));

  /// Limits in Mbps (decimals allowed); stored in kbit/s as sqm expects.
  static PlanResult qos(String section, bool on, String downMbps, String upMbps) {
    double? parse(String s) {
      final v = double.tryParse(s.trim().replaceAll(',', '.'));
      return (v != null && v > 0 && v <= 100000) ? v : null;
    }

    final down = parse(downMbps), up = parse(upMbps);
    if (down == null || up == null) {
      return _invalid('Enter each speed in Mbps, more than 0 (for example 95 and 19).');
    }
    final downK = (down * 1000).toInt().toString();
    final upK = (up * 1000).toInt().toString();
    return _ready(ChangePlan(
      title: 'Change Smart Queue limits?',
      lines: [
        ChangeLine('Download limit', '', '${downMbps.trim()} Mbps'),
        ChangeLine('Upload limit', '', '${upMbps.trim()} Mbps'),
        ChangeLine('Smart Queue', '', _onOff(on)),
      ],
      ops: [
        UciSet('sqm', section, {'enabled': _flag(on), 'download': downK, 'upload': upK})
      ],
      extraServices: const [
        ('/etc/init.d/sqm', ['restart'])
      ],
      note: 'Set limits a little below your real line speed (about 90%) for the best effect.',
    ));
  }

  // ---------------------------------------------------------------- Batch 2

  static final _host = RegExp(r'^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$');

  static PlanResult hostname(String section, String current, String input) {
    final name = input.trim();
    if (!_host.hasMatch(name)) {
      return _invalid('Use letters, numbers and hyphens (not at the start or end), up to 63 characters.');
    }
    if (name == current) return _invalid("That is already the router's name.");
    return _ready(ChangePlan(
      title: 'Rename the router?',
      lines: [ChangeLine('Router name', current, name)],
      ops: [
        UciSet('system', section, {'hostname': name})
      ],
    ));
  }

  static final _lease = RegExp(r'^(\d+)([mhd])$');

  /// Address pool: first address (.start), how many (limit) and lease time like 30m, 12h or 2d.
  static PlanResult dhcpPool(String section, String start, String limit, String leasetime) {
    final st = int.tryParse(start.trim().removePrefixDot());
    if (st == null || st < 1 || st > 253) return _invalid('First address must be a number from 1 to 253.');
    final lim = int.tryParse(limit.trim());
    if (lim == null || lim < 1) return _invalid('How many must be at least 1.');
    if (st + lim - 1 > 254) return _invalid('The pool would run past .254. Lower the first address or how many.');
    final lt = leasetime.trim().toLowerCase();
    final m = _lease.firstMatch(lt);
    if (m == null) return _invalid('Write the lease time like 30m, 12h or 2d.');
    final minutes = int.parse(m.group(1)!) * switch (m.group(2)) { 'm' => 1, 'h' => 60, _ => 1440 };
    if (minutes < 2) return _invalid('The lease time must be at least 2m.');
    return _ready(ChangePlan(
      title: 'Change the address pool?',
      lines: [
        ChangeLine('First address', '', '.$st'),
        ChangeLine('How many', '', '$lim'),
        ChangeLine('Lease time', '', lt),
      ],
      ops: [
        UciSet('dhcp', section, {'start': '$st', 'limit': '$lim', 'leasetime': lt})
      ],
      note: 'Devices keep their current address until their lease runs out.',
    ));
  }

  static PlanResult dlnaEnabled(String section, bool on) => _ready(ChangePlan(
        title: on ? 'Turn on media sharing (DLNA)?' : 'Turn off media sharing (DLNA)?',
        lines: [ChangeLine('Media for TVs', _onOff(!on), _onOff(on))],
        ops: [
          UciSet('minidlna', section, {'enabled': _flag(on)})
        ],
        extraServices: on
            ? const [
                ('/etc/init.d/minidlna', ['restart']),
                ('/etc/init.d/minidlna', ['enable'])
              ]
            : const [
                ('/etc/init.d/minidlna', ['stop'])
              ],
      ));

  static PlanResult adblockEnabled(String section, bool on) => _ready(ChangePlan(
        title: on ? 'Turn on ad blocking (adblock)?' : 'Turn off ad blocking (adblock)?',
        lines: [ChangeLine('Block ads and trackers', _onOff(!on), _onOff(on))],
        ops: [
          UciSet('adblock', section, {'adb_enabled': _flag(on)})
        ],
      ));

  static PlanResult banipEnabled(String section, bool on) => _ready(ChangePlan(
        title: on ? 'Turn on threat blocking (banIP)?' : 'Turn off threat blocking (banIP)?',
        lines: [ChangeLine('Block dangerous sites', _onOff(!on), _onOff(on))],
        ops: [
          UciSet('banip', section, {'ban_enabled': _flag(on)})
        ],
      ));

  static PlanResult openvpnEnabled(String section, String name, bool on) => _ready(ChangePlan(
        title: on ? 'Turn on OpenVPN $name?' : 'Turn off OpenVPN $name?',
        lines: [ChangeLine(name, _onOff(!on), _onOff(on))],
        ops: [
          UciSet('openvpn', section, {'enabled': _flag(on)})
        ],
        note: !on
            ? 'If you reach the router through this VPN right now, the app will lose it and the router will undo this within 2 minutes.'
            : null,
      ));

  /// Main Wi-Fi name and/or password. The new password is typed by the owner, sent only in the
  /// change, and never shown back. WPA keys: 8 to 63 characters, or 64 hex digits.
  static PlanResult wifiNetwork(String section, String currentSsid, String newSsid, String newKey, String encryption) {
    final ssid = newSsid.trim();
    if (ssid.isEmpty) return _invalid('Enter a network name.');
    if (utf8.encode(ssid).length > 32) return _invalid('The network name can be at most 32 characters.');
    final values = <String, Object>{};
    final lines = <ChangeLine>[];
    if (ssid != currentSsid) {
      values['ssid'] = ssid;
      lines.add(ChangeLine('Network name', currentSsid, ssid));
    }
    if (newKey.isNotEmpty) {
      if (encryption.startsWith('Open') || encryption.startsWith('Enhanced')) {
        return _invalid('This network is open (no password). Set its security in the router pages first.');
      }
      final hex64 = newKey.length == 64 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(newKey);
      final printable = newKey.length >= 8 && newKey.length <= 63 && newKey.codeUnits.every((c) => c >= 32 && c <= 126);
      if (!hex64 && !printable) return _invalid('The password needs 8 to 63 letters, numbers or symbols.');
      values['key'] = newKey;
      lines.add(const ChangeLine('Password', 'Current', 'New password (hidden)'));
    }
    if (values.isEmpty) return _invalid('Nothing changed: type a new name or a new password.');
    return _ready(ChangePlan(
      title: 'Change the Wi-Fi network?',
      lines: lines,
      ops: [UciSet('wireless', section, values)],
      longWait: true,
      note:
          'This phone will drop off Wi-Fi. Join "$ssid" with ${values.containsKey('key') ? 'the new password' : 'the same password'} within about 90 seconds, then come back to the app. '
          'If the app cannot reach the router by then, the router puts the old name and password back by itself. Every other device must rejoin too.',
    ));
  }

  // ---------------------------------------------------------------- Batch 3: WAN, IPv6, WireGuard

  static int _toInt(List<int> x) => x.fold(0, (acc, b) => (acc << 8) | b);

  static int? _maskBits(List<int> mask) {
    final v = _toInt(mask);
    var bits = 0;
    for (var i = 0; i < 32; i++) {
      if ((v >> i) & 1 == 1) bits++;
    }
    final expected = bits == 0 ? 0 : (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF;
    return (v == expected && bits >= 8 && bits <= 30) ? bits : null;
  }

  /// Internet (WAN) settings: automatic (DHCP), static, or PPPoE. The PPPoE password is typed by the
  /// owner and never shown; empty keeps the current one when already on PPPoE.
  static PlanResult wan(String currentProto, String proto, String ip, String mask, String gateway, String dns,
      String username, String password) {
    final values = <String, Object>{};
    final p = proto.trim().toLowerCase();
    final lines = [ChangeLine('Connection type', FeatureMappers.protoLabel(currentProto), FeatureMappers.protoLabel(p))];
    final dnsList = dns.split(RegExp('[ ,]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (dnsList.any((d) => _ipv4(d) == null)) {
      return _invalid('DNS servers must be addresses like 1.1.1.1, separated by spaces.');
    }
    switch (p) {
      case 'dhcp':
        values['proto'] = 'dhcp';
      case 'static':
        final a = _ipv4(ip);
        if (a == null) return _invalid('Enter the internet address the provider gave you, like 192.168.31.50.');
        final m = _ipv4(mask);
        if (m == null) return _invalid('Enter the subnet mask, like 255.255.255.0.');
        final bits = _maskBits(m);
        if (bits == null) return _invalid('That subnet mask is not valid. Use one like 255.255.255.0.');
        final g = _ipv4(gateway);
        if (g == null) return _invalid('Enter the gateway address the provider gave you.');
        int net(List<int> x) => _toInt(x) >> (32 - bits);
        if (net(a) != net(g)) return _invalid('The gateway must be on the same network as the address (check the mask).');
        if (_toInt(a) == _toInt(g)) return _invalid("The address and the gateway can't be the same.");
        if (dnsList.isEmpty) return _invalid('With a static address, enter at least one DNS server, like 1.1.1.1.');
        values.addAll({'proto': 'static', 'ipaddr': ip.trim(), 'netmask': mask.trim(), 'gateway': gateway.trim()});
        lines.add(ChangeLine('Address', '', '${ip.trim()} / ${mask.trim()}'));
        lines.add(ChangeLine('Gateway', '', gateway.trim()));
      case 'pppoe':
        if (username.trim().isEmpty) return _invalid('Enter the PPPoE user name from your provider.');
        if (password.isEmpty && currentProto != 'pppoe') return _invalid('Enter the PPPoE password from your provider.');
        values['proto'] = 'pppoe';
        values['username'] = username.trim();
        if (password.isNotEmpty) values['password'] = password;
        lines.add(const ChangeLine('User name', '', 'Set'));
        lines.add(ChangeLine('Password', '', password.isNotEmpty ? 'New (hidden)' : 'Unchanged'));
      default:
        return _invalid('Choose dhcp, static or pppoe.');
    }
    if (dnsList.isNotEmpty) {
      values['dns'] = dnsList;
      values['peerdns'] = '0';
      lines.add(ChangeLine('DNS servers', '', dnsList.join(', ')));
    } else {
      values['peerdns'] = '1';
    }
    return _ready(ChangePlan(
      title: 'Change the internet connection?',
      lines: lines,
      ops: [UciSet('network', 'wan', values)],
      checkInternet: true,
      note:
          'The internet drops for a moment. If you are using the app over the internet (VPN), you may lose it; the router then undoes the change by itself.',
    ));
  }

  static PlanResult ipv6Enabled(bool on) => _ready(ChangePlan(
        title: on ? 'Turn on IPv6 from your provider?' : 'Turn off IPv6 from your provider?',
        lines: [ChangeLine('IPv6 (wan6)', _onOff(!on), _onOff(on))],
        ops: [
          UciSet('network', 'wan6', {'disabled': on ? '0' : '1'})
        ],
        checkInternet: true,
      ));

  static PlanResult wireguardEnabled(String section, bool on) {
    if (const {'lan', 'wan', 'wan6', 'loopback'}.contains(section)) return _invalid('That is not a WireGuard tunnel.');
    return _ready(ChangePlan(
      title: on ? 'Turn on WireGuard $section?' : 'Turn off WireGuard $section?',
      lines: [ChangeLine('WireGuard $section', _onOff(!on), _onOff(on))],
      ops: [
        UciSet('network', section, {'disabled': on ? '0' : '1'})
      ],
      note:
          'If you reach the router through this VPN right now, the app will lose it and the router will undo this within 2 minutes.',
    ));
  }
}

extension on String {
  String nullIfBlankOr(String fallback) => trim().isEmpty ? fallback : this;
  String removePrefixDot() => startsWith('.') ? substring(1) : this;
  String take(int n) => length <= n ? this : substring(0, n);
}
