import 'dart:async';
import 'dart:math' as math;

import '../../core/util/json.dart';
import '../../ui/theme/tokens.dart';
import '../devices/devices.dart';
import '../home/home_models.dart';
import '../home/home_parsers.dart';
import '../toolkit/temperature.dart';
import 'bandwidth_meter.dart';
import 'feature_mappers.dart';
import 'feature_models.dart';
import 'phase3.dart';
import 'router_reader.dart';
import 'wifi_radio.dart';

/// What a feature loader may need besides the router.
class FeatureContext {
  FeatureContext({required this.adGuardConfigured, this.routerIp = '', LiveUsageMeter? liveUsageMeter})
      : liveUsageMeter = liveUsageMeter ?? LiveUsageMeter();
  final bool adGuardConfigured;
  final String routerIp;
  final LiveUsageMeter liveUsageMeter;
}

typedef FeatureLoader = Future<FeatureView> Function(RouterReader r, FeatureContext ctx);

/// One native feature screen. [untangledId] is UnTangled's own screen id.
class FeatureSpec {
  const FeatureSpec(this.id, this.group, this.title, this.listSubtitle, this.untangledId,
      {this.liveRefresh = Duration.zero, required this.demo, required this.load});
  final String id, group, title, listSubtitle;
  final String? untangledId;
  final Duration liveRefresh;
  final FeatureView demo;
  final FeatureLoader load;
}

extension _ReaderHelpers on RouterReader {
  Future<String?> wanDevice() async {
    final d = await optional('network.interface', 'dump');
    return d == null ? null : HomeParsers.parseWan(d).device.nullIfBlank;
  }

  Future<Map<String, String>> namesByMac() async {
    final leases = await optional('luci-rpc', 'getDHCPLeases');
    if (leases == null) return const {};
    final out = <String, String>{};
    for (final el in asArr(leases['dhcp_leases']) ?? const []) {
      final o = asObj(el);
      final mac = contentOf(o?['macaddr'])?.toUpperCase();
      final name = contentOf(o?['hostname']);
      if (mac == null || name == null || name.isBlank || name == '*') continue;
      out[mac] = name;
    }
    return out;
  }

  Future<Map<String, String>> namesByIp() async {
    final leases = await optional('luci-rpc', 'getDHCPLeases');
    if (leases == null) return const {};
    final out = <String, String>{};
    for (final el in asArr(leases['dhcp_leases']) ?? const []) {
      final o = asObj(el);
      final ip = contentOf(o?['ipaddr']);
      final name = contentOf(o?['hostname']);
      if (ip == null || name == null || name.isBlank || name == '*') continue;
      out[ip] = name;
    }
    return out;
  }

  /// Which addresses belong to which device, the router's own addresses and the home networks.
  Future<HostIndex> hostIndex() async {
    final leaseNames = await namesByMac();
    final hints = await optional('luci-rpc', 'getHostHints');
    final hosts = (hints ?? const {}).entries.mapNotNull((e) {
      final o = asObj(e.value);
      if (o == null) return null;
      final addrs = {
        for (final k in ['ipaddrs', 'ip6addrs']) ...(asArr(o[k]) ?? const []).mapNotNull(contentOf)
      };
      if (addrs.isEmpty) return null;
      final mac = e.key.toUpperCase();
      final name = leaseNames[mac] ??
          contentOf(o['name'])?.nullIfBlank ??
          addrs.firstWhereOrNull((a) => a.contains('.')) ??
          addrs.first;
      return Host(mac, name, addrs);
    });
    final dump = await optional('network.interface', 'dump');
    final own = <String>{};
    final nets = <String>[];
    for (final i in (asArr(dump?['interface']) ?? const []).mapNotNull(asObj)) {
      final name = contentOf(i['interface']) ?? '';
      for (final k in ['ipv4-address', 'ipv6-address']) {
        for (final a in (asArr(i[k]) ?? const []).mapNotNull(asObj)) {
          final addr = contentOf(a['address']);
          if (addr == null) continue;
          own.add(addr.toLowerCase());
          final mask = contentOf(a['mask']);
          if (k == 'ipv4-address' && mask != null && !name.startsWith('wan') && name != 'loopback') nets.add('$addr/$mask');
        }
      }
    }
    return HostIndex(hosts, own, nets);
  }
}

FeatureView _demo(String summary, ViewPill? pill, [List<ViewSection> sections = const []]) =>
    FeatureView(summary: summary, pill: pill, sections: sections);
ViewRow _row(String label, [String value = '', ViewPill? pill, bool mono = false, String? sub]) =>
    ViewRow(label, value: value, sub: sub, mono: mono, pill: pill);
const _on = ViewPill('On', PillTone.ok);
const _off = ViewPill('Off', PillTone.off);

// rpcd file.c reads at most this many bytes when a /proc file reports no size.
const _rpcdProcReadLimit = 4096;

final demoWifiOverview = FeatureView(
  summary: 'Networks and radio settings',
  pill: const ViewPill('2 of 2 radios on', PillTone.ok),
  wifiNetworks: [
    WifiNetworkDetail(
      key: const WifiNetworkKey('radio0', 'home', 'wlan0'),
      name: 'Demo Home',
      band: '2.4 GHz',
      view: const FeatureView(summary: '2.4 GHz · WPA2', pill: ViewPill('On', PillTone.ok), sections: [
        ViewSection('Network settings', [ViewRow('Channel', value: '6'), ViewRow('Channel width', value: 'HE20')])
      ]),
      channel: '6',
      security: 'WPA2',
      enabled: true,
    ),
    WifiNetworkDetail(
      key: const WifiNetworkKey('radio1', 'home5g', 'wlan1'),
      name: 'Demo Home 5G',
      band: '5 GHz',
      view: const FeatureView(summary: '5 GHz · WPA2/WPA3', pill: ViewPill('On', PillTone.ok), sections: [
        ViewSection('Network settings', [ViewRow('Channel', value: '36'), ViewRow('Channel width', value: 'HE80')])
      ]),
      channel: '36',
      security: 'WPA2/WPA3',
      enabled: true,
    ),
  ],
);

/// Every UnTangled feature, grouped like the mock's "All features" screen.
class Features {
  Features._();

  static const internet = 'Internet and network';
  static const wifi = 'Wi-Fi';
  static const protection = 'Protection';
  static const vpn = 'VPN';
  static const speed = 'Speed and usage';
  static const system = 'System';

  static const groups = [internet, wifi, protection, vpn, speed, system];

  static FeatureSpec? byId(String id) => all.firstWhereOrNull((s) => s.id == id);

  static final List<FeatureSpec> all = [
    // ---- Wi-Fi
    FeatureSpec('wireless', wifi, 'Wireless', 'Network names, security, channels', 'wireless', demo: demoWifiOverview,
        load: (r, _) async {
      await r.gate();
      final wifiReply = await r.required('luci-rpc', 'getWirelessDevices');
      final radioIds = wifiReply.keys.where(WifiRadio.isRadioName).toList();
      final freq = <String, JsonMap?>{};
      final power = <String, JsonMap?>{};
      for (final id in radioIds) {
        freq[id] = await r.optional('iwinfo', 'freqlist', {'device': id});
      }
      for (final id in radioIds) {
        power[id] = await r.optional('iwinfo', 'txpowerlist', {'device': id});
      }
      return FeatureMappers.wireless(wifiReply, WifiRadio.radioInfos(wifiReply, freq, power));
    }),

    FeatureSpec('guest', wifi, 'Guest network', 'Internet for visitors', 'guest',
        demo: _demo('No guest network yet.', _off), load: (r, _) async {
      await r.gate();
      return FeatureMappers.guest(await r.required('luci-rpc', 'getWirelessDevices'));
    }),

    FeatureSpec('mesh', wifi, 'Mesh Wi-Fi', 'One Wi-Fi name across routers', null,
        demo: _demo('One Wi-Fi name across several routers.', const ViewPill('2 routers', PillTone.ok), [
          ViewSection('Routers in this mesh', [_row('Living room', 'Main', null, true), _row('Upstairs', 'Good signal', null, true)])
        ]), load: (r, _) async {
      await r.gate();
      final info = await r.optional('untangled.mesh', 'info');
      final status = await r.optional('untangled.mesh', 'status');
      final nodes = await r.optional('untangled.mesh', 'nodes');
      // Mesh Wi-Fi comes from UnTangled's own package; on other LuCI routers it is not installed.
      if (info == null && status == null && nodes == null) throw const FeatureNotInstalled();
      return FeatureMappers.mesh(info, status, nodes);
    }),

    FeatureSpec('extend', wifi, 'Extend Wi-Fi', 'Join another Wi-Fi network', 'extend',
        demo: _demo('This router is not connected to another Wi-Fi network.', _off), load: (r, _) async {
      await r.gate();
      return FeatureMappers.extendWifi(await r.required('luci-rpc', 'getWirelessDevices'),
          await r.uci('firewall', required: false), await r.uci('network', required: false));
    }),

    // ---- Internet and network
    FeatureSpec('interfaces', internet, 'Interfaces and ports', 'Addresses, traffic, cables', null,
        demo: const FeatureView(
          summary: '3 of 3 interfaces up.',
          sections: [
            ViewSection('Interfaces', [
              ViewRow('lan', value: 'Static address', pill: _on, sub: 'br-lan · 192.168.1.1/24'),
              ViewRow('wan', value: 'Automatic (DHCP)', pill: _on, sub: 'eth1'),
            ]),
            ViewSection('Ports', [ViewRow('eth0', value: '1000 Mb/s full', pill: _on), ViewRow('eth1', value: 'Unplugged', pill: _off)]),
          ],
          network: NetworkPicture([
            NetLink(name: 'lan', protocol: 'Static address', up: true, device: 'br-lan', address: '192.168.1.1/24', rxBytes: 18400000000, txBytes: 2100000000, uptimeSec: 1036800),
            NetLink(name: 'wan', protocol: 'Automatic (DHCP)', up: true, device: 'wan', address: '203.0.113.7/24', rxBytes: 2100000000, txBytes: 18400000000, uptimeSec: 950400),
            NetLink(name: 'vpn', protocol: 'WireGuard VPN', up: false, device: 'wg0', address: null, rxBytes: null, txBytes: null, uptimeSec: null),
          ], [
            NetPort(name: 'wan', kind: PortKind.internet, connected: true, speedMbps: 1000, duplex: 'full', rxBytes: 18400000000, txBytes: 2100000000),
            NetPort(name: 'lan1', kind: PortKind.lan, connected: true, speedMbps: 1000, duplex: 'full', rxBytes: 6200000000, txBytes: 900000000),
            NetPort(name: 'lan2', kind: PortKind.lan, connected: false, speedMbps: null, duplex: null, rxBytes: 0, txBytes: 0),
            NetPort(name: 'lan3', kind: PortKind.lan, connected: true, speedMbps: 100, duplex: 'full', rxBytes: 120000000, txBytes: 40000000),
            NetPort(name: 'lan4', kind: PortKind.lan, connected: false, speedMbps: null, duplex: null, rxBytes: 0, txBytes: 0),
            NetPort(name: 'phy0-ap0', kind: PortKind.wireless, connected: true, speedMbps: null, duplex: null, rxBytes: 2000000000, txBytes: 9000000000),
            NetPort(name: 'phy1-ap0', kind: PortKind.wireless, connected: true, speedMbps: null, duplex: null, rxBytes: 3000000000, txBytes: 7000000000),
            NetPort(name: 'br-lan', kind: PortKind.bridge, connected: true, speedMbps: null, duplex: null, rxBytes: 2100000000, txBytes: 18400000000),
          ]),
        ), load: (r, _) async {
      await r.gate();
      return FeatureMappers.interfaces(await r.required('luci-rpc', 'getNetworkDevices'), await r.optional('network.interface', 'dump'));
    }),

    FeatureSpec('live', speed, 'Live traffic', 'Speed right now on each port', null,
        liveRefresh: const Duration(seconds: 3),
        demo: RealtimeStats.view({
          'wan': Rates(1550000, 137500, 960000, 102000, 1550000, 137500, [
            for (var i = 0; i <= 150; i++)
              TrafficSample(i * 2000000000, 950000 + 300000 * math.sin(i / 8), 100000 + 25000 * math.sin(i / 5))
          ]),
          'br-lan': const Rates(125000, 1500000, 110000, 1400000, 150000, 1600000),
        }, 'wan'), load: (r, _) async {
      await r.gate();
      // luci-bwc (LuCI's realtime graphs) measures per device: the internet port and the LAN bridge.
      final wan = await r.wanDevice();
      final devices = {if (wan != null) wan, 'br-lan'}.toList();
      final replies = <String, JsonMap?>{};
      for (final d in devices) {
        replies[d] = await r.optional('luci', 'getRealtimeStats', {'mode': 'interface', 'device': d});
      }
      if (replies.values.every((v) => v == null || v.containsKey('error'))) throw const FeatureNotInstalled();
      return RealtimeStats.view({for (final e in replies.entries) e.key: e.value == null ? null : RealtimeStats.rates(e.value!)}, wan);
    }),

    FeatureSpec('routes', internet, 'Static routes', 'Paths to other networks', null,
        demo: _demo('Extra paths to other networks.', const ViewPill('1 route', PillTone.ok), [
          ViewSection('Routes', [_row('10.8.0.0/24', 'via 192.168.1.2 on lan', null, true)])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.routes(await r.uciRequired('network'));
    }),

    FeatureSpec('wan', internet, 'Internet (WAN)', 'Connection type and status', 'wan',
        demo: _demo('How the router connects to your internet provider.', const ViewPill('Online', PillTone.ok), [
          ViewSection('Settings', [_row('Connection type', 'PPPoE'), _row('DNS servers', 'From your internet provider')])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.wan(await r.uciRequired('network'), await r.optional('network.interface', 'dump'));
    }),

    FeatureSpec('lan', internet, 'LAN and DHCP', 'Router address and address pool', 'lan',
        demo: _demo('Your home network address.', const ViewPill('192.168.1.1', PillTone.off), [
          ViewSection('Handing out addresses (DHCP)',
              [_row('DHCP', '', _on), _row('First address', '.100', null, true), _row('How many', '150'), _row('Lease time', '12h', null, true)])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.lan(await r.uciRequired('network'), await r.uci('dhcp', required: false));
    }),

    FeatureSpec('ipv6', internet, 'IPv6', 'Newer internet addresses', 'ipv6',
        demo: _demo('The newer internet addresses.', _on, [
          ViewSection('IPv6', [_row('From your provider', '', _on), _row('Prefix', '2001:db8:12::/56', null, true)])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.ipv6(
          await r.uciRequired('network'), await r.uci('dhcp', required: false), await r.optional('network.interface', 'dump'));
    }),

    FeatureSpec('dualwan', internet, 'Dual WAN', 'Backup internet connection', 'dualwan',
        demo: _demo('Two internet connections.', const ViewPill('Active', PillTone.ok), [
          ViewSection('Connections', [_row('wan', 'PPPoE', _on), _row('wwan', 'USB 4G', _on)])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.dualWan(await r.uciRequired('mwan3'), await r.uci('network', required: false));
    }),

    FeatureSpec('ddns', internet, 'Dynamic DNS', 'A name for your home address', 'ddns',
        demo: _demo('A name that keeps pointing at your home.', _on, [
          ViewSection('Names', [_row('home.example.net', 'Custom', _on, true)])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.ddns(await r.uciRequired('ddns'));
    }),

    // ---- Protection
    FeatureSpec('protection', protection, 'Network protection', 'Ad and threat blocking packages', 'aiprotect',
        demo: _demo('Safety switches for everyone on your network.', null, [
          ViewSection('Protection', [_row('Block ads and trackers (adblock)', '', _on), _row('Block dangerous sites (banIP)', '', _on)])
        ]), load: (r, ctx) async {
      await r.gate();
      return FeatureMappers.protection(
          await r.uci('adblock', required: false), await r.uci('banip', required: false), ctx.adGuardConfigured);
    }),

    FeatureSpec('parental', protection, 'Parental controls', 'Internet schedules for devices', 'parental',
        demo: _demo('Internet paused or limited for chosen devices.', const ViewPill('1 active', PillTone.ok), [
          ViewSection('Schedules', [_row("Kid's tablet", 'Mon Tue Wed Thu Fri · 21:30–06:30', const ViewPill('Scheduled', PillTone.ok))])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.parental(await r.uciRequired('firewall'), await r.namesByMac());
    }),

    FeatureSpec('firewall', protection, 'Firewall', 'Zones and allowed paths', 'firewall',
        demo: _demo('Which parts of your network may talk to each other.', const ViewPill('3 zones', PillTone.off), [
          ViewSection('Allowed paths', [_row('lan → wan', '', _on)])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.firewall(await r.uciRequired('firewall'));
    }),

    FeatureSpec('portfwd', protection, 'Port forwarding', 'Ports open to the internet', 'portfwd',
        demo: _demo('Lets something on the internet reach one device.', const ViewPill('2 on', PillTone.warn), [
          ViewSection('Open ports', [
            _row('Camera', 'tcp 8443 → 192.168.1.70', _on, true),
            _row('Game server', 'tcp 25565 → 192.168.1.12', _on, true),
          ])
        ]), load: (r, ctx) async {
      await r.gate();
      return FeatureMappers.portForwarding(await r.uciRequired('firewall'), ctx.routerIp);
    }),

    FeatureSpec('dmz', protection, 'DMZ', 'Expose one device fully', 'dmz',
        demo: _demo('Sends everything from the internet to one device.', _off, [
          ViewSection('DMZ', [_row('Exposed device', 'None')])
        ]), load: (r, ctx) async {
      await r.gate();
      return FeatureMappers.dmz(await r.uciRequired('firewall'), ctx.routerIp);
    }),

    FeatureSpec('upnp', protection, 'UPnP', 'Apps that open ports themselves', 'upnp',
        demo: _demo('Lets games and apps open ports on their own.', _on, [
          ViewSection('UPnP', [_row('UPnP', '', _on), _row('Secure mode', 'Yes')])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.upnp(await r.uciRequired('upnpd'));
    }),

    // ---- VPN
    FeatureSpec('vpn', vpn, 'WireGuard and OpenVPN', 'Private tunnels', 'vpn',
        demo: _demo('Private tunnels into your home network.', const ViewPill('1 set up', PillTone.ok), [
          ViewSection('WireGuard · wg0', [_row('Status', '', _on), _row('Listens on port', '51820', null, true), _row('Private key', 'Hidden')])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.vpn(await r.uciRequired('network'), await r.uci('openvpn', required: false),
          await r.optional('luci.wireguard', 'getWgInstances'), DateTime.now().millisecondsSinceEpoch ~/ 1000);
    }),

    FeatureSpec('tailscale', vpn, 'Tailscale', 'Reach home from anywhere', 'tailscale',
        demo: _demo('A private network that reaches your home from anywhere.', const ViewPill('Connected', PillTone.ok), [
          ViewSection('This router', [_row('Tailscale address', '100.64.0.7', null, true)])
        ]), load: (r, _) async {
      await r.gate();
      final res = await r.execFirst(const [
        ('/usr/sbin/tailscale', ['status', '--json']),
        ('/usr/bin/tailscale', ['status', '--json']),
      ]);
      if (res == null) throw const FeatureNotInstalled();
      return FeatureMappers.tailscale(res.stdout);
    }),

    // ---- Speed and usage
    FeatureSpec('qos', speed, 'Smart Queue (QoS)', 'Smooth calls and games', 'qos',
        demo: _demo('Keeps calls and games smooth.', _on, [
          ViewSection('Smart Queue · wan', [_row('Status', '', _on), _row('Download limit', '95 Mbps'), _row('Upload limit', '19 Mbps')])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.qos(await r.uciRequired('sqm'));
    }),

    FeatureSpec('traffic', speed, 'Traffic monitor', 'Data per network port', 'traffic',
        liveRefresh: const Duration(seconds: 5),
        demo: _demo('Data through each network port.', const ViewPill('24.3 GB', PillTone.off), [
          ViewSection('Interfaces', [
            _row('wan', '24.3 GB', const ViewPill('Internet', PillTone.ok), true),
            _row('br-lan', '24.1 GB', null, true),
          ])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.traffic(await r.required('network.device', 'status'), await r.wanDevice());
    }),

    // The Home speed card opens this. Credit: LuCI's Realtime > Connections page (luci-mod-status).
    FeatureSpec('bandwidth', speed, 'Who is using the internet', 'Live download and upload of each device', null,
        liveRefresh: const Duration(seconds: 2),
        demo: FeatureMappers.liveUsage(
            const Usage([
              DeviceRate(name: 'Smart TV', mac: null, address: '192.168.1.20', downBytesPerSec: 2275000, upBytesPerSec: 41000, connections: 4,
                  top: [Remote('203.0.113.80', '443', 'tcp', 2270000, 40000)]),
              DeviceRate(name: 'Office laptop', mac: null, address: '192.168.1.31', downBytesPerSec: 310000, upBytesPerSec: 115000, connections: 27,
                  top: [Remote('198.51.100.20', '443', 'tcp', 250000, 100000)]),
              DeviceRate(name: 'Pixel 8', mac: null, address: '192.168.1.42', downBytesPerSec: 27500, upBytesPerSec: 6000, connections: 9, top: []),
              DeviceRate(name: 'Printer', mac: null, address: '192.0.2.60', downBytesPerSec: 0, upBytesPerSec: 0, connections: 1, top: []),
              DeviceRate(name: '192.168.1.163', mac: null, address: '192.168.1.163', downBytesPerSec: 0, upBytesPerSec: 0, connections: 2, top: []),
            ], 2612500, 162000),
            const {}), load: (r, ctx) async {
      await r.gate();
      final text = await r.readFile('/proc/net/nf_conntrack');
      final flows = (text == null || text.length == _rpcdProcReadLimit) ? null : Conntrack.parse(text);
      final meter = ctx.liveUsageMeter;
      if (flows != null) {
        final m = meter.sample(_nowNs(), flows, await r.hostIndex());
        if (m == null) return const FeatureView(summary: 'Measuring live traffic…');
        return FeatureMappers.liveUsage(m.usage, m.history, m.timedHistory);
      }
      meter.clear();
      final first = await r.optional('luci', 'getConntrackList');
      if (first == null) return FeatureMappers.bandwidthUnavailable();
      final t0 = _nowNs();
      await Future<void>.delayed(const Duration(seconds: 2));
      final second = await r.optional('luci', 'getConntrackList');
      if (second == null) return FeatureMappers.bandwidthUnavailable();
      return FeatureMappers.bandwidth(first, second, (_nowNs() - t0) / 1e9, await r.namesByIp());
    }),

    FeatureSpec('usage', speed, 'Usage history', 'Data used per day and device', 'usage',
        demo: _demo('How much data your internet and devices have used.', const ViewPill('Today 18.4 GB', PillTone.off), [
          ViewSection('Internet usage', [_row('Today', '18.4 GB', null, true), _row('This month', '412 GB', null, true)]),
          ViewSection('By device', [_row('Smart TV', '188 GB', null, true), _row('Office laptop', '96 GB', null, true)]),
        ]).copyWith(deviceTotals: {
          for (var i = 0; i < demoDevices.devices.length; i++) demoDevices.devices[i].mac: i == 5 ? 0 : (i + 1) * 12600000
        }), load: (r, _) async {
      await r.gate();
      final vn = (await r.execFirst(const [('/usr/bin/vnstat', ['--json'])]))?.stdout;
      final nl = (await r.execFirst(const [('/usr/sbin/nlbw', ['-c', 'json', '-g', 'ip,mac', '-o', 'rx_bytes'])]))?.stdout;
      return FeatureMappers.usage(vn, nl, await r.wanDevice(), await r.namesByMac());
    }),

    // ---- System
    FeatureSpec('admin', system, 'Administration', 'Router name, time zone', 'admin',
        demo: _demo("The router's name and clock.", null, [
          ViewSection('Router', [_row('Name', 'Home router'), _row('Time zone', 'Asia/Kolkata')])
        ]), load: (r, _) async {
      await r.gate();
      final tz = await r.optional('luci', 'getTimezones');
      final zones = tz == null
          ? null
          : {
              for (final e in tz.entries)
                if (contentOf(asObj(e.value)?['tzstring']) case final s?) e.key: s
            };
      return FeatureMappers.admin(await r.uciRequired('system'), await r.uci('uhttpd', required: false), zones);
    }),

    FeatureSpec('health', system, 'System health', 'Processor, memory, storage', null,
        liveRefresh: const Duration(seconds: 5),
        demo: _demo('How hard the router is working.', const ViewPill('Healthy', PillTone.ok), [
          ViewSection('Now', [
            _row('Processor', '8%'),
            _row('Memory', '42%', null, false, '182 MB of 432 MB in use'),
            _row('Storage', '34%', null, false, '61 MB of 178 MB in use'),
            _row('Running for', '3 d 4 h'),
          ])
        ]), load: (r, _) async {
      await r.gate();
      final info = await r.required('system', 'info');
      // CPU use needs two readings of /proc/stat one second apart (same method as Home).
      final a = await r.readFile('/proc/stat');
      final first = a == null ? null : HomeParsers.parseCpuSample(a);
      await Future<void>.delayed(const Duration(seconds: 1));
      final b = await r.readFile('/proc/stat');
      final second = b == null ? null : HomeParsers.parseCpuSample(b);
      return FeatureMappers.health(info, HomeParsers.cpuUsedPct(first, second), await Temperatures.read(r));
    }),

    FeatureSpec('services', system, 'Services', 'Programs on the router', null,
        liveRefresh: const Duration(seconds: 5),
        demo: FeatureMappers.services(const [
          RouterService('dnsmasq', 19, true, true),
          RouterService('firewall', 19, true, true),
          RouterService('uhttpd', 50, true, true),
          RouterService('odhcpd', 35, true, true),
          RouterService('vnstat', 95, false, false),
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.servicesFromReply(await r.required('rc', 'list'));
    }),

    FeatureSpec('kernellog', system, 'Kernel log', 'Messages from drivers and hardware', null,
        demo: _demo("Messages from the router's system core.", const ViewPill('No errors', PillTone.ok), [
          ViewSection('Messages', [_row('ath11k: wifi started', '', null, true, '12.5 s after start')])
        ]), load: (r, _) async {
      await r.gate();
      final out = (await r.exec('/bin/dmesg', const ['-r']))?.stdout;
      if (out == null) throw const FeatureNotPermitted();
      return FeatureMappers.kernelLog(out);
    }),

    FeatureSpec('log', system, 'System log', 'Recent router messages', 'log',
        demo: _demo("The router's recent messages.", const ViewPill('No errors', PillTone.ok), [
          ViewSection('Messages', [_row('daemon.info dnsmasq: started', '', null, true, '16 Nov 09:00:01')])
        ]), load: (r, _) async {
      await r.gate();
      final log = await r.readLog();
      if (log == null) throw const FeatureNotPermitted();
      return FeatureMappers.log(log);
    }),

    FeatureSpec('doctor', system, 'Network doctor', 'Quick health check', 'doctor',
        demo: _demo('A quick health check of the router.', const ViewPill('Healthy', PillTone.ok), [
          ViewSection('Checks', [_row('Internet', 'Connected.', const ViewPill('OK', PillTone.ok))])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.doctor(await r.optional('network.interface', 'dump'), await r.optional('system', 'info'),
          await r.optional('luci-rpc', 'getWirelessDevices'), await r.readLog(), await Temperatures.read(r));
    }),

    FeatureSpec('usb', system, 'USB storage', 'Drives and sharing', 'usb',
        demo: _demo('Drives plugged into the router.', const ViewPill('0 drives', PillTone.off), [
          const ViewSection('Drives', [], emptyText: 'No USB drive found.')
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.usb(await r.readFile('/proc/mounts'), await r.uci('minidlna', required: false),
          await r.uci('ksmbd', required: false), await r.uci('samba4', required: false));
    }),

    FeatureSpec('software', system, 'Software', 'Installed packages and add-ons', 'software',
        demo: _demo('Programs installed on the router.', const ViewPill('312 packages', PillTone.off), [
          ViewSection('Useful extras', [_row('vnstat', '', const ViewPill('Installed', PillTone.ok))])
        ]), load: (r, _) async {
      await r.gate();
      return FeatureMappers.software((await r.execFirst(const [
        ('/usr/bin/apk', ['list', '-I']),
        ('/bin/opkg', ['list-installed']),
      ]))
          ?.stdout);
    }),
  ];
}

final _clock = Stopwatch()..start();
int _nowNs() => _clock.elapsedMicroseconds * 1000;
