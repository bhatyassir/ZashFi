import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/core/ubus/ubus_client.dart';
import 'package:zashfi/feature/alerts/alerts.dart';
import 'package:zashfi/feature/home/home_repository.dart';
import 'package:zashfi/feature/router/router_changes.dart';

/// Fake router that records every call as "object.method args".
class Recorder implements UbusCaller {
  Recorder({this.failOn, this.reachable = true});
  final String? failOn;
  final bool reachable;
  final log = <String>[];
  @override
  Future<Map<String, dynamic>> call(String ubusObject, String method, Map<String, dynamic> args) async {
    log.add('$ubusObject.$method ${jsonEncode(args)}');
    if (failOn != null && '$ubusObject.$method' == failOn) throw UbusRpcError(2, 'invalid argument');
    if (ubusObject == 'system' && !reachable) throw UbusNetworkError(const SocketException('gone'));
    return method == 'add' ? {'section': 'cfg123'} : {};
  }
}

SafeChangeRunner runner(UbusCaller r, {int attempts = 1}) =>
    SafeChangeRunner(RouterWriter(r), probeAttempts: attempts, probeDelay: Duration.zero, delay: (_) async {});

const blockPlan = ChangePlan(
  title: 'Block internet for Tablet?',
  lines: [ChangeLine('Internet', 'Allowed', 'Blocked')],
  ops: [
    UciAdd('firewall', 'rule', {
      'name': 'Block: Tablet',
      'src': 'lan',
      'dest': 'wan',
      'src_mac': 'AA:BB:CC:DD:EE:01',
      'proto': 'all',
      'target': 'REJECT',
      'enabled': '1',
    }),
  ],
  reloadFirewall: true,
);

void main() {
  group('safe changes', () {
    test('nothing is sent without confirmation', () {
      final router = Recorder();
      final controller = ChangeController.withRunner(runner(router));
      controller.request(blockPlan);
      expect(controller.state.value, isA<ChangeConfirming>());
      expect(router.log, isEmpty, reason: 'no call may be made before the user confirms');
      controller.cancel();
      expect(controller.state.value, isA<ChangeIdle>());
      expect(router.log, isEmpty);
    });

    test('a confirmed change is staged, applied with rollback, checked, then kept', () async {
      final router = Recorder();
      final controller = ChangeController.withRunner(runner(router));
      controller.request(blockPlan);
      await controller.confirm();
      expect(router.log.map((l) => l.split(' ').first), ['uci.add', 'uci.apply', 'file.exec', 'system.board', 'uci.confirm']);
      expect(router.log[1], allOf(contains('"rollback":true'), contains('"timeout":120')),
          reason: "apply must use the router's rollback timer");
      expect(router.log[2], allOf(contains('/etc/init.d/firewall'), contains('reload')));
      final s = controller.state.value;
      expect(s is ChangeDone && s.outcome is ChangeKept, isTrue);
    });

    test('if the router cannot be reached the change is not confirmed and the router undoes it', () async {
      final router = Recorder(reachable: false);
      final outcome = await runner(router, attempts: 2).run(blockPlan);
      expect(outcome, isA<ChangeLostConnection>());
      expect(router.log.any((l) => l.startsWith('uci.confirm')), isFalse);
    });

    test('a failed step reverts what was staged and never applies', () async {
      final router = Recorder(failOn: 'uci.set');
      const plan = ChangePlan(title: 'x', lines: [], ops: [
        UciAdd('dhcp', 'host', {'mac': 'AA:BB:CC:DD:EE:01'}),
        UciSet('dhcp', 'cfg9', {'ip': '192.168.1.50'}),
      ]);
      final outcome = await runner(router).run(plan);
      expect(outcome, isA<ChangeFailed>());
      expect(router.log.any((l) => l.startsWith('uci.apply')), isFalse);
      expect(router.log.any((l) => l.startsWith('uci.revert') && l.contains('dhcp')), isTrue);
    });

    test('the writer refuses anything outside its list', () {
      bool ok(String o, String m, Map<String, dynamic> a) => RouterWriter.isAllowedWrite(o, m, a);
      expect(ok('uci', 'set', {'config': 'dhcp', 'section': 'cfg1', 'values': {'ip': '192.168.1.5'}}), isTrue);
      expect(ok('uci', 'apply', {'rollback': true, 'timeout': 120}), isTrue);
      expect(ok('uci', 'apply', {'rollback': false}), isFalse, reason: 'apply without rollback is never allowed');
      expect(ok('uci', 'apply', {'rollback': true, 'timeout': 5}), isFalse);
      expect(ok('uci', 'set', {'config': 'network', 'section': 'lan', 'values': {'ipaddr': '1.2.3.4'}}), isFalse,
          reason: 'configs outside the list');
      expect(ok('uci', 'set', {'config': 'rpcd', 'section': 'x', 'values': <String, dynamic>{}}), isFalse);
      expect(ok('file', 'exec', {'command': '/sbin/reboot', 'params': <String>[]}), isFalse);
      expect(ok('file', 'exec', {'command': '/usr/bin/etherwake', 'params': ['-i', 'br-lan', 'AA:BB:CC:DD:EE:01']}), isTrue);
      expect(ok('file', 'exec', {'command': '/usr/bin/etherwake', 'params': ['-i', 'br-lan', 'AA;rm -rf /']}), isFalse,
          reason: 'wake only takes a MAC address');
      expect(ok('luci', 'setPassword', {}), isFalse);
    });

    test('a command plan runs once without apply or confirm', () async {
      final router = Recorder();
      const plan = ChangePlan(title: 'Wake?', lines: [], ops: [], command: ('/usr/bin/etherwake', ['-i', 'br-lan', 'AA:BB:CC:DD:EE:01']));
      final outcome = await runner(router).run(plan);
      expect(outcome, isA<ChangeKept>());
      expect(router.log.map((l) => l.split(' ').first), ['file.exec']);
    });
  });

  group('alerts', () {
    AlertSnapshot snap(bool up, [Map<String, String> devices = const {}]) => AlertSnapshot(internetUp: up, devices: devices);

    test('the first check only learns what is there', () {
      final (alerts, memory) = AlertRules.evaluate(null, snap(true, {'AA:01': 'Phone'}));
      expect(alerts, isEmpty);
      expect(memory.knownMacs, {'AA:01'});
      expect(memory.internetUp, isTrue);
    });

    test('a new device alerts once', () {
      final m0 = AlertRules.evaluate(null, snap(true, {'AA:01': 'Phone'})).$2;
      final (a1, m1) = AlertRules.evaluate(m0, snap(true, {'AA:01': 'Phone', 'BB:02': 'Laptop'}));
      expect(a1, [const NewDeviceAlert('BB:02', 'Laptop')]);
      final (a2, _) = AlertRules.evaluate(m1, snap(true, {'AA:01': 'Phone', 'BB:02': 'Laptop'}));
      expect(a2, isEmpty, reason: 'same device again: no alert');
    });

    test('many new devices become one alert', () {
      final m0 = AlertRules.evaluate(null, snap(true)).$2;
      final (a, _) = AlertRules.evaluate(m0, snap(true, {for (var i = 1; i <= 7; i++) 'CC:0$i': 'Device $i'}));
      expect(a, [const NewDevicesAlert(7)]);
    });

    test('internet down and back alert on the change only', () {
      final m0 = AlertRules.evaluate(null, snap(true)).$2;
      final (a1, m1) = AlertRules.evaluate(m0, snap(false));
      expect(a1.single, isA<InternetDownAlert>());
      final (a2, m2) = AlertRules.evaluate(m1, snap(false));
      expect(a2, isEmpty, reason: 'still down: no repeat');
      final (a3, _) = AlertRules.evaluate(m2, snap(true));
      expect(a3.single, isA<InternetBackAlert>());
    });

    test('alert text never carries addresses or secrets', () {
      final texts = [const NewDeviceAlert('BB:02', 'Laptop'), const NewDevicesAlert(3), const InternetDownAlert(), const InternetBackAlert()]
          .map((a) => AlertRules.text(a, 'Home'))
          .toList();
      for (final (title, body) in texts) {
        expect(title.trim().isNotEmpty && body.trim().isNotEmpty, isTrue);
        expect(RegExp(r'\d+\.\d+\.\d+\.\d+').hasMatch(title + body), isFalse, reason: 'no IP addresses in notifications');
      }
      expect(texts[0].$2, contains('Laptop'));
    });

    test('memory round trips through text', () {
      const m = AlertMemory({'AA:01', 'BB:02'}, false);
      expect(AlertMemory.decode(m.encode()), m);
      expect(AlertMemory.decode('garbage'), isNull);
    });

    test('the manifest asks for notifications', () {
      expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(), contains('android.permission.POST_NOTIFICATIONS'));
    });
  });
}
