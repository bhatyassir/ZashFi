import 'dart:async';

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../app_container.dart';
import '../../../core/adguard/adguard_api.dart';
import '../../../core/session/secrets.dart';
import '../../../core/session/session_manager.dart';
import '../../../data/profile_repository.dart';
import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../activity/activity.dart';
import '../../adguard/adguard_repository.dart';
import '../../adguard/adguard_state.dart';
import '../../adguard/manage/adguard_manage.dart';
import '../../adguard/ui/adguard_query_log_screen.dart';
import '../../adguard/ui/adguard_screen.dart';
import '../../adguard/ui/ag_page_screen.dart';
import '../../demo/demo_mode.dart';
import '../../devices/devices.dart';
import '../../devices/family_profiles.dart';
import '../../devices/ui/device_layouts.dart';
import '../../devices/ui/device_tree.dart';
import '../../devices/ui/devices_screens.dart';
import '../../guestqr/guest_qr.dart';
import '../../home/home_models.dart';
import '../../home/home_repository.dart';
import '../../home/home_state.dart';
import '../../home/ui/home_screen.dart';
import '../../quick/quick_action.dart';
import '../../reconnect/ui/reconnect_screen.dart';
import '../../router/bandwidth_meter.dart';
import '../../router/feature_models.dart';
import '../../router/features.dart';
import '../../router/frequent_features.dart';
import '../../router/phase3.dart';
import '../../router/router_changes.dart';
import '../../router/router_reader.dart';
import '../../router/ui/feature_screens.dart';
import '../../router/ui/tools_screens.dart';
import '../../settings/router_settings_handler.dart';
import '../../settings/ui/settings_screens.dart';
import '../../routers/router_discovery.dart';
import '../../routers/router_setup.dart';
import '../../toolkit/adguard_dns.dart';
import '../../toolkit/speed_limits.dart';
import '../../toolkit/ui/adguard_dns_card.dart';
import '../../toolkit/ui/speed_limit_card.dart';
import '../../toolkit/router_toolbox.dart';
import '../../toolkit/speed_test.dart';
import '../../toolkit/ui/app_store_screen.dart';
import '../../toolkit/ui/backup_screen.dart';
import '../../toolkit/ui/channel_screen.dart';
import '../../toolkit/ui/speed_test_screen.dart';
import '../router_web_pages.dart';
import '../shell_nav.dart';
import 'nav_styles.dart';
import 'router_web_view.dart';

/// The Wi-Fi tab's channel advisor page id.
const channelsPage = 'channels';

/// The signed-in app: top bar, six tabs, and every screen reached from them.
class RouterShell extends StatefulWidget {
  const RouterShell({
    super.key,
    required this.container,
    required this.profile,
    required this.session,
    required this.onSignOut,
    this.quickAction,
    this.onQuickActionUsed,
  });
  final AppContainer container;
  final RouterProfile profile;
  final LoggedIn session;
  final VoidCallback onSignOut;
  final QuickAction? quickAction;
  final VoidCallback? onQuickActionUsed;
  @override
  State<RouterShell> createState() => _RouterShellState();
}

class _RouterShellState extends State<RouterShell> {
  AppContainer get container => widget.container;
  LoggedIn get session => widget.session;

  ShellNavState nav = const ShellNavState();
  bool isReconnecting = false;
  late RouterProfile currentProfile = widget.profile;
  bool hasUntangled = false;
  bool pendingPause = false;
  Capabilities capabilities = Capabilities.unknown;

  late final bool isDemo = DemoMode.isDemo(widget.profile);
  late final String routerAddress = session.endpoint;

  /// One-time setup: installs the app's permission file on the router over SSH.
  Future<SetupResult> _setUpRouter(String password) async {
    final host = parsedUrl?.host ?? '';
    final acl = await rootBundle.loadString('docs/router/shaazifi.json');
    try {
      final shell = await SshSetupShell.connect(host, password,
          knownKey: container.store.getString(_hostKeyKey),
          onNewKey: (key) => unawaited(container.store.setString(_hostKeyKey, key)));
      return await RouterSetup.install(shell, acl);
    } on SetupLoginFailed catch (e) {
      return SetupFailed(e.message);
    } catch (_) {
      return const SetupFailed('Setup did not finish. Nothing was changed.');
    }
  }

  String get _hostKeyKey => 'ssh_host_key_${currentProfile.id}';

  /// After a router is replaced or reset, its new identity is learned on the next setup.
  void _forgetHostKey() => unawaited(container.store.setString(_hostKeyKey, ''));

  /// This phone's own addresses, to find it among the router's devices.
  List<String> _phoneIps = const [];
  String? _phoneMac(DeviceList? list) =>
      _phoneIps.isEmpty ? null : list?.devices.where((d) => _phoneIps.contains(d.ip)).firstOrNull?.mac.toUpperCase();
  late final Uri? parsedUrl = Uri.tryParse(routerAddress);
  late final String routerOrigin = _origin();
  late final String webPin = session.viaVpn
      ? (currentProfile.vpnCertificateFingerprint ?? widget.profile.certificateFingerprint)
      : widget.profile.certificateFingerprint;

  late final UbusClientCaller _caller = UbusClientCaller(container.ubusClient, routerAddress, session.token);
  late final RouterReader reader = RouterReader(_caller);

  /// Backup, restore and app store calls (allowlisted in [RouterToolbox]).
  late final RouterToolbox toolbox = RouterToolbox(container.http, routerOrigin, () => session.token, _caller);
  late final HomeStateHolder homeStateHolder =
      isDemo ? HomeStateHolder(DemoHomeRepository(), demo: true) : HomeStateHolder(UbusHomeRepository(_caller));
  late AdGuardStateHolder adGuardStateHolder;
  late AdGuardCaller adGuardCaller;
  late final SavedPassword adGuardSavedPassword = SavedPassword(
      store: container.secretStore,
      lock: container.appLock,
      gate: container.biometricGate,
      profileId: currentProfile.id,
      kind: SecretKind.adguard,
      usable: _canUnlock);
  bool _canUnlock = false;

  final LiveUsageMeter liveUsageMeter = LiveUsageMeter();
  final Map<String, LoadHolder<FeatureView>> _featureHolders = {};
  final Map<String, AgPageHolder> _agHolders = {};
  late final LoadHolder<DeviceList> devicesHolder = LoadHolder<DeviceList>(() async {
    final list = await loadDevices(reader);
    // Remember this router's device list for "Devices on all routers".
    try {
      await container.deviceCache
          .put(currentProfile.id, currentProfile.name, list.devices.map((d) => CachedDevice(name: d.name, ip: d.ip, mac: d.mac, online: d.online)).toList());
    } catch (_) {}
    return list;
  }, demo: isDemo ? demoDevices : null);

  /// The only path that changes router settings (confirmation, rollback apply, confirm after reconnect).
  late final ChangeController? deviceChanges = isDemo
      ? null
      : ChangeController.withRunner(
          SafeChangeRunner(RouterWriter(_caller)),
          onKept: () async {
            unawaited(devicesHolder.reload());
            // Re-read the screens that were opened, so a kept change shows at once.
            for (final e in _featureHolders.entries) {
              if (e.key != 'bandwidth') unawaited(e.value.reload());
            }
          },
          onDone: (plan, outcome) => container.activityStore
              .add(ActivityLog.entry(plan, outcome, currentProfile.name, DateTime.now().millisecondsSinceEpoch)),
        );
  late final ChangeController changes = deviceChanges ??
      () {
        final demo = DemoRouterChanges(devicesHolder, () => holderFor(Features.byId('services')!));
        return ChangeController((plan) async => demo.run(plan));
      }();

  late final FamilyDraftStore familyStore = FamilyDraftStore(container.store);
  List<FamilyDraft> demoDrafts = [];
  List<FamilyDraft> get drafts => isDemo ? demoDrafts : familyStore.profiles(currentProfile.id);

  final moreScroll = ScrollController();
  final wifiScroll = ScrollController();
  final parentalScroll = ScrollController();
  final devicesScroll = ScrollController();
  String deviceFilter = '';
  String deviceKind = 'All devices';
  DeviceSort deviceSort = DeviceSort.traffic;
  Set<String> collapsedNetworks = {};

  /// The Devices tab shows the live tree unless the person switched to the list.
  DeviceLayout deviceLayout = DeviceLayout.tree;

  /// The device open in the tree's desk; null picks the busiest one.
  String? treeMac;
  String moreFilter = '';

  String _origin() {
    final u = parsedUrl;
    if (u == null || u.host.isEmpty) return routerAddress;
    final defaultPort = (u.scheme == 'https' && u.port == 443) || (u.scheme == 'http' && u.port == 80);
    return '${u.scheme}://${u.host}${u.hasPort && !defaultPort ? ':${u.port}' : ''}';
  }

  FeatureContext get featureContext => FeatureContext(
        adGuardConfigured: currentProfile.adguardHost != null || currentProfile.adguardPort != null,
        routerIp: parsedUrl?.host ?? '',
        liveUsageMeter: liveUsageMeter,
      );

  LoadHolder<FeatureView> holderFor(FeatureSpec spec) => _featureHolders.putIfAbsent(
      spec.id, () => LoadHolder<FeatureView>(() => spec.load(reader, featureContext), demo: isDemo ? spec.demo : null, refresh: spec.liveRefresh));

  void _buildAdGuard() {
    if (isDemo) {
      adGuardStateHolder = AdGuardStateHolder(DemoAdGuardRepository(), isDemo: true);
      adGuardCaller = DemoAdGuardCaller();
      return;
    }
    late final AdGuardStateHolder holder;
    final baseUrl = currentProfile.copyWith(address: routerAddress).adGuardBaseUrl();
    final repo = HttpAdGuardRepository(container.adGuardClient, baseUrl, currentProfile.adguardUsername, () => holder.getPassword());
    holder = AdGuardStateHolder(repo, isDemo: false);
    adGuardStateHolder = holder;
    adGuardCaller = HttpAdGuardCaller(container.http, baseUrl, currentProfile.adguardUsername, () => holder.getPassword());
    _agHolders.clear();
  }

  @override
  void initState() {
    super.initState();
    _buildAdGuard();
    _listenAdGuard();
    homeStateHolder.state.addListener(_onHome);
    devicesHolder.state.addListener(_onDevices);
    if (devicesHolder.state.value is Loading) unawaited(devicesHolder.reload().catchError((_) {}));
    container.biometricGate.canUnlock().then((v) {
      if (mounted) setState(() => _canUnlock = v);
    });
    if (!isDemo) {
      IoDiscoveryNet().ownAddresses().then((a) {
        if (mounted) setState(() => _phoneIps = a);
      }, onError: (_) {});
      RouterWebPages.detectUntangled(container.http, routerOrigin).then((v) {
        if (mounted) setState(() => hasUntangled = v);
      }, onError: (_) {});
      reader.optional('session', 'access').then((r) {
        if (r != null && mounted) setState(() => capabilities = Capabilities.parse(r));
      }, onError: (_) {});
    }
    final q = widget.quickAction;
    if (q != null) {
      nav = q.startNav();
      pendingPause = q == QuickAction.adguardPause;
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onQuickActionUsed?.call());
    }
  }

  void _listenAdGuard() => adGuardStateHolder.state.addListener(_onAdGuard);

  @override
  void dispose() {
    adGuardStateHolder.state.removeListener(_onAdGuard);
    homeStateHolder.state.removeListener(_onHome);
    devicesHolder.state.removeListener(_onDevices);
    _nextCutoff?.cancel();
    homeStateHolder.dispose();
    adGuardStateHolder.dispose();
    for (final h in _agHolders.values) {
      h.dispose();
    }
    moreScroll.dispose();
    wifiScroll.dispose();
    parentalScroll.dispose();
    devicesScroll.dispose();
    super.dispose();
  }

  // Feed the home-screen widget with what the app sees (never in demo; no secrets).
  void _onHome() {
    final s = homeStateHolder.state.value;
    if (s is! HomeLoaded || isDemo) return;
    final d = s.dashboard;
    unawaited(container.widgetStore
        .update(currentProfile.id, currentProfile.name, internetUp: d.internetUp, devicesOnline: d.clients?.total)
        .catchError((_) {}));
  }

  void _onAdGuard() {
    final s = adGuardStateHolder.state.value;
    if (s is! AdGuardLoaded) return;
    if (!isDemo) {
      unawaited(container.widgetStore
          .update(currentProfile.id, currentProfile.name, adguardOn: s.dashboard.status.protectionEnabled)
          .catchError((_) {}));
    }
    // A tile's "Pause AdGuard" asks the usual confirmation; nothing is sent until the owner confirms.
    if (pendingPause) {
      pendingPause = false;
      if (s.dashboard.status.protectionEnabled) adGuardStateHolder.requestProtectionToggle(false, QuickAction.pauseMs);
    }
  }

  Timer? _nextCutoff;

  void _onDevices() {
    _nextCutoff?.cancel();
    final list = loadedValue(devicesHolder.state.value);
    if (list == null) return;
    // Rebuild the list and any open details at the next router cutoff, even in demo mode.
    final now = DateTime.now();
    final ends = list.devices.map((d) => d.timer?.end).whereType<DateTime>().where((end) => end.isAfter(now)).toList()..sort();
    if (ends.isNotEmpty) {
      _nextCutoff = Timer(ends.first.difference(now), () {
        if (isDemo) {
          devicesHolder.updateDemo((list) => list.copyWith());
        } else {
          devicesHolder.state.value = Loaded(list.copyWith());
        }
      });
    }
    // Drafts become real profiles once a device is assigned on the router.
    final populated = {
      for (final rule in list.accessRules ?? const <AccessRule>[])
        if (rule.family?.kind == 'member') rule.family!.profileId,
    };
    final promoted = drafts.map((d) => d.id).toSet().intersection(populated);
    if (promoted.isEmpty) return;
    if (isDemo) {
      setState(() => demoDrafts = demoDrafts.where((d) => !promoted.contains(d.id)).toList());
    } else {
      familyStore.remove(currentProfile.id, promoted).then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  void go(ShellNavState next) {
    setState(() => nav = next);
    final page = next.morePage;
    if (page is MoreFeature) unawaited(container.featureUsage.record(page.id).catchError((_) {}));
  }

  Future<void> signOut() async {
    if (isDemo) {
      // Demo: nothing to sign out of on any router.
      widget.onSignOut();
      return;
    }
    await container.sessionManager.logout();
    await WebStorageManager.clearAll();
    widget.onSignOut();
  }

  void openFeature(String id) {
    final next = switch (id) {
      'parental' => nav.openParental(),
      'wireless' => nav.select(MainTab.wifi),
      'guest' || 'mesh' || 'extend' || 'channels' => nav.openWifiFeature(id),
      // The app store replaces the plain list of installed packages.
      'software' => nav.openMore(const MoreAppStore()),
      _ => nav.openMore(MoreFeature(id)),
    };
    go(next);
    if (next.tab != MainTab.more) unawaited(container.featureUsage.record(id).catchError((_) {}));
  }

  List<Widget>? footerFor(String id) => switch (id) {
        'guest' => [GuestQrCard(load: () async => isDemo ? GuestQr.demo : await GuestQr.load(reader))],
        // Scan and join another Wi-Fi network; the change goes through the confirm-and-undo core.
        'extend' => [WifiScanCard(reader: isDemo ? null : reader, onPlan: deviceChanges?.requestResult)],
        _ => null,
      };

  RouterPageAction? get routerPageAction => isDemo
      ? null
      : (label, featureId) => RouterPageButton(
            label: label,
            hasUntangled: hasUntangled,
            onOpen: (webUi) => go(nav.openMore(MoreRouterPages(webUi, featureId))),
          );

  String? get subTitle => titleOf(nav);

  /// The name of the screen [nav] shows, when it is not a main tab.
  String? titleOf(ShellNavState nav) {
    if (nav.deviceMac != null) return 'Device details';
    if (nav.wifiNetwork != null) return 'Network details';
    if (nav.parentalMac != null) return 'Parental controls';
    if (nav.familyProfileId != null) return 'Family profile';
    if (nav.familyAssignment != null) return 'Assign devices';
    if (nav.tab == MainTab.more) {
      return switch (nav.morePage) {
        MoreFeature(:final id) => Features.byId(id)?.title,
        MoreRouterPages(:final webUi) => webUi.label,
        MoreDiagnostics() => 'Diagnostics',
        MoreSpeedTest() => 'Speed test',
        MoreBackup() => 'Backup and restore',
        MoreAppStore() => 'App store',
        MoreAbout() => 'About',
        MoreActivity() => 'Activity',
        MoreAllDevices() => 'All routers',
        MoreSettings() => 'Settings',
        null => null,
      };
    }
    if (nav.tab == MainTab.wifi) {
      if (nav.wifiPage == channelsPage) return 'Best channel';
      return nav.wifiPage == null ? null : Features.byId(nav.wifiPage!)?.title;
    }
    if (nav.tab == MainTab.adGuard) return AgPage.byId(nav.adGuardPage)?.title ?? (nav.queryLogOpen ? 'Query log' : null);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (isReconnecting) {
      // Wait on the address this session uses (the VPN one, with its own certificate, when signed in over VPN).
      final profile = session.viaVpn
          ? currentProfile.copyWith(
              address: session.endpoint,
              certificateFingerprint: currentProfile.vpnCertificateFingerprint ?? currentProfile.certificateFingerprint)
          : currentProfile;
      return ReconnectScreen(
        profile: profile,
        onReconnected: (_) => setState(() => isReconnecting = false),
        onCancel: () => setState(() => isReconnecting = false),
      );
    }
    final c = SfTheme.of(context);
    final themeStore = container.themeStore;
    final dark = themeStore.current.value.isDark(MediaQuery.platformBrightnessOf(context) == Brightness.dark);
    final trafficHolder = holderFor(Features.byId('bandwidth')!);

    return ValueListenableBuilder<NavStyle>(
        valueListenable: container.navStyle.current,
        builder: (context, style, _) => Watch<LoadState<DeviceList>>(devicesHolder.state, (context, devicesState) {
      final deviceList = loadedValue(devicesState);
      return KnownDevices(
        devices: deviceList?.devices ?? const [],
        child: ChangeHost(
          controller: changes,
          demo: isDemo,
          child: PopScope(
            canPop: !nav.canGoBack,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && nav.canGoBack) go(nav.back());
            },
            child: Scaffold(
              backgroundColor: c.bg,
              body: SafeArea(
                bottom: false,
                child: Column(children: [
                  ReviewRouterBar(
                    name: currentProfile.name,
                    demo: isDemo,
                    dark: dark,
                    onSwitch: signOut,
                    onTheme: () => themeStore.set(dark ? ThemeChoice.light : ThemeChoice.dark),
                    menu: [
                      TopBarAction('Navigation style', () => showNavStylePicker(context, container.navStyle)),
                      if (isDemo) TopBarAction('Leave the demo', signOut, destructive: true),
                      if (!isDemo) TopBarAction('Reconnect', () => setState(() => isReconnecting = true)),
                      if (!isDemo) TopBarAction('Sign out', signOut, destructive: true),
                    ],
                  ),
                  if (style == NavStyle.carousel)
                    CarouselStage(
                      selected: destinationIndex(nav),
                      onSelect: _goDestination,
                      summaries: (i) => _summary(i, deviceList),
                    ),
                  if (subTitle != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 16, top: 4),
                        child: PageLink('Back to ${_origin2()}', onTap: () => go(nav.back()), back: true),
                      ),
                    ),
                  Expanded(
                    child: _framed(
                      style,
                      Watch<LoadState<FeatureView>>(
                          trafficHolder.state, (context, ts) => _body(context, deviceList, loadedValue(ts), trafficHolder)),
                    ),
                  ),
                ]),
              ),
              bottomNavigationBar: switch (style) {
                NavStyle.carousel => null,
                NavStyle.crown => CrownBar(selected: destinationIndex(nav), onSelect: _goDestination),
                NavStyle.tabs => SfBottomBar(
                items: [
                  for (final tab in MainTab.values)
                    BottomBarItem(
                        tab.label,
                        switch (tab) {
                          MainTab.home => SfIcons.home,
                          MainTab.devices => SfIcons.devices,
                          MainTab.wifi => SfIcons.wifi,
                          MainTab.adGuard => SfIcons.shield,
                          MainTab.parental => SfIcons.users,
                          MainTab.more => SfIcons.more,
                        },
                        accessibleLabel: tab == MainTab.parental ? 'Parental controls' : null),
                ],
                selectedIndex: nav.tab.index,
                onSelect: (i) => go(nav.select(MainTab.values[i])),
              ),
              },
            ),
          ),
        ),
      );
    }));
  }

  void _goDestination(int i) => go(shellDestinations[i].open(nav));

  /// In the carousel the page sits on a sheet that slides up under the turntable.
  Widget _framed(NavStyle style, Widget body) {
    if (style != NavStyle.carousel) return body;
    final c = SfTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: c.isDark ? 0.4 : 0.08), blurRadius: 24, offset: const Offset(0, -6))],
      ),
      child: ClipRRect(borderRadius: const BorderRadius.vertical(top: Radius.circular(26)), child: body),
    );
  }

  /// The live line on each carousel card.
  String? _summary(int i, DeviceList? devices) {
    final online = devices?.devices.where((d) => d.online).length;
    return switch (shellDestinations[i].label) {
      'Home' => currentProfile.name,
      'Devices' => online == null ? 'Who is online' : '$online online',
      'Wi-Fi' => 'Networks, channel',
      'AdGuard' => 'Ad blocking',
      'Family' => 'Profiles, bedtimes',
      'App Store' => 'Add-ons',
      'Speed test' => 'Live speed',
      'Diagnostics' => 'Ping, trace, DNS',
      'Backup' => 'Save settings',
      'Activity' => 'Recent changes',
      'Settings' => 'App and router',
      _ => 'Every feature',
    };
  }

  String _origin2() {
    final previous = nav.history.isEmpty ? null : nav.history.last;
    if (previous?.wifiNetwork != null) return 'network';
    if (previous?.deviceMac != null) return 'device';
    if (previous?.familyProfileId != null) return 'profile';
    if (previous?.queryLogOpen ?? false) return 'Query log';
    // The page Back really returns to, e.g. "Back to App store" rather than "Back to More".
    return previous == null ? nav.tab.label : (titleOf(previous) ?? previous.tab.label);
  }

  /// The page for one device: full screen, or inside the Devices tree's desk when [scrollController] is given.
  Widget _deviceDetail(DeviceList list, Device selected, LoadHolder<FeatureView> trafficHolder, {ScrollController? scrollController}) {
    final ifnames = list.wifiClients.entries.where((e) => e.value.contains(selected.mac)).toList();
    final ifname = ifnames.length == 1 ? ifnames.single.key : null;
    final wireless = holderFor(Features.byId('wireless')!);
    Widget detail = Watch<LoadState<FeatureView>>(wireless.state, (context, ws) {
      final wifi = loadedValue(ws);
      final matches = ifname == null ? const <WifiNetworkDetail>[] : (wifi?.wifiNetworks ?? const []).where((n) => n.key.ifname == ifname).toList();
      final network = matches.length == 1 ? matches.single : null;
      return DeviceDetailScreen(
        scrollController: scrollController,
        embedded: scrollController != null,
        device: selected,
        devices: list,
        traffic: trafficHolder,
        usage: holderFor(Features.byId('usage')!),
        changes: changes,
        demo: isDemo,
        routerIp: parsedUrl?.host ?? '',
        onParental: () => go(nav.openParental(selected.mac)),
        routerPageAction: routerPageAction?.call('Open in the router pages', 'devices') ?? const SizedBox.shrink(),
        networkName: network?.name,
        onNetwork: network == null ? null : () => go(nav.openWifiNetwork(network.key)),
        extra: [
          SpeedLimitCard(
            key: ValueKey('limit-${selected.mac}'),
            mac: selected.mac,
            deviceName: selected.name,
            ip: selected.ip,
            load: () async => isDemo ? const SpeedLimitState(supported: true) : await SpeedLimits.load(reader),
            changes: changes,
            onSetup: isDemo ? null : _setUpRouter,
            onForgetRouterIdentity: isDemo ? null : _forgetHostKey,
            onReconnect: () => setState(() => isReconnecting = true),
          ),
        ],
      );
    });
    if (ifname != null && wireless.state.value is Loading) detail = Poll.holder(wireless, child: detail);
    return detail;
  }

  Widget _body(BuildContext context, DeviceList? deviceList, FeatureView? liveTraffic, LoadHolder<FeatureView> trafficHolder) {
    final route = nav;
    if (route.deviceMac != null) {
      return LoadStateView<DeviceList>(
        holder: devicesHolder,
        onSignInAgain: signOut,
        content: (context, list, _) {
          final selected = list.devices.where((d) => d.mac == route.deviceMac).firstOrNull;
          if (selected == null) return const Padding(padding: EdgeInsets.all(16), child: Note('This device is unavailable.'));
          return _deviceDetail(list, selected, trafficHolder);
        },
      );
    }
    if (route.wifiNetwork != null) {
      return WifiNetworkScreen(
        holder: holderFor(Features.byId('wireless')!),
        networkKey: route.wifiNetwork!,
        devices: deviceList,
        onSignInAgain: signOut,
        changes: deviceChanges,
        onDevice: (mac) => go(nav.openDevice(mac)),
        phoneMac: _phoneMac(deviceList),
      );
    }
    switch (nav.tab) {
      case MainTab.home:
        return Poll.holder(
          trafficHolder,
          child: HomeScreen(
            stateHolder: homeStateHolder,
            routerHost: parsedUrl?.host ?? routerOrigin,
            onOpenRouterTab: () => go(nav.select(MainTab.devices)),
            onSignInAgain: signOut,
            onReconnect: () => setState(() => isReconnecting = true),
            onOpenFeature: openFeature,
            onOpenWifi: (key) => go(key == null ? nav.select(MainTab.wifi) : nav.openWifiNetwork(key)),
            onAllWifi: () => go(nav.select(MainTab.wifi)),
            connectedDevices: deviceList?.devices ?? const [],
            liveTraffic: liveTraffic,
            onDevice: (mac) => go(nav.openDevice(mac)),
          ),
        );
      case MainTab.devices:
        if (deviceLayout != DeviceLayout.list) {
          return Poll.holder(
            trafficHolder,
            child: DeviceTreeScreen(
              holder: devicesHolder,
              onSignInAgain: signOut,
              filter: deviceFilter,
              onFilterChange: (v) => setState(() => deviceFilter = v),
              kind: deviceKind,
              onKindChange: (v) => setState(() => deviceKind = v),
              liveTraffic: liveTraffic,
              selectedMac: treeMac,
              onSelect: (mac) => setState(() => treeMac = mac),
              desk: (list, device, controller) => _deviceDetail(list, device, trafficHolder, scrollController: controller),
              layout: deviceLayout,
              onLayoutChange: (l) => setState(() => deviceLayout = l),
            ),
          );
        }
        return Poll.holder(
          trafficHolder,
          child: DevicesScreen(
            onTreeView: () => setState(() => deviceLayout = DeviceLayout.tree),
            holder: devicesHolder,
            onSignInAgain: signOut,
            onOpenDevice: (d) => go(nav.openDevice(d.mac)),
            filter: deviceFilter,
            onFilterChange: (v) => setState(() => deviceFilter = v),
            kind: deviceKind,
            onKindChange: (v) => setState(() => deviceKind = v),
            sort: deviceSort,
            onSortChange: (v) => setState(() => deviceSort = v),
            collapsedNetworks: collapsedNetworks,
            onToggleNetwork: (key) => setState(() => collapsedNetworks =
                collapsedNetworks.contains(key) ? ({...collapsedNetworks}..remove(key)) : {...collapsedNetworks, key}),
            liveTraffic: liveTraffic,
            scrollController: devicesScroll,
          ),
        );
      case MainTab.wifi:
        if (nav.wifiPage == channelsPage) {
          return ChannelScreen(reader: isDemo ? null : reader, onPlan: deviceChanges?.requestResult);
        }
        final sub = nav.wifiPage == null ? null : Features.byId(nav.wifiPage!);
        if (sub != null) {
          return FeatureScreen(
            spec: sub,
            holder: holderFor(sub),
            onSignInAgain: signOut,
            routerPageAction: routerPageAction,
            changes: deviceChanges,
            footer: footerFor(sub.id),
          );
        }
        final wirelessSpec = Features.byId('wireless')!;
        final c = SfTheme.of(context);
        return WifiOverview(
          spec: wirelessSpec,
          holder: holderFor(wirelessSpec),
          devices: deviceList,
          onSignInAgain: signOut,
          onOpen: (key) => go(nav.openWifiNetwork(key)),
          changes: deviceChanges,
          scrollController: wifiScroll,
          footer: [
            const SectionTitle('Wireless tools'),
            SfList(children: [
              SfListRow(
                title: 'Best channel',
                subtitle: 'Find the quietest channel near you',
                onTap: () => go(nav.openWifiFeature(channelsPage)),
                icon: SfIcons.wifi,
                hue: SfHue.steel,
                trailing: SfIcon(SfIcons.chevronRight, color: c.muted, size: 18),
              ),
              for (final spec in Features.all.where((s) => s.group == Features.wifi && s.id != 'wireless'))
                SfListRow(
                  title: spec.title,
                  subtitle: spec.listSubtitle,
                  onTap: () => go(nav.openWifiFeature(spec.id)),
                  icon: SfIcons.wifi,
                  hue: SfHue.steel,
                  trailing: SfIcon(SfIcons.chevronRight, color: c.muted, size: 18),
                ),
            ]),
          ],
        );
      case MainTab.adGuard:
        return _adGuardTab();
      case MainTab.parental:
        final assignment = route.familyAssignment;
        if (assignment != null) {
          return FamilyAssignmentScreen(
            holder: devicesHolder,
            drafts: drafts,
            profileId: assignment.profileId,
            changes: changes,
            onSignInAgain: signOut,
            onAssigned: () {
              if (nav == route) go(nav.back());
            },
          );
        }
        return ParentalScreen(
          holder: devicesHolder,
          selectedMac: nav.parentalMac,
          profileId: nav.familyProfileId,
          drafts: drafts,
          changes: changes,
          onSignInAgain: signOut,
          scrollController: parentalScroll,
          onProfile: (id) => go(nav.openFamilyProfile(id)),
          onAssign: (id) => go(nav.openFamilyAssignment(id)),
          onSelect: (mac) => go(nav.openParental(mac)),
          onCreate: (draft) async {
            if (isDemo) {
              demoDrafts = [...demoDrafts, draft];
            } else {
              await familyStore.add(currentProfile.id, draft);
            }
            go(nav.openFamilyProfile(draft.id));
          },
          onDiscard: (id) async {
            if (isDemo) {
              demoDrafts = demoDrafts.where((d) => d.id != id).toList();
            } else {
              await familyStore.remove(currentProfile.id, {id});
            }
            go(nav.back());
          },
        );
      case MainTab.more:
        final page = nav.morePage;
        if (page == null) return _allFeatures();
        if (isDemo && !DemoMode.pageAvailable(page)) return _DemoUnavailable(onLeaveDemo: signOut);
        return _morePage(page);
    }
  }

  Widget _allFeatures() => AllFeaturesList(
        onOpenFeature: openFeature,
        isAllowed: capabilities.feature,
        frequent: FrequentFeatures.top(container.featureUsage.counts, (id) => Features.byId(id) != null && capabilities.feature(id), 4),
        scrollController: moreScroll,
        filter: moreFilter,
        onFilterChange: (v) => setState(() => moreFilter = v),
        extras: [
          ExtraEntry('Tools', 'Router App Store', 'Add ad blocking, VPNs, usage tracking and more in one tap',
              () => go(nav.openMore(const MoreAppStore())),
              icon: SfIcons.bag, spotlight: true),
          ExtraEntry('Tools', 'Speed test', 'How fast your internet is, live',
              () => go(nav.openMore(const MoreSpeedTest())),
              icon: SfIcons.gauge),
          ExtraEntry('Tools', 'Backup and restore', 'Save router settings to this phone',
              () => go(nav.openMore(const MoreBackup())),
              icon: SfIcons.archive),
          ExtraEntry('Tools', 'Diagnostics', 'Ping, trace route, DNS lookup',
              () => go(nav.openMore(const MoreDiagnostics())),
              icon: SfIcons.tools),
          if (hasUntangled)
            ExtraEntry('Router pages', 'UnTangled pages', "The router's UnTangled web interface",
                () => go(nav.openMore(const MoreRouterPages(RouterWebUi.untangled)))),
          ExtraEntry('Router pages', 'Advanced settings (LuCI)', 'Every OpenWrt setting',
              () => go(nav.openMore(const MoreRouterPages(RouterWebUi.luci)))),
          ExtraEntry('App', 'Settings', 'AdGuard address, security, forget this router', () => go(nav.openMore(const MoreSettings()))),
          ExtraEntry('App', 'Activity', 'Changes made from this app', () => go(nav.openMore(const MoreActivity()))),
          ExtraEntry('App', 'Devices on all routers', "Search every saved router's devices",
              () => go(nav.openMore(const MoreAllDevices()))),
          ExtraEntry('App', 'About $appName', 'Licence (GPL-3.0) and credits', () => go(nav.openMore(const MoreAbout()))),
        ],
      );

  Widget _adGuardTab() {
    final agPage = AgPage.byId(nav.adGuardPage);
    final logEntry = nav.queryLogEntry;
    if (agPage != null) {
      final holder = _agHolders.putIfAbsent(
          agPage.id,
          () => AgPageHolder(agPage, adGuardCaller, demo: isDemo, onDone: (a, result) async {
                await container.activityStore.add(ActivityEntry(
                    time: DateTime.now().millisecondsSinceEpoch,
                    router: currentProfile.name,
                    title: 'AdGuard: ${a.title}',
                    result: result,
                    lines: const []));
              }));
      return AgPageScreen(holder: holder, page: agPage, onSignIn: () => go(nav.back()));
    }
    if (logEntry != null) {
      return AdGuardQueryLogScreen(
        repository: adGuardStateHolder.repository,
        caller: adGuardCaller,
        demo: isDemo,
        entry: logEntry,
        onBack: () => go(nav.back()),
      );
    }
    final base = Uri.tryParse(currentProfile.copyWith(address: routerAddress).adGuardBaseUrl());
    return AdGuardScreen(
      key: ValueKey(adGuardStateHolder),
      stateHolder: adGuardStateHolder,
      savedPassword: isDemo ? null : adGuardSavedPassword,
      onOpenQueryLog: (entry) => go(nav.openQueryLog(entry)),
      onOpenPage: (id) => go(nav.openAdGuardPage(id)),
      showAddressForm: !isDemo,
      initialHost: base?.host ?? '',
      initialPort: base == null || !base.hasPort ? '' : '${base.port}',
      initialProtocol: base?.scheme ?? 'http',
      extra: (status) => AdGuardDnsCard(
        key: ValueKey('agdns-${base?.host}-${status.dnsPort}'),
        load: () async => isDemo
            ? const DnsmasqSetup(section: 'cfg01411c', servers: [], noResolv: false, port: 53)
            : (() async {
                final dhcp = await reader.uci('dhcp', required: false);
                return dhcp == null ? null : DnsmasqSetup.parse(dhcp);
              })(),
        adGuardHost: base?.host ?? '',
        routerIp: parsedUrl?.host ?? '',
        adGuardDnsPort: status.dnsPort,
        changes: deviceChanges,
        store: container.store,
        storeKey: 'adguard_dns_before_${currentProfile.id}',
      ),
      onSaveAddress: (host, port, protocol) async {
        final result = await container.routerSettingsHandler.saveAdGuardAddress(currentProfile.id, host, port, protocol);
        switch (result) {
          case AdGuardAddressSaved(:final profile):
            _updateProfile(profile);
            return null;
          case AdGuardAddressError(:final message):
            return message;
        }
      },
    );
  }

  /// A saved change to this router's settings. AdGuard reads use the new address at once.
  void _updateProfile(RouterProfile updated) {
    final adGuardChanged = updated.adGuardBaseUrl() != currentProfile.adGuardBaseUrl() ||
        updated.adguardUsername != currentProfile.adguardUsername;
    setState(() {
      currentProfile = updated;
      if (adGuardChanged && !isDemo) {
        final password = adGuardStateHolder.getPassword();
        adGuardStateHolder.state.removeListener(_onAdGuard);
        final old = adGuardStateHolder;
        _buildAdGuard();
        if (password != null) adGuardStateHolder.setPassword(password);
        _listenAdGuard();
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    });
  }

  /// Records a one-off router action (backup, restore, software) in the Activity log.
  void _logActivity(String title, String result) => unawaited(container.activityStore
      .add(ActivityEntry(
          time: DateTime.now().millisecondsSinceEpoch, router: currentProfile.name, title: title, result: result, lines: const []))
      .catchError((_) {}));

  Widget _morePage(MorePage page) {
    switch (page) {
      case MoreFeature(:final id):
        final spec = Features.byId(id);
        if (spec == null) return const Padding(padding: EdgeInsets.all(16), child: Note('This page is not available.'));
        if (spec.id == 'services') return ServicesScreen(holder: holderFor(spec), changes: changes, onSignInAgain: signOut);
        final model = switch (homeStateHolder.state.value) {
          HomeLoaded(:final dashboard) || HomeDemoData(:final dashboard) => dashboard.routerName,
          _ => currentProfile.name,
        };
        return FeatureScreen(
          spec: spec,
          holder: holderFor(spec),
          onSignInAgain: signOut,
          routerPageAction: routerPageAction,
          changes: deviceChanges,
          onDevice: (mac) => go(nav.openDevice(mac)),
          routerModel: model,
          routerAddress: parsedUrl?.host ?? '',
          onLiveTraffic: () => go(nav.openMore(const MoreFeature('live'))),
          footer: footerFor(spec.id),
        );
      case MoreRouterPages(:final webUi, :final featureId):
        return RouterWebView(
          routerOrigin: routerOrigin,
          pinnedFingerprint: webPin,
          targetUrl: RouterWebPages.target(routerOrigin, webUi, featureId),
          sessionToken: session.token,
          onConnectionError: () => setState(() => isReconnecting = true),
        );
      case MoreAbout():
        return const AboutScreen();
      case MoreActivity():
        return ActivityScreen(store: container.activityStore);
      case MoreAllDevices():
        return AllDevicesScreen(store: container.deviceCache);
      case MoreDiagnostics():
        return DiagnosticsScreen(run: (tool, host) => runDiagnostic(isDemo ? null : reader, tool, host));
      case MoreSpeedTest():
        return SpeedTestScreen(
          demo: isDemo,
          newTest: () => SpeedTest(isDemo ? DemoSpeedTransport() : CloudflareSpeedTransport()),
        );
      case MoreAppStore():
        return AppStoreScreen(
          backend: isDemo ? DemoStoreBackend() : RouterStoreBackend(toolbox, reader),
          onOpenFeature: openFeature,
          onActivity: _logActivity,
        );
      case MoreBackup():
        return BackupScreen(
          toolbox: toolbox,
          store: container.backupStore,
          routerId: currentProfile.id,
          routerName: currentProfile.name,
          onRestarting: () => setState(() => isReconnecting = true),
          onActivity: _logActivity,
        );
      case MoreSettings():
        return SettingsScreen(
          profile: currentProfile,
          settingsHandler: container.routerSettingsHandler,
          onForgetRouter: () async {
            await container.sessionManager.logout();
            widget.onSignOut();
          },
          onProfileUpdated: _updateProfile,
          probeCertificate: container.sessionManager.probeCertificate,
          securitySection: [
            Watch<ThemeChoice>(container.themeStore.current,
                (context, choice) => AppearanceSection(choice: choice, onChoose: container.themeStore.set)),
            LockSettingsSection(
              lock: container.appLock,
              settings: container.lockSettings,
              secrets: container.secretStore,
              gate: container.biometricGate,
              profileId: currentProfile.id,
            ),
            const SectionBar('Alerts', SfHue.orange),
            AlertsSection(
              container: container,
              profile: currentProfile,
              savedPassword: SavedPassword(
                store: container.secretStore,
                lock: container.appLock,
                gate: container.biometricGate,
                profileId: currentProfile.id,
                kind: SecretKind.router,
                usable: _canUnlock,
              ),
            ),
          ],
        );
    }
  }
}

/// Shown for pages that need a real router while in demo mode.
class _DemoUnavailable extends StatelessWidget {
  const _DemoUnavailable({required this.onLeaveDemo});
  final VoidCallback onLeaveDemo;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SfCard(spacing: 12, children: [
          Row(children: [
            Expanded(child: Text('Not in the demo', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink))),
            const Pill('Demo', tone: PillTone.off),
          ]),
          Text('This page needs a real router. Leave the demo and add your router to use it.',
              style: SfText.sub.copyWith(color: c.muted)),
          GhostButton('Leave the demo', onPressed: onLeaveDemo),
        ]),
      ),
    );
  }
}
