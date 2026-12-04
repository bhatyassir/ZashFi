import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/feature/home/home_repository.dart';
import 'package:zashfi/feature/router/phase3.dart';
import 'package:zashfi/feature/router/router_changes.dart';
import 'package:zashfi/feature/router/router_reader.dart';
import 'package:zashfi/feature/routers/router_discovery.dart';
import 'package:zashfi/feature/routers/router_setup.dart';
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

/// A router that answers `fw4 check` with [checkCode] and remembers file writes.
class FileRouter implements UbusCaller {
  FileRouter({required this.checkCode});
  final int checkCode;
  final log = <String>[];
  final written = <String>[];
  @override
  Future<Map<String, dynamic>> call(String ubusObject, String method, Map<String, dynamic> args) async {
    log.add('$ubusObject.$method ${jsonEncode(args)}');
    if (ubusObject == 'file' && method == 'write') written.add(args['data'] as String);
    if (ubusObject == 'file' && method == 'exec' && args['command'] == '/sbin/fw4') return {'code': checkCode};
    return {};
  }
}

class FakeShell implements SetupShell {
  FakeShell(this.codes);
  final Map<String, int> codes;
  final ran = <String>[];
  String? received;
  bool closed = false;
  @override
  Future<(int, String)> run(String command, {Uint8List? stdin}) async {
    ran.add(command);
    if (stdin != null) received = utf8.decode(stdin);
    return (codes[command] ?? 0, '');
  }

  @override
  Future<void> close() async => closed = true;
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
    final file = SpeedLimits.render(const [
      SpeedLimit(mac: tv, ip: '192.168.1.20', name: 'Smart TV', downMbps: 10, upMbps: 5),
    ]);

    test('the rules file reads back exactly', () {
      final s = SpeedLimits.parse(file, uci({'d': {'.type': 'defaults', 'flow_offloading': '1'}}));
      expect(s.supported, isTrue);
      expect(s.offloading, isTrue);
      expect(s.firewallDefaults, 'd');
      final l = s.forMac(tv.toLowerCase())!;
      expect(l.downMbps, closeTo(10, 0.01));
      expect(l.upMbps, closeTo(5, 0.01));
      expect(l.ip, '192.168.1.20');
      expect(l.name, 'Smart-TV');
      expect(SpeedLimits.isOwnFile(file), isTrue);
      expect(file, contains('limit zashfi_d1_down {\n\trate over 1250 kbytes/second burst 1250 kbytes\n}'));
      expect(file, contains('ether saddr aa:bb:cc:00:00:02 update @zashfi_d1_v6 { ip6 saddr } limit name "zashfi_d1_up" drop'));
      expect(file, contains('ip6 daddr @zashfi_d1_v6 limit name "zashfi_d1_down" drop'));
      expect(SpeedLimits.parse(null, null).limits, isEmpty);
    });

    test('a new limit rewrites the file with every device', () {
      final s = SpeedLimits.parse(file, null);
      final plan = ready(SpeedLimits.set(s, phone, 'Pixel phone', ip: '192.168.1.42', downMbps: 2, upMbps: 2));
      expect(plan.ops, isEmpty);
      final w = plan.fileWrite!;
      expect(w.path, SpeedLimits.path);
      expect(w.previous, file);
      final after = SpeedLimits.parseFile(w.content);
      expect([for (final l in after) l.mac], [phone, tv]);
      expect(SpeedLimits.isOwnFile(w.content), isTrue);
      expect(RouterWriter.isAllowedWrite('file', 'write', {'path': w.path, 'data': w.content}), isTrue);
    });

    test('changing and removing keep the other devices', () {
      final s = SpeedLimits.parse(SpeedLimits.render(const [
        SpeedLimit(mac: tv, downMbps: 10, upMbps: 10),
        SpeedLimit(mac: phone, downMbps: 5, upMbps: 5),
      ]), null);
      final change = ready(SpeedLimits.set(s, tv, 'TV', downMbps: 25, upMbps: 25));
      expect(SpeedLimits.parseFile(change.fileWrite!.content).firstWhere((l) => l.mac == tv).downMbps, 25);
      final clear = ready(SpeedLimits.clear(s, tv, 'TV'));
      expect([for (final l in SpeedLimits.parseFile(clear.fileWrite!.content)) l.mac], [phone]);
      final last = ready(SpeedLimits.clear(SpeedLimits.parse(SpeedLimits.render(const [SpeedLimit(mac: tv, downMbps: 1)]), null), tv, 'TV'));
      expect(last.fileWrite!.content, isNot(contains('chain')));
    });

    test('refuses nonsense', () {
      final s = SpeedLimits.parse(file, null);
      invalid(SpeedLimits.set(s, phone, 'x', downMbps: 0.1, upMbps: 0.1));
      invalid(SpeedLimits.set(s, phone, 'x', downMbps: 5000, upMbps: 5000));
      invalid(SpeedLimits.set(s, 'not-a-mac', 'x', downMbps: 5, upMbps: 5));
      invalid(SpeedLimits.set(SpeedLimitState.unsupported, phone, 'x', downMbps: 5));
      invalid(SpeedLimits.clear(s, phone, 'x'));
      // A public or odd address is never written into the rules.
      final odd = ready(SpeedLimits.set(s, phone, 'x', ip: '8.8.8.8; drop', downMbps: 5));
      expect(odd.fileWrite!.content, isNot(contains('8.8.8.8')));
    });

    test('the writer only writes the app\'s own file', () {
      bool write(String path, String data) => RouterWriter.isAllowedWrite('file', 'write', {'path': path, 'data': data});
      expect(write(SpeedLimits.path, file), isTrue);
      expect(write('/etc/nftables.d/other.nft', file), isFalse);
      expect(write(SpeedLimits.path, '$file\nchain evil { type filter hook input priority 0; policy drop; }\n'), isFalse);
      expect(write(SpeedLimits.path, file.replaceAll('drop', 'accept')), isFalse);
      bool exec(String c, List<String> p) => RouterWriter.isAllowedWrite('file', 'exec', {'command': c, 'params': p});
      expect(exec('/sbin/fw4', ['check']), isTrue);
      expect(exec('/sbin/fw4', ['flush']), isFalse);
    });

    test('the router permission list is read for the rules file', () {
      final old = Capabilities.parse({
        'file': {'/usr/bin/nslookup *': ['exec']},
      });
      expect(old.file(SpeedLimits.path, 'write'), isFalse);
      final updated = Capabilities.parse({
        'file': {
          SpeedLimits.path: ['read', 'write'],
          '/sbin/fw4 check': ['exec'],
        },
      });
      expect(updated.file(SpeedLimits.path, 'write'), isTrue);
      expect(updated.file('/sbin/fw4 check', 'exec'), isTrue);
    });

    test('offloading can only be turned off', () {
      final s = SpeedLimits.parse(null, uci({'d': {'.type': 'defaults', 'flow_offloading': '1', 'flow_offloading_hw': '1'}}));
      final plan = ready(SpeedLimits.turnOffOffloading(s));
      expect(plan.reloadFirewall, isTrue);
      expectAllowed(plan);
      expect(RouterWriter.isAllowedWrite('uci', 'set', {'config': 'firewall', 'section': 'd', 'values': {'flow_offloading': '1'}}),
          isFalse);
    });

    test('a file the firewall refuses is put back', () async {
      final router = FileRouter(checkCode: 1);
      final plan = ready(SpeedLimits.set(SpeedLimits.parse(file, null), phone, 'Phone', downMbps: 5, upMbps: 5));
      final outcome = await SafeChangeRunner(RouterWriter(router), probeAttempts: 1, probeDelay: Duration.zero).run(plan);
      expect(outcome, isA<ChangeFailed>());
      expect(router.written.last, file);
      expect(router.log.any((l) => l.contains('/etc/init.d/firewall')), isFalse);
    });

    test('an accepted file reloads the firewall', () async {
      final router = FileRouter(checkCode: 0);
      final plan = ready(SpeedLimits.set(SpeedLimits.parse(null, null), phone, 'Phone', downMbps: 5, upMbps: 5));
      final outcome = await SafeChangeRunner(RouterWriter(router), probeAttempts: 1, probeDelay: Duration.zero).run(plan);
      expect(outcome, isA<ChangeKept>());
      expect(router.written.single, plan.fileWrite!.content);
      expect(router.log.any((l) => l.contains('/etc/init.d/firewall')), isTrue);
      expect(router.log.any((l) => l.startsWith('uci.apply')), isFalse);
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
      // Newer LuCI themes name the page after the router: "<name> | Overview".
      expect(RouterDiscovery.luciTitle('<title>OpenWrt | Overview</title>'), 'OpenWrt');
      expect(RouterDiscovery.luciTitle('<title>JioRouter - Overview - LuCI</title>'), 'JioRouter');
      expect(RouterDiscovery.luciTitle('<title>Main-Router | Login</title> luci'), 'Main-Router');
      expect(RouterDiscovery.luciTitle('<title>Overview - LuCI</title> luci'), 'Overview');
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

  group('one-tap router setup', () {
    final acl = File('docs/router/shaazifi.json').readAsStringSync();

    test('installs the shipped permission file with three fixed commands', () async {
      expect(RouterSetup.isValidAcl(acl), isTrue);
      expect(acl, contains(SpeedLimits.path));
      final shell = FakeShell({});
      expect(await RouterSetup.install(shell, acl), isA<SetupDone>());
      expect(shell.ran, [RouterSetup.writeCommand, RouterSetup.checkCommand, RouterSetup.reloadCommand]);
      expect(shell.received, acl);
      expect(shell.closed, isTrue);
    });

    test('a file the router cannot read is removed, not installed', () async {
      final shell = FakeShell({RouterSetup.checkCommand: 1});
      expect(await RouterSetup.install(shell, acl), isA<SetupFailed>());
      expect(shell.ran, [RouterSetup.writeCommand, RouterSetup.checkCommand, RouterSetup.cleanupCommand]);
    });

    test('refuses anything but the app\'s own file', () async {
      final shell = FakeShell({});
      expect(await RouterSetup.install(shell, '{"evil": {}}'), isA<SetupFailed>());
      expect(shell.ran, isEmpty);
    });
  });

  group('router identity for one-tap setup', () {
    test('trusted the first time and when it matches, refused when it changed', () {
      final id = SshSetupShell.keyId('ssh-ed25519', [0x0a, 0xff, 0x01]);
      expect(id, 'ssh-ed25519 0a:ff:01');
      expect(SshSetupShell.keyId('ssh-ed25519', 'SHA256:abc+/='.codeUnits), 'ssh-ed25519 SHA256:abc+/=');
      expect(SshSetupShell.trust(null, id), isTrue);
      expect(SshSetupShell.trust('', id), isTrue);
      expect(SshSetupShell.trust(id, id), isTrue);
      expect(SshSetupShell.trust('ssh-ed25519 00:00:00', id), isFalse);
    });
  });
}
