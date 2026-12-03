import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/feature/router/router_changes.dart';
import 'package:zashfi/feature/router/router_reader.dart';
import 'package:zashfi/feature/routers/router_discovery.dart';
import 'package:zashfi/feature/toolkit/adguard_dns.dart';
import 'package:zashfi/feature/toolkit/speed_limits.dart';
import 'package:zashfi/feature/toolkit/temperature.dart';
import 'package:zashfi/feature/toolkit/wifi_access.dart';

UciConfig uci(Map<String, Map<String, Object>> sections) => UciConfig.parse({
      'values': {
        for (final (i, MapEntry(:key, :value)) in sections.entries.indexed) key: {...value, '.index': i},
      }
    });

ChangePlan ready(PlanResult r) => switch (r) {
      PlanReady(:final plan) => plan,
      PlanInvalid(:final message) => fail('expected a plan, got: $message'),
    };

String invalid(PlanResult r) => switch (r) {
      PlanInvalid(:final message) => message,
      PlanReady() => fail('expected the change to be refused'),
    };

/// Every op and service of [plan] passes the router writer's allowlist.
void expectAllowed(ChangePlan plan) {
  for (final op in plan.ops) {
    final (method, args) = RouterWriter.argsFor(op);
    expect(RouterWriter.isAllowedWrite('uci', method, args), isTrue, reason: '$method $args');
  }
  for (final (cmd, params) in plan.extraServices) {
    expect(RouterWriter.isAllowedService(cmd, params), isTrue, reason: '$cmd $params');
  }
}

class FakeNet implements DiscoveryNet {
  FakeNet(this.open, this.pages, this.own);
  final Set<String> open; // "host:port"
  final Map<String, String> pages; // url -> body
  final List<String> own;
  final knocked = <String>[];

  @override
  Future<bool> knock(String host, int port, Duration timeout) async {
    knocked.add(host);
    return open.contains('$host:$port');
  }

  @override
  Future<String?> fetch(Uri url, Duration timeout) async => pages[url.toString()];

  @override
  Future<List<String>> ownAddresses() async => own;
}

const phone = 'AA:BB:CC:00:00:01';
const tv = 'AA:BB:CC:00:00:02';

void main() {
  group('speed limits', () {
    final qos = uci({
      'default': {'.type': 'default', 'limit_mac_enable': '1'},
      'cfg1': {'.type': 'client', 'macaddr': 'aa:bb:cc:00:00:02', 'drate': '1250', 'urate': '625', 'drunit': 'kbytes', 'urunit': 'kbytes'},
    });

    test('reads limits in Mbps and spots flow offloading', () {
      final fw = uci({'d': {'.type': 'defaults', 'flow_offloading': '1'}});
      final s = SpeedLimits.parse(qos, fw);
      expect(s.installed, isTrue);
      expect(s.enabled, isTrue);
      expect(s.offloading, isTrue);
      expect(s.forMac(tv)!.downMbps, closeTo(10, 0.01));
      expect(s.forMac(tv)!.upMbps, closeTo(5, 0.01));
      expect(SpeedLimits.parse(null, null).installed, isFalse);
    });

    test('a new limit turns limiting on and adds a client', () {
      final off = SpeedLimits.parse(uci({'default': {'.type': 'default'}}), null);
      final plan = ready(SpeedLimits.set(off, phone, 'Pixel phone', downMbps: 5, upMbps: 5));
      expect(plan.ops.first, isA<UciSet>());
      final add = plan.ops.last as UciAdd;
      expect(add.type, 'client');
      expect(add.values['drate'], '625');
      expect(add.values['hostname'], 'Pixel-phone');
      expectAllowed(plan);
    });

    test('changing and removing reuse the existing section', () {
      final s = SpeedLimits.parse(qos, null);
      final change = ready(SpeedLimits.set(s, tv, 'TV', downMbps: 25, upMbps: 25));
      expect(change.ops.single, isA<UciSet>());
      expectAllowed(change);
      final clear = ready(SpeedLimits.clear(s, tv, 'TV'));
      expect((clear.ops.single as UciDelete).section, 'cfg1');
      expectAllowed(clear);
    });

    test('refuses nonsense', () {
      final s = SpeedLimits.parse(qos, null);
      invalid(SpeedLimits.set(s, phone, 'x', downMbps: 0.1, upMbps: 0.1));
      invalid(SpeedLimits.set(s, phone, 'x', downMbps: 5000, upMbps: 5000));
      invalid(SpeedLimits.set(s, 'not-a-mac', 'x', downMbps: 5, upMbps: 5));
      invalid(SpeedLimits.set(SpeedLimitState.notInstalled, phone, 'x', downMbps: 5));
      invalid(SpeedLimits.clear(s, phone, 'x'));
    });

    test('the writer keeps the qos defaults safe', () {
      bool ok(String m, Map<String, dynamic> a) => RouterWriter.isAllowedWrite('uci', m, a);
      expect(ok('delete', {'config': 'nft-qos', 'section': 'default'}), isFalse);
      expect(ok('set', {'config': 'nft-qos', 'section': 'default', 'values': {'limit_ip_enable': '1'}}), isFalse);
      expect(ok('set', {'config': 'nft-qos', 'section': 'cfg1', 'values': {'limit_mac_enable': '1'}}), isFalse);
    });
  });

  group('who can join', () {
    const access = WifiAccess(section: 'default_radio0', networkName: 'Home', mode: WifiAccessMode.everyone, list: []);

    test('an allow list always keeps this phone', () {
      final plan = ready(WifiAccessChanges.set(access, WifiAccessMode.onlyListed, [tv],
          phoneMac: phone.toLowerCase(), phoneOnThisNetwork: true));
      final list = (plan.ops.last as UciSet).values['maclist'] as List;
      expect(list, containsAll([phone, tv]));
      expect(plan.longWait, isTrue);
      expectAllowed(plan);
    });

    test('refuses an allow list when the phone is here but unknown', () {
      invalid(WifiAccessChanges.set(access, WifiAccessMode.onlyListed, [tv], phoneOnThisNetwork: true));
    });

    test('the phone cannot block itself', () {
      invalid(WifiAccessChanges.set(access, WifiAccessMode.blockListed, [phone, tv], phoneMac: phone));
      final plan = ready(WifiAccessChanges.set(access, WifiAccessMode.blockListed, [tv], phoneMac: phone));
      expect((plan.ops.first as UciSet).values['macfilter'], 'deny');
      expectAllowed(plan);
    });

    test('back to everyone drops the list', () {
      const blocked = WifiAccess(section: 's', networkName: 'Home', mode: WifiAccessMode.blockListed, list: [tv]);
      final plan = ready(WifiAccessChanges.set(blocked, WifiAccessMode.everyone, const []));
      expect(plan.ops.last, isA<UciDeleteOption>());
      expectAllowed(plan);
      expect(blocked.admits(tv), isFalse);
      expect(blocked.admits(phone), isTrue);
    });
  });

  group('temperature', () {
    test('reads millidegrees and drops nonsense', () {
      expect(Temperatures.parseCelsius('52300'), closeTo(52.3, 0.01));
      expect(Temperatures.parseCelsius('48'), 48);
      expect(Temperatures.parseCelsius('-273000'), isNull);
      expect(Temperatures.parseCelsius('junk'), isNull);
    });

    test('warns at 75 and 90', () {
      expect(const RouterTemperature([TempSensor('Processor', 60)]).level, TempLevel.normal);
      expect(const RouterTemperature([TempSensor('Processor', 60), TempSensor('Wi-Fi chip', 80)]).level, TempLevel.warm);
      expect(const RouterTemperature([TempSensor('Processor', 95)]).level, TempLevel.hot);
      expect(RouterTemperature.none.level, isNull);
      expect(Temperatures.label('cpu-thermal', 'x'), 'Processor');
      expect(Temperatures.label('mt7915_phy0', 'x'), 'Wi-Fi chip');
    });

    test('only sensor files may be read', () {
      expect(Temperatures.isAllowedPath('/sys/class/thermal/thermal_zone0/temp'), isTrue);
      expect(Temperatures.isAllowedPath('/sys/class/hwmon/hwmon1/temp1_input'), isTrue);
      expect(Temperatures.isAllowedPath('/sys/class/thermal/thermal_zone0/../../../etc/shadow'), isFalse);
      expect(Temperatures.isAllowedPath('/etc/shadow'), isFalse);
    });
  });

  group('AdGuard for every device', () {
    final dhcp = uci({'cfg01411c': {'.type': 'dnsmasq', 'server': ['1.1.1.1']}});
    final setup = DnsmasqSetup.parse(dhcp)!;

    test('targets AdGuard on the router or on the home network only', () {
      expect(AdGuardDns.target(adGuardHost: '192.168.1.1', routerIp: '192.168.1.1', adGuardDnsPort: 5353), '127.0.0.1#5353');
      expect(AdGuardDns.target(adGuardHost: '192.168.1.5', routerIp: '192.168.1.1', adGuardDnsPort: 53), '192.168.1.5#53');
      expect(AdGuardDns.target(adGuardHost: '8.8.8.8', routerIp: '192.168.1.1', adGuardDnsPort: 53), isNull);
    });

    test('turning on and undoing put the old servers back', () {
      final on = ready(AdGuardDns.turnOn(setup, '127.0.0.1#5353'));
      expect(on.checkDns, isTrue);
      expectAllowed(on);
      final saved = AdGuardDns.remember(setup);
      const after = DnsmasqSetup(section: 'cfg01411c', servers: ['127.0.0.1#5353'], noResolv: true, port: 53);
      expect(AdGuardDns.state(after, '127.0.0.1#5353', adGuardOnRouter: true, adGuardDnsPort: 5353), AdGuardDnsState.forwarding);
      final off = ready(AdGuardDns.turnOff(after, AdGuardDns.recall(saved)));
      expect((off.ops.first as UciSet).values['server'], ['1.1.1.1']);
      expect(off.ops.last, isA<UciDeleteOption>());
      expectAllowed(off);
    });

    test('knows when AdGuard already is the DNS', () {
      const moved = DnsmasqSetup(section: 's', servers: [], noResolv: false, port: 0);
      expect(AdGuardDns.state(moved, null, adGuardOnRouter: true, adGuardDnsPort: 53), AdGuardDnsState.adGuardIsMain);
      invalid(AdGuardDns.turnOn(moved, '127.0.0.1#53'));
    });

    test('the writer runs only the DNS check command', () {
      bool ok(String c, List<String> p) => RouterWriter.isAllowedWrite('file', 'exec', {'command': c, 'params': p});
      expect(ok(RouterWriter.dnsCheck.$1, RouterWriter.dnsCheck.$2), isTrue);
      expect(ok('/usr/bin/nslookup', ['evil.example', '1.2.3.4']), isFalse);
    });
  });

  group('find my router', () {
    test('gateway first, then usual addresses, then the /24, never public or own', () {
      final c = RouterDiscovery.candidates(gateway: '192.168.50.1', own: ['192.168.50.23']);
      expect(c.first, '192.168.50.1');
      expect(c.sublist(1, 7), RouterDiscovery.usual);
      expect(c, isNot(contains('192.168.50.23')));
      expect(c.where((x) => x.startsWith('192.168.50.')).length, 253);
      expect(RouterDiscovery.candidates(gateway: '8.8.8.8'), isNot(contains('8.8.8.8')));
    });

    test('recognises LuCI and reads its name', () {
      expect(RouterDiscovery.luciTitle('<html><title>Living-room - LuCI</title>luci</html>'), 'Living-room');
      expect(RouterDiscovery.luciTitle('<title>OpenWrt</title>'), 'OpenWrt');
      expect(RouterDiscovery.luciTitle('<title>Printer</title>'), isNull);
    });

    test('finds routers with a fake network', () async {
      final net = FakeNet(
        {'192.168.1.1:443', '192.168.1.40:80', '192.168.1.50:80'},
        {
          'https://192.168.1.1/cgi-bin/luci/': '<title>Main - LuCI</title> /cgi-bin/luci',
          'http://192.168.1.40/cgi-bin/luci/': '<title>Attic AP | LuCI</title> luci',
          'http://192.168.1.50/cgi-bin/luci/': '<title>Printer</title>',
        },
        ['192.168.1.23'],
      );
      var last = (0, 0);
      final found = await RouterDiscovery(net, gateway: '192.168.1.1').find(onProgress: (a, b) => last = (a, b));
      expect([for (final f in found) f.host], ['192.168.1.1', '192.168.1.40']);
      expect(found.first.isGateway, isTrue);
      expect(found.first.address, 'https://192.168.1.1');
      expect(found.last.name, 'Attic AP');
      expect(found.last.https, isFalse);
      expect(last.$1, last.$2);
      expect(net.knocked.every(RouterDiscovery.isPrivate), isTrue);
    });
  });
}
