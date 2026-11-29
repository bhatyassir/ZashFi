import 'router_changes.dart';
import 'router_reader.dart';

/*
 * Phase 4: services, time zone, router password, reboot, firewall zones, traffic rules, static
 * routes. Calls and options from openwrt/rpcd rc.c and openwrt/luci (Apache-2.0). See CREDITS.md.
 *
 * Settings changes use the router's automatic undo. Services, password and reboot are one-shot
 * actions (no undo exists): password and reboot need a word typed, and services the app depends
 * on cannot be stopped from the app.
 */

/// A one-shot ubus action run once after confirmation (no apply, no undo).
class UbusCall {
  const UbusCall(this.obj, this.method, this.args);
  final String obj, method;
  final Map<String, String> args;
}

class Phase4 {
  Phase4._();

  static final _serviceName = RegExp(r'^[A-Za-z0-9_.-]{1,64}$');
  static const serviceActions = {'start', 'stop', 'restart', 'reload', 'enable', 'disable'};

  /// Stopping or disabling these would cut the app off or the home network.
  static const protectedServices = {'uhttpd', 'rpcd', 'network', 'dnsmasq', 'firewall', 'ubus', 'procd'};

  static bool isAllowedServiceAction(String name, String action) =>
      _serviceName.hasMatch(name) &&
      serviceActions.contains(action) &&
      !(protectedServices.contains(name) && (action == 'stop' || action == 'disable'));

  static PlanResult serviceAction(String name, String action) {
    if (!_serviceName.hasMatch(name)) return const PlanInvalid('That is not a service name.');
    if (!serviceActions.contains(action)) {
      return const PlanInvalid('Choose start, stop, restart, reload, enable or disable.');
    }
    if (!isAllowedServiceAction(name, action)) {
      return PlanInvalid(
          '$name cannot be stopped or disabled from the app: the app or your home network needs it. Restart is allowed.');
    }
    final (title, note) = switch (action) {
      'start' => ('Start $name?', 'The service starts now.'),
      'stop' => ('Stop $name?', 'The service stops until it is started again or the router restarts (if it starts at boot).'),
      'restart' => ('Restart $name?', 'The service stops and starts again; anything using it pauses for a moment.'),
      'reload' => ('Reload $name?', 'The service reads its settings again.'),
      'enable' => ('Start $name at boot?', 'The service will start when the router starts.'),
      _ => ('Do not start $name at boot?', 'The service will not start when the router starts.'),
    };
    return PlanReady(ChangePlan(
      title: title,
      lines: [ChangeLine('Service', name, action)],
      ops: const [],
      note: '$note This runs once; there is no automatic undo.',
      ubusCall: UbusCall('rc', 'init', {'name': name, 'action': action}),
    ));
  }

  static PlanResult reboot(String typed) {
    if (typed.trim() != 'RESTART') return const PlanInvalid('Type RESTART to confirm.');
    return const PlanReady(ChangePlan(
      title: 'Restart the router now?',
      lines: [ChangeLine('Router', 'Running', 'Restarting')],
      ops: [],
      note:
          'Internet and Wi-Fi stop for about one to three minutes while the router restarts. The app reconnects afterwards.',
      ubusCall: UbusCall('system', 'reboot', {}),
    ));
  }

  static PlanResult password(String newPassword, String repeat, String typed) {
    if (typed.trim() != 'CHANGE') return const PlanInvalid('Type CHANGE to confirm.');
    if (newPassword != repeat) return const PlanInvalid('The two passwords do not match.');
    if (newPassword.length < 8) return const PlanInvalid('Use at least 8 characters.');
    if (newPassword.codeUnits.any((c) => c < 32 || c > 126)) {
      return const PlanInvalid('Use letters, numbers and symbols only.');
    }
    return PlanReady(ChangePlan(
      title: 'Change the router password?',
      lines: const [ChangeLine('Router password (root)', 'Current', 'New (hidden)')],
      ops: const [],
      note: "The router's root password changes at once; there is no automatic undo. This session stays signed in. "
          "Your saved password and the alerts' copy still hold the old one: sign in again with the new password, tick Remember, and turn alerts off and on.",
      ubusCall: UbusCall('luci', 'setPassword', {'username': 'root', 'password': newPassword}),
    ));
  }

  static PlanResult timeZone(String systemSection, String? current, String zone, Map<String, String> zones) {
    final z = zone.trim();
    final tz = zones[z];
    if (tz == null) return const PlanInvalid('Choose a time zone from the list, for example Asia/Kolkata.');
    if (z == current) return const PlanInvalid('Nothing changed.');
    return PlanReady(ChangePlan(
      title: "Change the router's time zone?",
      lines: [ChangeLine('Time zone', current ?? 'UTC', z)],
      ops: [
        UciSet('system', systemSection, {'zonename': z, 'timezone': tz})
      ],
      note: 'Schedules (parental rules, Wi-Fi times) follow the new time zone.',
    ));
  }

  static const _policies = {'ACCEPT', 'REJECT', 'DROP'};

  static PlanResult zoneEdit(UciSection zone, String input, String output, String forward, String masq) {
    final i = input.trim().toUpperCase(), o = output.trim().toUpperCase(), f = forward.trim().toUpperCase();
    if ([i, o, f].any((p) => !_policies.contains(p))) return const PlanInvalid('Policies are ACCEPT, REJECT or DROP.');
    final bool m;
    switch (masq.trim().toLowerCase()) {
      case 'yes' || 'on' || '1' || 'true':
        m = true;
      case 'no' || 'off' || '0' || 'false':
        m = false;
      default:
        return const PlanInvalid('Masquerading: yes or no.');
    }
    final name = zone.opt('name') ?? zone.id;
    final values = <String, Object>{};
    final lines = <ChangeLine>[];
    void cmp(String key, String label, String? now, String def, String next) {
      if ((now ?? def).toUpperCase() != next) {
        values[key] = next;
        lines.add(ChangeLine(label, now ?? def, next));
      }
    }

    cmp('input', 'Into the router', zone.opt('input'), 'ACCEPT', i);
    cmp('output', 'From the router', zone.opt('output'), 'ACCEPT', o);
    cmp('forward', 'Through the router', zone.opt('forward'), 'REJECT', f);
    if (zone.flag('masq') != m) {
      values['masq'] = m ? '1' : '0';
      lines.add(ChangeLine('Masquerading (NAT)', zone.flag('masq') ? 'On' : 'Off', m ? 'On' : 'Off'));
    }
    if (values.isEmpty) return const PlanInvalid('Nothing changed.');
    final risky = zone.list('network').contains('lan') && i != 'ACCEPT';
    return PlanReady(ChangePlan(
      title: 'Change the $name zone?',
      lines: lines,
      ops: [UciSet('firewall', zone.id, values)],
      reloadFirewall: true,
      note: (risky ? 'Not accepting traffic into the router from the home network can cut this phone off. ' : '') +
          'If the app cannot reach the router afterwards, the router undoes this within 2 minutes.',
    ));
  }

  static final _ports = RegExp(r'^[0-9]{1,5}(-[0-9]{1,5})?$');

  static PlanResult addRule(Map<String, String> v, Set<String> zones) {
    final name = (v['name'] ?? '').trim();
    final src = (v['src'] ?? '').trim();
    final dest = (v['dest'] ?? '').trim();
    final protoRaw = (v['proto'] ?? '').trim().toLowerCase();
    final proto = protoRaw.isEmpty ? 'tcp udp' : protoRaw;
    final port = (v['dest_port'] ?? '').trim();
    final target = (v['target'] ?? '').trim().toUpperCase();
    if (name.isEmpty || name.length > 64) return const PlanInvalid('Give the rule a short name.');
    if (src.isNotEmpty && src != '*' && !zones.contains(src)) {
      return PlanInvalid('Source zone must be one of: ${zones.join(', ')}.');
    }
    if (dest.isNotEmpty && dest != '*' && !zones.contains(dest)) {
      return PlanInvalid('Destination zone must be one of: ${zones.join(', ')}.');
    }
    if (proto.split(' ').any((p) => !const {'tcp', 'udp', 'icmp', 'all'}.contains(p))) {
      return const PlanInvalid('Protocol: tcp, udp, icmp or all.');
    }
    if (port.isNotEmpty &&
        (!_ports.hasMatch(port) ||
            port.split('-').any((p) {
              final n = int.tryParse(p) ?? 0;
              return n < 1 || n > 65535;
            }))) {
      return const PlanInvalid('Port must be 1 to 65535, or a range like 8000-8100.');
    }
    if (!_policies.contains(target)) return const PlanInvalid('Action: ACCEPT, REJECT or DROP.');
    final values = <String, Object>{
      'name': name,
      if (src.isNotEmpty) 'src': src,
      if (dest.isNotEmpty) 'dest': dest,
      'proto': proto,
      if (port.isNotEmpty) 'dest_port': port,
      'target': target,
    };
    return PlanReady(ChangePlan(
      title: 'Add the rule "$name"?',
      lines: [
        ChangeLine('Rule', '',
            '${src.isEmpty ? 'router' : src} → ${dest.isEmpty ? 'router' : dest} $proto${port.isNotEmpty ? ' port $port' : ''}: $target')
      ],
      ops: [UciAdd('firewall', 'rule', values)],
      reloadFirewall: true,
      note: 'If the app cannot reach the router afterwards, the router undoes this within 2 minutes.',
    ));
  }

  static PlanResult ruleEnabled(String id, String name, bool enable) => PlanReady(ChangePlan(
        title: enable ? 'Turn on the rule "$name"?' : 'Turn off the rule "$name"?',
        lines: [ChangeLine(name, enable ? 'Off' : 'On', enable ? 'On' : 'Off')],
        ops: [
          UciSet('firewall', id, {'enabled': enable ? '1' : '0'})
        ],
        reloadFirewall: true,
      ));

  static PlanResult removeRule(String id, String name) => PlanReady(ChangePlan(
        title: 'Remove the rule "$name"?',
        lines: [ChangeLine(name, 'Present', 'Removed')],
        ops: [UciDelete('firewall', id)],
        reloadFirewall: true,
        note: 'If the app cannot reach the router afterwards, the router undoes this within 2 minutes.',
      ));

  static final _cidr = RegExp(r'^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]{1,2})$');
  static final _ipv4 = RegExp(r'^([0-9]{1,3}\.){3}[0-9]{1,3}$');
  static bool _octetsOk(String s) => s.split('/').first.split('.').every((o) {
        final n = int.tryParse(o) ?? 999;
        return n >= 0 && n <= 255;
      });

  static PlanResult addRoute(String iface, String target, String gateway, String metric, Set<String> interfaces) {
    final i = iface.trim(), t = target.trim(), g = gateway.trim(), m = metric.trim();
    if (!interfaces.contains(i)) return PlanInvalid('Choose an interface: ${interfaces.join(', ')}.');
    final bits = int.tryParse(_cidr.firstMatch(t)?.group(2) ?? '');
    if (bits == null || bits > 32 || !_octetsOk(t)) {
      return const PlanInvalid('Target must be a network address like 10.8.0.0/24.');
    }
    if (g.isNotEmpty && (!_ipv4.hasMatch(g) || !_octetsOk(g))) {
      return const PlanInvalid('Gateway must be an address like 192.168.1.2.');
    }
    if (m.isNotEmpty) {
      final n = int.tryParse(m) ?? -1;
      if (n < 0 || n > 9999) return const PlanInvalid('Metric must be a number from 0 to 9999.');
    }
    final values = <String, Object>{
      'interface': i,
      'target': t,
      if (g.isNotEmpty) 'gateway': g,
      if (m.isNotEmpty) 'metric': m,
    };
    return PlanReady(ChangePlan(
      title: 'Add a route to $t?',
      lines: [ChangeLine('Route', '', '$t via ${g.isEmpty ? 'the interface' : g} on $i')],
      ops: [UciAdd('network', 'route', values)],
      note:
          'A wrong route can cut off parts of your network. If the app cannot reach the router afterwards, the router undoes this within 2 minutes.',
    ));
  }

  static PlanResult removeRoute(String iface, String target) => PlanReady(ChangePlan(
        title: 'Remove the route to $target?',
        lines: [ChangeLine('Route', '$target on $iface', 'Removed')],
        ops: [
          UciDeleteWhere('network', 'route', {'interface': iface, 'target': target})
        ],
        note: 'If the app cannot reach the router afterwards, the router undoes this within 2 minutes.',
      ));

  static PlanResult routeEnabled(String id, String label, bool enable) => PlanReady(ChangePlan(
        title: enable ? 'Turn on the route to $label?' : 'Turn off the route to $label?',
        lines: [ChangeLine(label, enable ? 'Off' : 'On', enable ? 'On' : 'Off')],
        ops: [
          UciSet('network', id, {'disabled': enable ? '0' : '1'})
        ],
      ));
}
