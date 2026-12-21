import '../adguard/adguard_models.dart';
import '../home/home_models.dart';
import 'router_web_pages.dart';

/// Tabs follow the approved mock: Home, Devices, Wi-Fi, AdGuard, Parental, More.
/// Every other feature lives under More ("All features").
enum MainTab {
  home('Home'),
  devices('Devices'),
  wifi('Wi-Fi'),
  adGuard('AdGuard'),
  parental('Parental'),
  more('More');

  const MainTab(this.label);
  final String label;
}

/// Pages reached from the More list.
sealed class MorePage {
  const MorePage();
}

/// A native read-only feature screen (a [Features] id).
class MoreFeature extends MorePage {
  const MoreFeature(this.id);
  final String id;
  @override
  bool operator ==(Object o) => o is MoreFeature && o.id == id;
  @override
  int get hashCode => id.hashCode;
}

/// The chosen router interface, optionally opened at a feature.
class MoreRouterPages extends MorePage {
  const MoreRouterPages(this.webUi, [this.featureId]);
  final RouterWebUi webUi;
  final String? featureId;
  @override
  bool operator ==(Object o) => o is MoreRouterPages && o.webUi == webUi && o.featureId == featureId;
  @override
  int get hashCode => Object.hash(webUi, featureId);
}

class MoreDiagnostics extends MorePage {
  const MoreDiagnostics();
}

/// Internet speed test, measured live on this phone.
class MoreSpeedTest extends MorePage {
  const MoreSpeedTest();
}

/// Router settings backup and restore.
class MoreBackup extends MorePage {
  const MoreBackup();
}

/// The router's software, as an app store.
class MoreAppStore extends MorePage {
  const MoreAppStore();
}

class MoreAbout extends MorePage {
  const MoreAbout();
}

class MoreActivity extends MorePage {
  const MoreActivity();
}

class MoreAllDevices extends MorePage {
  const MoreAllDevices();
}

class MoreSettings extends MorePage {
  const MoreSettings();
}

class FamilyAssignment {
  const FamilyAssignment(this.profileId);
  final String? profileId;
  @override
  bool operator ==(Object o) => o is FamilyAssignment && o.profileId == profileId;
  @override
  int get hashCode => profileId.hashCode;
}

const _keep = Object();

/// Navigation state of the signed-in shell, kept as plain data so it can be unit-tested.
class ShellNavState {
  const ShellNavState({
    this.tab = MainTab.home,
    this.morePage,
    this.queryLogEntry,
    this.adGuardPage,
    this.wifiPage,
    this.wifiNetwork,
    this.deviceMac,
    this.parentalMac,
    this.familyProfileId,
    this.familyAssignment,
    this.history = const [],
  });

  static const maxHistory = 40;

  final MainTab tab;
  final MorePage? morePage;
  final AdGuardQueryEntry? queryLogEntry;

  /// An AdGuard Home management page ([AgPage] id).
  final String? adGuardPage;

  /// A Wi-Fi feature opened from the Wi-Fi tab (guest, mesh, extend).
  final String? wifiPage;
  final WifiNetworkKey? wifiNetwork;
  final String? deviceMac;
  final String? parentalMac;
  final String? familyProfileId;
  final FamilyAssignment? familyAssignment;

  /// Back returns to the page you came from. Each move remembers the screen before it
  /// (newest last, at most [maxHistory]).
  final List<ShellNavState> history;

  bool get queryLogOpen => queryLogEntry != null;

  ShellNavState copyWith({
    MainTab? tab,
    Object? morePage = _keep,
    Object? queryLogEntry = _keep,
    Object? adGuardPage = _keep,
    Object? wifiPage = _keep,
    Object? wifiNetwork = _keep,
    Object? deviceMac = _keep,
    Object? parentalMac = _keep,
    Object? familyProfileId = _keep,
    Object? familyAssignment = _keep,
    List<ShellNavState>? history,
  }) =>
      ShellNavState(
        tab: tab ?? this.tab,
        morePage: identical(morePage, _keep) ? this.morePage : morePage as MorePage?,
        queryLogEntry: identical(queryLogEntry, _keep) ? this.queryLogEntry : queryLogEntry as AdGuardQueryEntry?,
        adGuardPage: identical(adGuardPage, _keep) ? this.adGuardPage : adGuardPage as String?,
        wifiPage: identical(wifiPage, _keep) ? this.wifiPage : wifiPage as String?,
        wifiNetwork: identical(wifiNetwork, _keep) ? this.wifiNetwork : wifiNetwork as WifiNetworkKey?,
        deviceMac: identical(deviceMac, _keep) ? this.deviceMac : deviceMac as String?,
        parentalMac: identical(parentalMac, _keep) ? this.parentalMac : parentalMac as String?,
        familyProfileId: identical(familyProfileId, _keep) ? this.familyProfileId : familyProfileId as String?,
        familyAssignment: identical(familyAssignment, _keep) ? this.familyAssignment : familyAssignment as FamilyAssignment?,
        history: history ?? this.history,
      );

  /// The screen itself, without its history.
  ShellNavState _screen() => copyWith(history: const []);

  bool _sameScreen(ShellNavState o) =>
      o.tab == tab &&
      o.morePage == morePage &&
      o.queryLogEntry == queryLogEntry &&
      o.adGuardPage == adGuardPage &&
      o.wifiPage == wifiPage &&
      o.wifiNetwork == wifiNetwork &&
      o.deviceMac == deviceMac &&
      o.parentalMac == parentalMac &&
      o.familyProfileId == familyProfileId &&
      o.familyAssignment == familyAssignment;

  /// Moves to [next], remembering this screen so back can return to it.
  ShellNavState _go(ShellNavState next) {
    if (next._sameScreen(this)) return this;
    final h = [...history, _screen()];
    return next.copyWith(history: h.length > maxHistory ? h.sublist(h.length - maxHistory) : h);
  }

  ShellNavState _clearDetails() =>
      copyWith(wifiNetwork: null, deviceMac: null, parentalMac: null, familyProfileId: null, familyAssignment: null);

  /// Selecting a tab. Tapping the current tab again returns to its first screen.
  ShellNavState select(MainTab target) {
    if (target == tab && target == MainTab.more) return _go(_clearDetails().copyWith(morePage: null));
    if (target == MainTab.wifi) return _go(_clearDetails().copyWith(tab: target, wifiPage: null));
    if (target == tab && target == MainTab.adGuard) {
      return _go(_clearDetails().copyWith(queryLogEntry: null, adGuardPage: null));
    }
    return _go(_clearDetails().copyWith(tab: target));
  }

  ShellNavState openMore(MorePage page) => _go(_clearDetails().copyWith(tab: MainTab.more, morePage: page));

  ShellNavState openAdGuardPage(String id) =>
      _go(_clearDetails().copyWith(tab: MainTab.adGuard, queryLogEntry: null, adGuardPage: id));

  ShellNavState openQueryLog([AdGuardQueryEntry entry = AdGuardQueryEntry.live]) =>
      _go(_clearDetails().copyWith(tab: MainTab.adGuard, queryLogEntry: entry, adGuardPage: null));

  ShellNavState openWifiFeature(String id) => _go(_clearDetails().copyWith(tab: MainTab.wifi, wifiPage: id));

  ShellNavState openWifiNetwork(WifiNetworkKey key) => _go(_clearDetails()
      .copyWith(tab: tab == MainTab.home ? MainTab.home : MainTab.wifi, wifiPage: null, wifiNetwork: key));

  ShellNavState openDevice(String mac) => _go(_clearDetails().copyWith(deviceMac: mac));

  ShellNavState openParental([String? mac]) => _go(_clearDetails().copyWith(tab: MainTab.parental, parentalMac: mac));

  ShellNavState openFamilyProfile(String id) => _go(_clearDetails().copyWith(tab: MainTab.parental, familyProfileId: id));

  ShellNavState openFamilyAssignment(String? profileId) =>
      _go(_clearDetails().copyWith(tab: MainTab.parental, familyAssignment: FamilyAssignment(profileId)));

  bool get _hasDetail =>
      wifiNetwork != null || deviceMac != null || parentalMac != null || familyProfileId != null || familyAssignment != null;

  bool get _canGoUp =>
      _hasDetail ||
      (tab == MainTab.more && morePage != null) ||
      (tab == MainTab.wifi && wifiPage != null) ||
      (tab == MainTab.adGuard && (adGuardPage != null || queryLogOpen));

  /// True when the system back gesture should go back inside the shell.
  bool get canGoBack => history.isNotEmpty || _canGoUp;

  /// The screen you came from; with no history (a shortcut opened this screen), one level up.
  ShellNavState back() {
    if (history.isNotEmpty) return history.last.copyWith(history: history.sublist(0, history.length - 1));
    if (_hasDetail) return _clearDetails();
    if (tab == MainTab.adGuard && adGuardPage != null) return copyWith(adGuardPage: null);
    if (tab == MainTab.adGuard && queryLogOpen) return copyWith(queryLogEntry: null);
    if (tab == MainTab.more && morePage != null) return copyWith(morePage: null);
    if (tab == MainTab.wifi && wifiPage != null) return copyWith(wifiPage: null);
    return this;
  }

  @override
  bool operator ==(Object o) => o is ShellNavState && _sameScreen(o) && _listEq(o.history, history);
  @override
  int get hashCode => Object.hash(tab, morePage, queryLogEntry, adGuardPage, wifiPage, wifiNetwork, deviceMac, history.length);
}

bool _listEq(List<ShellNavState> a, List<ShellNavState> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
