import '../router/router_changes.dart';
import '../router/router_reader.dart';

/*
 * "Use AdGuard for every device": make the router's own DNS (dnsmasq) send every lookup to
 * AdGuard Home, so phones, TVs and laptops are filtered without changing anything on them.
 *
 * dnsmasq stays the DNS server the devices know (it also names local devices); it just stops
 * using the internet provider's DNS and forwards to AdGuard instead:
 *
 *   dhcp.<dnsmasq section>.server   = ['127.0.0.1#5353']   (AdGuard on the router)
 *                                  or ['192.168.1.5#53']   (AdGuard on another box)
 *   dhcp.<dnsmasq section>.noresolv = '1'
 *
 * Undo puts the previous `server` and `noresolv` back exactly. After either change the router
 * must still resolve a name through dnsmasq, or the app does not keep it and the router undoes it.
 */

enum AdGuardDnsState {
  /// AdGuard answers on port 53 itself: it already is the network's DNS.
  adGuardIsMain,

  /// dnsmasq already forwards everything to AdGuard.
  forwarding,

  /// Devices use the router's normal DNS, not AdGuard.
  notUsed,
}

class DnsmasqSetup {
  const DnsmasqSetup({required this.section, required this.servers, required this.noResolv, required this.port});

  /// The dnsmasq section to change (usually an anonymous id like cfg01411c).
  final String section;
  final List<String> servers;
  final bool noResolv;

  /// dnsmasq's own port: 0 means its DNS is off (something else, like AdGuard, answers on 53).
  final int port;

  static DnsmasqSetup? parse(UciConfig dhcp) {
    final s = dhcp.ofType('dnsmasq').firstOrNull;
    if (s == null) return null;
    return DnsmasqSetup(
      section: s.id,
      servers: s.list('server'),
      noResolv: s.flag('noresolv'),
      port: int.tryParse(s.opt('port') ?? '') ?? 53,
    );
  }
}

class AdGuardDns {
  AdGuardDns._();

  static final _ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');

  static bool _isPrivateIpv4(String ip) {
    final m = _ipv4.firstMatch(ip);
    if (m == null) return false;
    final n = [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
    if (n.any((x) => x > 255)) return false;
    return n[0] == 127 || n[0] == 10 || (n[0] == 172 && n[1] >= 16 && n[1] <= 31) || (n[0] == 192 && n[1] == 168);
  }

  /// Where dnsmasq should send lookups: 127.0.0.1 when AdGuard runs on the router itself.
  static String? target({required String adGuardHost, required String routerIp, required int adGuardDnsPort}) {
    if (adGuardDnsPort <= 0 || adGuardDnsPort > 65535) return null;
    final host = adGuardHost.trim().isEmpty || adGuardHost == routerIp ? '127.0.0.1' : adGuardHost.trim();
    if (!_isPrivateIpv4(host)) return null;
    return '$host#$adGuardDnsPort';
  }

  static AdGuardDnsState state(DnsmasqSetup setup, String? target, {required bool adGuardOnRouter, required int adGuardDnsPort}) {
    if (adGuardOnRouter && adGuardDnsPort == 53 && setup.port != 53) return AdGuardDnsState.adGuardIsMain;
    if (target != null && setup.servers.length == 1 && setup.servers.single == target && setup.noResolv) {
      return AdGuardDnsState.forwarding;
    }
    return AdGuardDnsState.notUsed;
  }

  /// The app's own record of what was there before, so undo can restore it. Stored on the phone.
  static String remember(DnsmasqSetup s) => [s.noResolv ? '1' : '0', ...s.servers].join('\n');

  static (bool, List<String>)? recall(String? saved) {
    if (saved == null || saved.isEmpty) return null;
    final parts = saved.split('\n');
    return (parts.first == '1', parts.skip(1).where((p) => p.isNotEmpty).toList());
  }

  static String _serversText(List<String> s, bool noResolv) {
    if (s.isEmpty) return noResolv ? 'None' : "Your internet provider's";
    return s.join(', ') + (noResolv ? '' : ", then your provider's");
  }

  static PlanResult turnOn(DnsmasqSetup setup, String target) {
    if (setup.port != 53) {
      return const PlanInvalid("The router's DNS is not on its usual port, so the app can't set this up safely.");
    }
    if (setup.servers.length == 1 && setup.servers.single == target && setup.noResolv) {
      return const PlanInvalid('Every device already uses AdGuard.');
    }
    return PlanReady(ChangePlan(
      title: 'Use AdGuard for every device?',
      lines: [
        ChangeLine('Name lookups go to', _serversText(setup.servers, setup.noResolv), 'AdGuard ($target)'),
      ],
      ops: [
        UciSet('dhcp', setup.section, {
          'server': [target],
          'noresolv': '1',
        }),
      ],
      extraServices: const [('/etc/init.d/dnsmasq', ['restart'])],
      checkDns: true,
      note: 'Every device on your network gets ad and tracker blocking, with nothing to change on them. '
          "AdGuard's statistics will show the router instead of each device. If lookups stop working, "
          'the router puts the old setting back by itself.',
    ));
  }

  /// Back to how it was before (from [previous]), or to plain dnsmasq when the app has no record.
  static PlanResult turnOff(DnsmasqSetup setup, (bool, List<String>)? previous) {
    final (noResolv, servers) = previous ?? (false, const <String>[]);
    return PlanReady(ChangePlan(
      title: 'Stop sending every device to AdGuard?',
      lines: [
        ChangeLine('Name lookups go to', _serversText(setup.servers, setup.noResolv), _serversText(servers, noResolv)),
      ],
      ops: [
        if (servers.isEmpty)
          UciDeleteOption('dhcp', setup.section, 'server')
        else
          UciSet('dhcp', setup.section, {'server': servers}),
        if (noResolv)
          UciSet('dhcp', setup.section, {'noresolv': '1'})
        else
          UciDeleteOption('dhcp', setup.section, 'noresolv'),
      ],
      extraServices: const [('/etc/init.d/dnsmasq', ['restart'])],
      checkDns: true,
      note: previous == null
          ? "The app has no record of the earlier setting, so the router goes back to your provider's DNS."
          : 'The router goes back to the DNS setting it had before.',
    ));
  }
}
