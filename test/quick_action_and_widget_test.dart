import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/data/profile_repository.dart';
import 'package:zashfi/feature/demo/demo_mode.dart';
import 'package:zashfi/feature/quick/quick_action.dart';
import 'package:zashfi/feature/web/shell_nav.dart';
import 'package:zashfi/feature/widget/router_widget.dart';

void main() {
  group('Quick Settings shortcuts', () {
    test('only known shortcuts are accepted', () {
      expect(QuickAction.parse('adguard_pause'), QuickAction.adguardPause);
      expect(QuickAction.parse('guest_wifi'), QuickAction.guestWifi);
      expect(QuickAction.parse(null), isNull);
      expect(QuickAction.parse('delete_everything'), isNull);
      expect(QuickAction.parse('ADGUARD_PAUSE'), isNull);
    });

    test('a shortcut carries only its name', () {
      for (final a in QuickAction.values) {
        expect(QuickAction.extrasFor(a), {QuickAction.extra: a.key});
      }
    });

    test('shortcuts open the right screen', () {
      expect(QuickAction.adguardPause.startNav().tab, MainTab.adGuard);
      final guest = QuickAction.guestWifi.startNav();
      expect(guest.tab, MainTab.wifi);
      expect(guest.wifiPage, 'guest');
      expect(QuickAction.pauseMs, 600000);
    });

    test('the router is picked only when there is one', () {
      final a = RouterProfile(id: 'a', name: 'Home', address: 'https://192.168.1.1', certificateFingerprint: 'AA');
      final b = RouterProfile(id: 'b', name: 'Office', address: 'https://192.168.2.1', certificateFingerprint: 'BB');
      expect(QuickAction.routerFor([a]), a);
      expect(QuickAction.routerFor([a, DemoMode.profile]), a, reason: 'the demo router is never used');
      expect(QuickAction.routerFor([a, b]), isNull, reason: 'several routers: the owner picks');
      expect(QuickAction.routerFor([]), isNull);
    });

    test('tiles are declared so only the system can bind them', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      for (final name in ['.AdGuardPauseTileService', '.GuestWifiTileService']) {
        expect(manifest, contains('android:name="$name"'));
        final block = manifest.split('android:name="$name"')[1].split('</service>')[0];
        expect(block, contains('android:permission="android.permission.BIND_QUICK_SETTINGS_TILE"'));
        expect(block, contains('android.service.quicksettings.action.QS_TILE'));
      }
    });
  });

  group('home-screen widget', () {
    String time(int _) => '14:32';

    test('the widget holds no addresses, tokens or passwords', () {
      final keys = const WidgetSnapshot(routerId: 'r', routerName: 'n', updatedAt: 0).toJson().keys.map((k) => k.toLowerCase());
      for (final bad in ['address', 'token', 'password', 'key', 'url', 'secret', 'mac']) {
        expect(keys.any((k) => k.contains(bad)), isFalse, reason: "widget data must not hold '$bad'");
      }
    });

    test('snapshot round trips and rejects garbage', () {
      const s = WidgetSnapshot(routerId: 'r1', routerName: 'Home', internetUp: true, devicesOnline: 12, adguardOn: false, updatedAt: 1000);
      expect(WidgetSnapshot.decode(s.encode())!.encode(), s.encode());
      expect(WidgetSnapshot.decode('not json'), isNull);
      expect(WidgetSnapshot.decode(null), isNull);
    });

    test('lines say what is known', () {
      const placeholder = 'Open the app to see your router';
      const s = WidgetSnapshot(routerId: 'r1', routerName: 'Home', internetUp: true, devicesOnline: 12, adguardOn: true, updatedAt: 1000);
      expect(WidgetText.lines(s, placeholder, time), ['Internet: online', '12 devices online', 'AdGuard: on', 'Updated 14:32']);
      const partial = WidgetSnapshot(routerId: 'r1', routerName: 'Home', internetUp: false, devicesOnline: 1, updatedAt: 1000);
      expect(WidgetText.lines(partial, placeholder, time), ['Internet: down', '1 device online', 'Updated 14:32']);
      expect(WidgetText.lines(null, placeholder, time), [placeholder]);
    });

    test('updates keep other values but another router starts fresh', () {
      final a = WidgetSnapshot.merge(null, 'r1', 'Home', 1, internetUp: true, devicesOnline: 5);
      final b = WidgetSnapshot.merge(a, 'r1', 'Home', 2, adguardOn: true);
      expect(b.toJson(), const WidgetSnapshot(routerId: 'r1', routerName: 'Home', internetUp: true, devicesOnline: 5, adguardOn: true, updatedAt: 2).toJson());
      final c = WidgetSnapshot.merge(b, 'r2', 'Office', 3, internetUp: false);
      expect(c.toJson(), const WidgetSnapshot(routerId: 'r2', routerName: 'Office', internetUp: false, updatedAt: 3).toJson());
    });

    test('the widget is declared and never wakes the app', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, contains('android.appwidget.action.APPWIDGET_UPDATE'));
      expect(manifest, contains('android:resource="@xml/router_widget_info"'));
      expect(File('android/app/src/main/res/xml/router_widget_info.xml').readAsStringSync(), contains('android:updatePeriodMillis="0"'));
    });
  });
}
