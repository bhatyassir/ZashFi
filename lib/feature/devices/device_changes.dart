import '../router/router_changes.dart';
import 'devices.dart';

/// Builds the change plans for the Devices screen. Pure; nothing here talks to the router. The
/// settings are the ones UnTangled uses for the same actions: a firewall `rule` named
/// "Block: <name>", a dhcp `host` section, and `etherwake -i br-lan <mac>` to wake a device.
class DeviceChanges {
  DeviceChanges._();

  static PlanResult _ready(ChangePlan p) => PlanReady(p);
  static PlanResult _invalid(String m) => PlanInvalid(m);

  /// Letters, digits and hyphens only, as hostnames allow.
  static String hostname(String name) {
    var s = name.trim().replaceAll(RegExp('[^A-Za-z0-9-]+'), '-');
    s = s.replaceAll(RegExp(r'^-+|-+$'), '');
    return s.length > 63 ? s.substring(0, 63) : s;
  }

  static PlanResult block(Device d) {
    if (d.blocked) return _invalid('${d.name} is already blocked.');
    final h = hostname(d.name);
    final values = <String, Object>{
      'name': 'Block: ${h.trim().isEmpty ? d.mac : h}',
      'src': 'lan',
      'dest': 'wan',
      'src_mac': d.mac,
      'proto': 'all',
      'target': 'REJECT',
      'enabled': '1',
    };
    final op = d.blockId != null ? UciSet('firewall', d.blockId!, values) : UciAdd('firewall', 'rule', values);
    return _ready(ChangePlan(
      title: 'Block internet for ${d.name}?',
      lines: const [ChangeLine('Internet', 'Allowed', 'Blocked')],
      ops: [op],
      reloadFirewall: true,
      note: 'The device stays on your network and can still reach other devices, but not the internet.',
    ));
  }

  static PlanResult unblock(Device d) {
    final id = d.blockId;
    if (id == null) return _invalid('${d.name} is not blocked.');
    return _ready(ChangePlan(
      title: 'Allow internet for ${d.name}?',
      lines: const [ChangeLine('Internet', 'Blocked', 'Allowed')],
      ops: [UciDelete('firewall', id)],
      reloadFirewall: true,
    ));
  }

  static List<int>? _ipv4(String text) {
    final parts = text.split('.');
    if (parts.length != 4) return null;
    final out = <int>[];
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255 || p != n.toString()) return null;
      out.add(n);
    }
    return out;
  }

  /// A fixed address must be a private address on the network the device is on now (same first
  /// three numbers), not the router itself, and not .0 or .255.
  static PlanResult setFixedIp(Device d, String input, String routerIp) {
    final ip = input.trim();
    final n = _ipv4(ip);
    if (n == null) return _invalid('Enter an address like 192.168.1.50.');
    final private = n[0] == 10 || (n[0] == 172 && n[1] >= 16 && n[1] <= 31) || (n[0] == 192 && n[1] == 168);
    if (!private) return _invalid('Use an address on your home network, like 192.168.1.50.');
    if (ip == routerIp) return _invalid("That is the router's own address.");
    if (n[3] == 0 || n[3] == 255) return _invalid("Addresses ending in .0 or .255 can't be used for a device.");
    final r = _ipv4(d.ip) ?? _ipv4(routerIp);
    if (r != null && (r[0] != n[0] || r[1] != n[1] || r[2] != n[2])) {
      return _invalid('Use an address starting with ${r[0]}.${r[1]}.${r[2]}., the network this device is on.');
    }
    if (ip == d.fixedIp) return _invalid('${d.name} already has this address.');
    final UciOp op;
    if (d.reserveId != null) {
      op = UciSet('dhcp', d.reserveId!, {'ip': ip, 'mac': d.mac});
    } else {
      final name = hostname(d.name);
      op = UciAdd('dhcp', 'host', {
        'mac': d.mac,
        'ip': ip,
        if (name.trim().isNotEmpty &&
            name.toLowerCase() != d.mac.replaceAll(':', '-').toLowerCase() &&
            name != d.ip.replaceAll('.', '-'))
          'name': name,
      });
    }
    return _ready(ChangePlan(
      title: 'Always give ${d.name} this address?',
      lines: [ChangeLine('Fixed address', d.fixedIp ?? 'None', ip)],
      ops: [op],
      note: 'The device gets the new address the next time it reconnects.',
    ));
  }

  static PlanResult removeFixedIp(Device d) {
    final id = d.reserveId;
    if (id == null) return _invalid('${d.name} has no fixed address.');
    return _ready(ChangePlan(
      title: 'Stop giving ${d.name} a fixed address?',
      lines: [ChangeLine('Fixed address', d.fixedIp ?? 'Set', 'None')],
      ops: [UciDelete('dhcp', id)],
      note: 'A name given to this device in the app is removed with it.',
    ));
  }

  static PlanResult rename(Device d, String input) {
    final name = hostname(input);
    if (name.trim().isEmpty) return _invalid('Use letters, numbers or hyphens.');
    final op = d.reserveId != null
        ? UciSet('dhcp', d.reserveId!, {'name': name})
        : UciAdd('dhcp', 'host', {'mac': d.mac, 'name': name});
    return _ready(ChangePlan(
      title: 'Rename ${d.name}?',
      lines: [ChangeLine('Name', d.name, name)],
      ops: [op],
      note: 'Names may only use letters, numbers and hyphens, so spaces become hyphens.',
    ));
  }

  static PlanResult wake(Device d) => _ready(ChangePlan(
        title: 'Wake ${d.name}?',
        lines: const [ChangeLine('Action', '', 'Send a wake-up signal')],
        ops: const [],
        note: 'Works only for wired devices set up to wake on LAN, and needs the etherwake package on the router.',
        command: ('/usr/bin/etherwake', ['-i', 'br-lan', d.mac]),
      ));
}
