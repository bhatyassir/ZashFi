import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/feature/devices/devices.dart';
import 'package:zashfi/feature/devices/ui/device_layouts.dart';
import 'package:zashfi/feature/router/bandwidth_meter.dart';
import 'package:zashfi/feature/router/feature_mappers.dart';
import 'package:zashfi/feature/router/feature_models.dart';
import 'package:zashfi/feature/router/router_reader.dart';

const tv = 'FE:E5:E5:07:49:BF';
const repeater = '10:22:33:44:55:66';
const phone = 'AA:BB:CC:00:00:01';

ConntrackFlow flow(String src, String dst, int up, int down) => ConntrackFlow(
    l3: src.contains(':') ? 'ipv6' : 'ipv4',
    proto: 'tcp',
    origSrc: src,
    origDst: dst,
    origSport: '50000',
    origDport: '443',
    origBytes: up,
    replySrc: dst,
    replyDst: src,
    replyBytes: down);

void main() {
  final leases = {
    'dhcp_leases': [
      {'macaddr': tv.toLowerCase(), 'ipaddr': '192.168.1.125', 'hostname': 'MiTV'},
      {'macaddr': phone, 'ipaddr': '192.168.1.60', 'hostname': 'Phone'},
    ]
  };
  // The repeater shows its own hardware address for the phone behind it.
  final hints = {
    tv: {'ipaddrs': ['192.168.1.125'], 'ip6addrs': <String>[]},
    repeater: {'ipaddrs': ['192.168.1.60', '192.168.1.2'], 'ip6addrs': <String>[]},
  };
  const nets = ['192.168.1.1/24', '2401:4900:1c00:aa00::/64'];

  group('live traffic', () {
    test('IPv6 traffic is credited to the device through the neighbour table', () {
      final neigh = Neighbour.parse('''
192.168.1.125 dev br-lan lladdr fe:e5:e5:07:49:bf REACHABLE
2401:4900:1c00:aa00:1234:5678:9abc:def0 dev br-lan lladdr fe:e5:e5:07:49:bf STALE
fe80::1 dev br-lan lladdr fe:e5:e5:07:49:bf STALE
192.168.1.99 dev br-lan  FAILED
''');
      expect(neigh.length, 3);
      expect(neigh.first.recent, isTrue);
      final hosts = HostIndex.build(
          hints: hints, leases: leases, neighbours: neigh, routerAddresses: {'192.168.1.1'}, homeNets: nets);
      const v6 = '2401:4900:1c00:aa00:1234:5678:9abc:def0';
      final before = [flow(v6, '2404:6800::1', 0, 0), flow('192.168.1.125', '142.250.1.1', 0, 0)];
      final after = [flow(v6, '2404:6800::1', 1000, 9000), flow('192.168.1.125', '142.250.1.1', 0, 1000)];
      final usage = BandwidthMeter.usage(before, after, 1, hosts);
      expect(usage.devices.single.mac, tv);
      expect(usage.devices.single.downBytesPerSec, 10000);
      expect(usage.devices.single.name, 'MiTV');
    });

    test('IPv6 in the home range counts even when the router has no name for it', () {
      final hosts = HostIndex.build(
          hints: const {}, leases: const {}, neighbours: const [], routerAddresses: const {}, homeNets: nets);
      expect(hosts.isDevice('2401:4900:1c00:aa00::55'), isTrue);
      expect(hosts.isDevice('2404:6800::1'), isFalse);
    });

    test('a lease wins over the repeater for an IPv4 address', () {
      final hosts = HostIndex.build(
          hints: hints, leases: leases, neighbours: const [], routerAddresses: const {}, homeNets: nets);
      expect(hosts.host('192.168.1.60')?.mac, phone);
      expect(hosts.host('192.168.1.60')?.name, 'Phone');
      expect(hosts.host('192.168.1.2')?.mac, repeater);
    });

    test('several leases on one hardware address are counted per address', () {
      final shared = {
        'dhcp_leases': [
          {'macaddr': repeater, 'ipaddr': '192.168.1.70', 'hostname': 'Laptop'},
          {'macaddr': repeater, 'ipaddr': '192.168.1.71', 'hostname': 'Tablet'},
        ]
      };
      final hosts = HostIndex.build(
          hints: const {}, leases: shared, neighbours: const [], routerAddresses: const {}, homeNets: nets);
      expect(hosts.host('192.168.1.70')?.mac, isNull);
      expect(hosts.host('192.168.1.71')?.name, 'Tablet');
    });

    test('the combined reading adds IPv4 and IPv6 under the hardware address', () {
      final neigh = Neighbour.parse('2401:4900:1c00:aa00::9 dev br-lan lladdr fe:e5:e5:07:49:bf REACHABLE');
      final hosts = HostIndex.build(
          hints: hints, leases: leases, neighbours: neigh, routerAddresses: const {}, homeNets: nets);
      Map<String, Object?> c(String l3, String src, int bytes) =>
          {'layer3': l3, 'layer4': 'tcp', 'src': src, 'sport': '1', 'dst': 'x', 'dport': '443', 'bytes': bytes};
      final first = {'result': [c('ipv6', '2401:4900:1c00:aa00::9', 0), c('ipv4', '192.168.1.125', 0)]};
      final second = {'result': [c('ipv6', '2401:4900:1c00:aa00::9', 3000), c('ipv4', '192.168.1.125', 1000)]};
      final view = FeatureMappers.bandwidth(first, second, 1, hosts);
      expect(view.combinedTraffic, {tv: 4000});
      const device = Device(tv, 'MiTV', '192.168.1.125', true, Connection.wired, null, false);
      expect(device.combinedRate(const [device], view), 4000);
    });

    test('a cut-off last line of the connection table is dropped', () {
      expect(Conntrack.completeLines('a\nb\nhalf'), 'a\nb\n');
      expect(Conntrack.completeLines('a\n'), 'a\n');
    });

    test('the new read-only commands are allowed by the app and the permission file', () {
      for (final (cmd, params) in [
        ...RouterReader.conntrackReads,
        ...RouterReader.neighbourReads,
        ...RouterReader.bridgeReads
      ]) {
        expect(RouterReader.isExecRead(cmd, params), isTrue);
      }
    });
  });

  group('devices', () {
    test('the repeater does not take the address leased to the phone behind it', () {
      final list = DevicesParsers.merge(hints, leases, const {}, true, null, null);
      final rep = list.devices.firstWhere((d) => d.mac == repeater);
      expect(rep.ip, '192.168.1.2');
      expect(list.devices.firstWhere((d) => d.mac == phone).uniqueOnlineIp(list.devices), '192.168.1.60');
    });

    test('without a bridge table, devices off Wi-Fi are "Cable or another router"', () {
      final list = DevicesParsers.merge(hints, leases, const {}, true, null, null);
      expect(list.devices.firstWhere((d) => d.mac == tv).connection.label, 'Cable or another router');
    });

    test('a cable port with several devices is another router or switch', () {
      final cable = DevicesParsers.cableFromBridge('''
fe:e5:e5:07:49:bf dev lan1 master br-lan
10:22:33:44:55:66 dev lan2 master br-lan
aa:bb:cc:00:00:01 dev lan2 master br-lan
aa:bb:cc:00:00:09 dev phy0-ap0 master br-lan
33:33:00:00:00:01 dev lan2 self permanent
d4:00:00:00:00:01 dev lan3 master br-lan permanent
''', {'phy0-ap0'}, const {});
      expect(cable, {
        tv: Connection.wired,
        repeater: Connection.viaAccessPoint,
        phone: Connection.viaAccessPoint,
      });
      final list = DevicesParsers.merge(hints, leases, const {}, true, null, null, cableByMac: cable);
      expect(list.devices.firstWhere((d) => d.mac == phone).connection.label, 'Another router or switch');
    });

    test('one port for every cable device tells nothing', () {
      expect(DevicesParsers.cableFromBridge('fe:e5:e5:07:49:bf dev eth0.1 master br-lan\n', const {}, const {}), isNull);
    });

    test('an idle device that answered the router recently is active now', () {
      final list = DevicesParsers.merge(hints, leases, const {}, true, null, null).copyWith(recentMacs: {phone});
      const view = FeatureView(summary: '', combinedTraffic: {});
      final active = activeMacs(list, view)!;
      expect(active, contains(phone));
      expect(active, isNot(contains(tv)));
    });
  });
}
