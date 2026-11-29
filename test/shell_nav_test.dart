import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/feature/adguard/adguard_models.dart';
import 'package:zashfi/feature/home/home_models.dart';
import 'package:zashfi/feature/web/router_web_pages.dart';
import 'package:zashfi/feature/web/shell_nav.dart';

void main() {
  test('tabs follow the approved mock', () {
    expect(MainTab.values.map((t) => t.label), ['Home', 'Devices', 'Wi-Fi', 'AdGuard', 'Parental', 'More']);
    expect(const ShellNavState().tab, MainTab.home);
  });

  test('network and device details return to their origin', () {
    const key = WifiNetworkKey('radio0', 'ap1', 'wlan0');
    const home = ShellNavState();
    expect(home.openWifiNetwork(key).back(), home);
    final wifi = home.select(MainTab.wifi);
    expect(wifi.openWifiNetwork(key).back(), wifi);
    final list = home.select(MainTab.devices);
    final detail = list.openDevice('02:00:00:00:00:01');
    expect(detail.openParental(detail.deviceMac).back(), detail);
    expect(detail.back(), list);
  });

  test('family assignment returns to its entry point', () {
    final dashboard = const ShellNavState().openParental();
    final fromDashboard = dashboard.openFamilyAssignment(null);
    expect(fromDashboard.familyAssignment, const FamilyAssignment(null));
    expect(fromDashboard.back(), dashboard);
    final profile = dashboard.openFamilyProfile('kids');
    final fromProfile = profile.openFamilyAssignment('kids');
    expect(fromProfile.familyAssignment, const FamilyAssignment('kids'));
    expect(fromProfile.tab, MainTab.parental);
    expect(fromProfile.familyProfileId, isNull);
    expect(fromProfile.back(), profile);
    expect(fromProfile.select(MainTab.parental).familyAssignment, isNull);
  });

  test('AdGuard and its query log are in the AdGuard tab', () {
    final log = const ShellNavState().select(MainTab.adGuard).openQueryLog();
    expect(log.tab, MainTab.adGuard);
    expect(log.queryLogOpen, isTrue);
    final back = log.back();
    expect(back.queryLogOpen, isFalse);
    expect(back.tab, MainTab.adGuard);
    expect(back.back().tab, MainTab.home);
  });

  test('AdGuard shortcuts carry their own entry and return to the dashboard', () {
    final dashboard = const ShellNavState().select(MainTab.adGuard);
    for (final entry in AdGuardQueryEntry.values) {
      final log = dashboard.openQueryLog(entry);
      expect(log.queryLogEntry, entry);
      expect(log.back(), dashboard);
      expect(log.select(MainTab.adGuard).queryLogEntry, isNull);
    }
  });

  test('More starts on the list and back returns to it', () {
    final more = const ShellNavState().select(MainTab.more);
    expect(more.morePage, isNull);
    expect(more.back().tab, MainTab.home);
    final wan = more.openMore(const MoreFeature('wan'));
    expect(wan.morePage, const MoreFeature('wan'));
    expect(wan.canGoBack, isTrue);
    expect(wan.back().morePage, isNull);
  });

  test('tapping the current tab again returns to its first screen', () {
    expect(const ShellNavState().openMore(const MoreSettings()).select(MainTab.more).morePage, isNull);
    expect(const ShellNavState().openWifiFeature('guest').select(MainTab.wifi).wifiPage, isNull);
  });

  test('leaving a tab keeps its page', () {
    final s = const ShellNavState().openMore(const MoreFeature('log')).select(MainTab.home).select(MainTab.more);
    expect(s.morePage, const MoreFeature('log'));
  });

  test('router pages open at the chosen interface and back restores the feature', () {
    final guest = const ShellNavState().openWifiFeature('guest');
    for (final webUi in RouterWebUi.values) {
      final page = MoreRouterPages(webUi, 'guest');
      final opened = guest.openMore(page);
      expect(opened.tab, MainTab.more);
      expect(opened.morePage, page);
      expect(opened.back(), guest);
    }
  });

  test('Wi-Fi sub pages go back to the Wi-Fi tab', () {
    final s = const ShellNavState().select(MainTab.wifi).openWifiFeature('mesh');
    expect(s.canGoBack, isTrue);
    expect(s.back().wifiPage, isNull);
    expect(s.back().tab, MainTab.wifi);
  });

  test('back does nothing at top level', () {
    const home = ShellNavState();
    expect(home.back(), home);
  });
}
