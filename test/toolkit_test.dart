import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/core/net/guarded_http.dart';
import 'package:zashfi/core/net/trust_store.dart';
import 'package:zashfi/core/util/json.dart' show JsonMap;
import 'package:zashfi/feature/home/home_repository.dart';
import 'package:zashfi/feature/router/router_changes.dart';
import 'package:zashfi/feature/router/router_reader.dart';
import 'package:zashfi/feature/router/wifi_radio.dart';
import 'package:zashfi/feature/toolkit/backup_store.dart';
import 'package:zashfi/feature/toolkit/channel_advisor.dart';
import 'package:zashfi/feature/toolkit/packages.dart';
import 'package:zashfi/feature/toolkit/router_toolbox.dart';
import 'package:zashfi/feature/toolkit/speed_test.dart';
import 'package:zashfi/feature/toolkit/ui/app_store_screen.dart';

RadioInfo radio(String band, String channel, List<int> channels) => RadioInfo(
    id: 'radio0', band: band, channel: channel, htmode: 'HE20', country: 'IN', txpower: null,
    htmodes: const ['HE20', 'HE40'], channels: channels, powers: const []);

ScanEntry net(int channel, int signal, [String ssid = 'n']) =>
    ScanEntry(ssid, '02:00:00:00:${channel.toRadixString(16).padLeft(2, '0')}:${(-signal).toRadixString(16)}', channel, signal, 'WPA2', 'psk2');

/// Records requests and answers from a script, so nothing touches the network.
class FakeHttp extends GuardedHttp {
  FakeHttp(this.answer) : super(TrustStore());
  final HttpResult Function(String method, Uri url, List<int>? body, String? contentType) answer;
  final List<(Uri, String, String?)> sent = [];

  @override
  Future<HttpResult> send(String method, Uri url,
      {Map<String, String> headers = const {}, List<int>? body, String? contentType, Duration? timeout}) async {
    sent.add((url, body == null ? '' : latin1.decode(body), contentType));
    return answer(method, url, body, contentType);
  }
}

HttpResult reply(int code, List<int> body) => HttpResult(code, '', const {}, body, Uri.parse('http://192.0.2.1/'));

class FakeCaller implements UbusCaller {
  final List<(String, String, JsonMap)> calls = [];
  JsonMap Function(String, String, JsonMap) answer = (_, _, _) => {'code': 0, 'stdout': ''};
  @override
  Future<JsonMap> call(String ubusObject, String method, JsonMap args) async {
    calls.add((ubusObject, method, args));
    return answer(ubusObject, method, args);
  }
}

final gzip = [0x1f, 0x8b, ...List.filled(30, 0)];

void main() {
  group('channel advisor', () {
    test('2.4 GHz picks the clean channel nobody is on', () {
      final a = ChannelAdvisor.advise(radio('2g', '6', List.generate(13, (i) => i + 1)),
          [net(6, -45), net(6, -60), net(1, -70), net(4, -75)])!;
      expect(a.scores.map((s) => s.channel), [1, 6, 11]);
      expect(a.best.channel, 11);
      expect(a.current?.channel, 6);
      expect(a.worthChanging, isTrue);
      expect(a.headline, contains('Channel 11'));
    });

    test('a channel that is already quiet is left alone', () {
      final a = ChannelAdvisor.advise(radio('2g', '11', [1, 6, 11]), [net(1, -50), net(6, -55)])!;
      expect(a.best.channel, 11);
      expect(a.worthChanging, isFalse);
      expect(a.headline, contains('already'));
    });

    test('a small gain is not worth a Wi-Fi restart', () {
      final a = ChannelAdvisor.advise(radio('2g', '1', [1, 6, 11]), [net(1, -92), net(6, -95), net(11, -94)])!;
      expect(a.worthChanging, isFalse);
    });

    test('5 GHz counts wide neighbours in the same 80 MHz block and avoids radar channels on a tie', () {
      final r = radio('5g', 'auto', [36, 40, 44, 48, 52, 56, 149, 153]);
      final a = ChannelAdvisor.advise(r, [net(36, -50), net(149, -55)])!;
      final by = {for (final s in a.scores) s.channel: s};
      expect(by[36]!.load, greaterThan(by[40]!.load));
      expect(by[40]!.load, greaterThan(0));
      expect(by[52]!.dfs, isTrue);
      expect(a.best.channel, isNot(anyOf(36, 40, 44, 48, 149, 153)));
      expect(a.best.dfs, isTrue, reason: 'only the radar block is free here');
      final clean = ChannelAdvisor.advise(radio('5g', 'auto', [36, 40, 52]), const [])!;
      expect(clean.best.channel, 36);
    });

    test('the switch is a normal confirm-and-undo radio change of the channel only', () {
      final a = ChannelAdvisor.advise(radio('2g', '6', [1, 6, 11]), [net(6, -45)])!;
      final plan = (a.plan() as PlanReady).plan;
      expect(plan.lines.single.label, 'Channel');
      expect(plan.lines.single.after, '1');
      expect(plan.longWait, isTrue);
    });

    test('networks from another band in the scan are ignored', () {
      final a = ChannelAdvisor.advise(radio('2g', '6', [1, 6, 11]), [net(36, -40)])!;
      expect(a.networksHeard, 0);
    });
  });

  group('speed test', () {
    test('rate meter: live speed over the last second, result after the warm-up', () {
      final m = RateMeter();
      for (var t = 0; t <= 3000; t += 100) {
        // 1.25 MB per second = 10 Mbps, with a slow first second.
        m.add(t, t < 1000 ? t * 500 : 500000 + (t - 1000) * 1250);
      }
      expect(m.liveMbps, closeTo(10, 0.01));
      expect(m.resultMbps, closeTo(10, 0.01));
    });

    test('ping stats: median and mean change', () {
      final (median, jitter) = pingStats([10, 14, 12, 30]);
      expect(median, 13);
      expect(jitter, closeTo((4 + 2 + 18) / 3, 1e-9));
    });

    test('a run goes ping, download, upload, done', () async {
      final phases = <SpeedPhase>[];
      final result = await SpeedTest(_FakeTransport(),
              phaseTime: const Duration(milliseconds: 600), tick: const Duration(milliseconds: 50), pings: 3)
          .run((s) => phases.add(s.phase));
      expect(result.phase, SpeedPhase.done);
      expect(phases.toSet(), containsAll([SpeedPhase.ping, SpeedPhase.download, SpeedPhase.upload, SpeedPhase.done]));
      expect(result.pingMs, 20);
      expect(result.downloadMbps, greaterThan(0));
      expect(result.uploadMbps, greaterThan(0));
      expect(result.downloadTrace, isNotEmpty);
    });

    test('no connection ends in a plain message', () async {
      final result = await SpeedTest(_FakeTransport(fail: true), pings: 1).run((_) {});
      expect(result.phase, SpeedPhase.failed);
      expect(result.error, contains("Can't reach"));
    });

    test('verdicts read in plain words', () {
      expect(speedVerdict(300), startsWith('Very fast'));
      expect(speedVerdict(3), startsWith('Slow'));
      expect(mbpsText(123.4), '123');
      expect(mbpsText(9.876), '9.88');
    });
  });

  group('packages', () {
    test('opkg status: installed only, user flag, continuation lines', () {
      const status = 'Package: nlbwmon\nVersion: 2024.02.21-r1\nStatus: install user installed\n'
          'Installed-Size: 40000\nDescription: Lightweight\n traffic accounting\n\n'
          'Package: oldthing\nVersion: 1\nStatus: deinstall hold not-installed\n\n'
          'Package: base-files\nVersion: 1667\nEssential: yes\nStatus: install ok installed\n';
      final p = PackageParsers.parse(status);
      expect(p.keys, ['nlbwmon', 'base-files']);
      expect(p['nlbwmon']!.user, isTrue);
      expect(p['nlbwmon']!.description, 'Lightweight\ntraffic accounting');
      expect(p['base-files']!.essential, isTrue);
    });

    test('opkg feed list and apk JSON', () {
      final feed = PackageParsers.parse('Package: iperf3\nVersion: 3.18-r1\nDepends: libc, libiperf3\nSize: 40000\n'
          'Description: Bandwidth tool\n');
      expect(feed['iperf3']!.size, 40000);
      expect(feed['iperf3']!.depends, ['libc', 'libiperf3']);
      final apk = PackageParsers.parse(jsonEncode([
        {'name': 'tailscale', 'version': '1.82.0-r1', 'file-size': 9200000, 'depends': ['libc', 'so:libc.so.6', 'kmod-tun (>= 6)']},
      ]));
      expect(apk['tailscale']!.version, '1.82.0-r1');
      expect(apk['tailscale']!.size, 9200000);
      expect(apk['tailscale']!.depends, ['libc', 'kmod-tun']);
      expect(PackageParsers.parse('[not json'), isEmpty);
    });

    test('versions compare by number', () {
      expect(compareVersions('1.10.0-r1', '1.9.9-r9'), greaterThan(0));
      expect(compareVersions('2024.02.21-r2', '2024.02.21-r1'), greaterThan(0));
      expect(compareVersions('1.0', '1.0'), 0);
      expect(compareVersions('1.0', '1.0.1'), lessThan(0));
    });

    test('store state: status, updates, what an install adds, search order', () {
      PackageInfo p(String n, String v, [int? s]) => PackageInfo(name: n, version: v, size: s, description: '$n tool');
      final s = StoreState(
        {'nlbwmon': p('nlbwmon', '1.0'), 'tailscale': p('tailscale', '1.80')},
        {
          'nlbwmon': p('nlbwmon', '1.0', 10),
          'luci-app-nlbwmon': p('luci-app-nlbwmon', '2', 5),
          'tailscale': p('tailscale', '1.82', 9),
          'sqm-scripts': p('sqm-scripts', '1', 3),
          'luci-app-sqm': p('luci-app-sqm', '1', 4),
          'tailscale-extra': p('tailscale-extra', '1', 1),
        },
      );
      expect(s.statusOf(StoreCatalogue.byId('nlbwmon')!), AppStatus.installed);
      expect(s.statusOf(StoreCatalogue.byId('tailscale')!), AppStatus.updatable);
      expect(s.statusOf(StoreCatalogue.byId('sqm')!), AppStatus.available);
      expect(s.statusOf(StoreCatalogue.byId('adguardhome')!), AppStatus.unavailable);
      expect(s.toInstall(StoreCatalogue.byId('nlbwmon')!), ['luci-app-nlbwmon']);
      expect(s.downloadSize(StoreCatalogue.byId('sqm')!), 7);
      expect(s.updates.map((p) => p.name), ['tailscale']);
      expect(s.search('tailscale').map((p) => p.name), ['tailscale', 'tailscale-extra']);
      expect(s.search('t'), isEmpty);
    });

    test('the store never offers to remove what the router needs', () {
      bool prot(String n, {bool essential = false}) =>
          ProtectedPackages.isProtected(PackageInfo(name: n, version: '1', essential: essential));
      expect(prot('dropbear'), isTrue);
      expect(prot('kmod-usb-storage'), isTrue);
      expect(prot('luci-app-package-manager'), isTrue);
      expect(prot('anything', essential: true), isTrue);
      expect(prot('adguardhome'), isFalse);
    });

    test('every catalogue entry has unique, well-formed package names', () {
      final ids = StoreCatalogue.apps.map((a) => a.id).toSet();
      expect(ids.length, StoreCatalogue.apps.length);
      for (final a in StoreCatalogue.apps) {
        for (final p in a.packages) {
          expect(RouterToolbox.packageName.hasMatch(p), isTrue, reason: p);
        }
      }
    });
  });

  group('router toolbox allowlist', () {
    const tool = '/usr/libexec/package-manager-call';
    test('package tool: only its own actions with plain package names', () {
      expect(RouterToolbox.isAllowedCgiExec(tool, ['list-installed']), isTrue);
      expect(RouterToolbox.isAllowedCgiExec('/usr/libexec/opkg-call', ['update']), isTrue);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['install', 'adguardhome', 'luci-app-sqm']), isTrue);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['remove', '--autoremove', 'iperf3']), isTrue);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['install', '--autoremove', 'iperf3']), isFalse);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['install']), isFalse);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['install', 'x;reboot']), isFalse);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['install', '--force-depends']), isFalse);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['install', 'a b']), isFalse);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['list-installed', 'extra']), isFalse);
      expect(RouterToolbox.isAllowedCgiExec('/bin/sh', ['-c', 'reboot']), isFalse);
      expect(RouterToolbox.isAllowedCgiExec(tool, ['purge', 'x']), isFalse);
    });

    test('ubus exec: only the restore steps on the fixed upload path', () {
      expect(RouterToolbox.isAllowedUbusExec('/bin/tar', ['-tzf', '/tmp/backup.tar.gz']), isTrue);
      expect(RouterToolbox.isAllowedUbusExec('/sbin/sysupgrade', ['--restore-backup', '/tmp/backup.tar.gz']), isTrue);
      expect(RouterToolbox.isAllowedUbusExec('/sbin/reboot', []), isTrue);
      expect(RouterToolbox.isAllowedUbusExec('/bin/tar', ['-tzf', '/etc/shadow']), isFalse);
      expect(RouterToolbox.isAllowedUbusExec('/sbin/sysupgrade', ['/tmp/firmware.bin']), isFalse);
      expect(RouterToolbox.isAllowedUbusExec('/sbin/firstboot', ['-r', '-y']), isFalse);
    });
  });

  group('router toolbox calls', () {
    test('backup posts the session to cgi-backup and keeps the archive', () async {
      final http = FakeHttp((_, _, _, _) => reply(200, gzip));
      final box = RouterToolbox(http, 'https://192.0.2.1', () => 'tok123', FakeCaller());
      expect(await box.downloadBackup(), gzip);
      expect(http.sent.single.$1.toString(), 'https://192.0.2.1/cgi-bin/cgi-backup');
      expect(http.sent.single.$2, 'sessionid=tok123');
    });

    test('a refused or non-archive backup is reported, not saved', () async {
      final refused = RouterToolbox(FakeHttp((_, _, _, _) => reply(403, [])), 'http://192.0.2.1', () => 't', FakeCaller());
      await expectLater(refused.downloadBackup(), throwsA(isA<FeatureNotPermitted>()));
      final html = RouterToolbox(FakeHttp((_, _, _, _) => reply(200, utf8.encode('<html>'))), 'http://192.0.2.1', () => 't', FakeCaller());
      await expectLater(html.downloadBackup(), throwsA(isA<FormatException>()));
    });

    test('restore uploads to the fixed path, then the router lists and applies it', () async {
      final http = FakeHttp((_, _, _, _) => reply(200, []));
      final caller = FakeCaller()
        ..answer = (o, m, a) => {'code': 0, 'stdout': a['command'] == '/bin/tar' ? 'etc/config/wireless\netc/config/network\n' : ''};
      final box = RouterToolbox(http, 'http://192.0.2.1', () => 't', caller);
      await box.uploadBackup(gzip);
      expect(http.sent.single.$1.path, '/cgi-bin/cgi-upload');
      expect(http.sent.single.$2, contains('name="filename"\r\n\r\n/tmp/backup.tar.gz'));
      expect(http.sent.single.$3, startsWith('multipart/form-data; boundary='));
      expect(await box.listUploadedBackup(), ['etc/config/wireless', 'etc/config/network']);
      await box.applyUploadedBackup();
      expect(caller.calls.last.$3, {'command': '/sbin/sysupgrade', 'params': ['--restore-backup', '/tmp/backup.tar.gz']});
      await expectLater(box.uploadBackup(utf8.encode('not an archive at all, no')), throwsA(isA<FormatException>()));
    });

    test('packages: falls back to the older helper and escapes the command like LuCI', () async {
      final http = FakeHttp((_, url, body, _) {
        final form = Uri.splitQueryString(latin1.decode(body!));
        if (form['command']!.startsWith('/usr/libexec/package-manager-call')) return reply(404, []);
        if (form['command']!.endsWith('list-installed')) return reply(200, utf8.encode('Package: a\nVersion: 1\n'));
        return reply(200, utf8.encode('{"code":0,"stdout":"Installing iperf3"}'));
      });
      final box = RouterToolbox(http, 'http://192.0.2.1', () => 's', FakeCaller());
      expect(await box.packageTool(), '/usr/libexec/opkg-call');
      final run = await box.install(['iperf3']);
      expect(run.ok, isTrue);
      expect(run.log, 'Installing iperf3');
      final last = Uri.splitQueryString(http.sent.last.$2);
      expect(last['command'], '/usr/libexec/opkg-call install iperf3');
      expect(last['sessionid'], 's');
      // opkg-call has no "upgrade": installing upgrades there.
      await box.upgrade(['iperf3']);
      expect(Uri.splitQueryString(http.sent.last.$2)['command'], '/usr/libexec/opkg-call install iperf3');
      expect(() => box.install(['bad;name']), throwsStateError);
    });

    test('no usable helper reads as not installed, a refused one as not permitted', () async {
      final none = RouterToolbox(FakeHttp((_, _, _, _) => reply(404, [])), 'http://192.0.2.1', () => 's', FakeCaller());
      await expectLater(none.packageTool(), throwsA(isA<FeatureNotInstalled>()));
      final refused = RouterToolbox(FakeHttp((_, _, _, _) => reply(403, [])), 'http://192.0.2.1', () => 's', FakeCaller());
      await expectLater(refused.packageTool(), throwsA(isA<FeatureNotPermitted>()));
    });

    test('an error code from apk still counts when the package really ended up installed', () async {
      // apk counts problems with any installed package, so "5 errors" can follow a good install.
      var installed = false;
      final http = FakeHttp((_, url, body, _) {
        final cmd = Uri.splitQueryString(latin1.decode(body!))['command']!;
        if (cmd.endsWith('list-installed')) {
          return reply(200, utf8.encode(installed ? '[{"name":"etherwake","version":"1.09"}]' : '[]'));
        }
        if (cmd.endsWith('install etherwake')) installed = true;
        if (cmd.endsWith('remove etherwake')) installed = false;
        return reply(200, utf8.encode('{"code":5,"stdout":"5 errors; 48 MiB in 137 packages"}'));
      });
      final box = RouterToolbox(http, 'http://192.0.2.1', () => 's', FakeCaller());
      final backend = RouterStoreBackend(box, RouterReader(FakeCaller()));
      final add = await backend.install(['etherwake']);
      expect((add.ok, add.goalReached), (false, true));
      final del = await backend.remove(['etherwake']);
      expect((del.ok, del.goalReached), (false, true));
      // A package that did not arrive stays a failure.
      final other = await backend.install(['iperf3']);
      expect((other.ok, other.goalReached), (false, false));
    });

    test('package run replies that are not JSON keep the text', () {
      expect(PackageRun.parse('oops').stderr, 'oops');
      expect(PackageRun.parse('oops').ok, isFalse);
    });
  });

  group('backups on the phone', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('zashfi_backup_test'));
    tearDown(() async => dir.delete(recursive: true));

    test('saved newest first, at most ten per router', () async {
      var t = DateTime(2026, 12, 1, 9);
      final store = BackupStore(() async => dir, now: () => t = t.add(const Duration(minutes: 1)));
      for (var i = 0; i < 12; i++) {
        await store.save('router/1', 'Living Room', gzip);
      }
      final list = await store.list('router/1');
      expect(list.length, BackupStore.keepPerRouter);
      expect(list.first.taken.isAfter(list.last.taken), isTrue);
      expect(list.first.label, 'Living-Room');
      expect(await store.list('other'), isEmpty);
    });

    test('file names are safe and readable', () {
      expect(BackupStore.fileName(DateTime(2026, 1, 2, 3, 4, 5), 'Home / Router!'), 'backup_2026-01-02_030405_Home-Router.tar.gz');
    });

    test('a listing is grouped into things people recognise', () {
      final groups = summariseBackup(['etc/config/', 'etc/config/wireless', './etc/config/firewall', 'etc/config/foo', 'etc/passwd']);
      expect(groups, [('Wi-Fi', 1), ('Firewall and parental rules', 1), ('Other settings', 1), ('Other files', 1)]);
    });
  });
}

class _FakeTransport implements SpeedTransport {
  _FakeTransport({this.fail = false});
  final bool fail;

  @override
  Future<double> ping() async {
    if (fail) throw const SocketException('offline');
    return 20;
  }

  Future<void> _flow(void Function(int) onBytes, Future<void> stop) async {
    var stopped = false;
    unawaited(stop.then((_) => stopped = true));
    while (!stopped) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      onBytes(12500);
    }
  }

  @override
  Future<void> download(int bytes, void Function(int) onBytes, Future<void> stop) => _flow(onBytes, stop);
  @override
  Future<void> upload(int bytes, void Function(int) onBytes, Future<void> stop) => _flow(onBytes, stop);
  @override
  void close() {}
}
