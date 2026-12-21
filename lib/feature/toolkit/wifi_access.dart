import '../router/router_changes.dart';

/*
 * Who may join a Wi-Fi network, by device (hardware address). OpenWrt keeps this on the
 * network's `wifi-iface` section:
 *
 *   option macfilter 'disable' | 'allow' | 'deny'
 *   list   maclist   'AA:BB:CC:DD:EE:FF'
 *
 * "allow" lets only the listed devices join; "deny" keeps the listed devices out.
 *
 * The phone running the app must never shut itself out: on an allow list it is always on the
 * list, and on a block list it can never be added. The change also goes through the usual
 * apply-with-undo, so if the phone does lose the router, the router puts the old list back.
 */

enum WifiAccessMode {
  everyone('disable', 'Everyone with the password'),
  onlyListed('allow', 'Only the devices you pick'),
  blockListed('deny', 'Everyone except blocked devices');

  const WifiAccessMode(this.uci, this.label);
  final String uci, label;

  static WifiAccessMode parse(String? v) => switch (v?.toLowerCase()) {
        'allow' => onlyListed,
        'deny' => blockListed,
        _ => everyone,
      };
}

class WifiAccess {
  const WifiAccess({required this.section, required this.networkName, required this.mode, required this.list});
  final String section, networkName;
  final WifiAccessMode mode;

  /// Upper-case hardware addresses, as the router lists them.
  final List<String> list;

  bool lists(String mac) => list.contains(mac.toUpperCase());

  /// Whether a device may join under the current setting.
  bool admits(String mac) => switch (mode) {
        WifiAccessMode.everyone => true,
        WifiAccessMode.onlyListed => lists(mac),
        WifiAccessMode.blockListed => !lists(mac),
      };
}

class WifiAccessChanges {
  WifiAccessChanges._();

  static final _mac = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');

  static List<String> normalise(Iterable<String> macs) =>
      {for (final m in macs) if (_mac.hasMatch(m.trim())) m.trim().toUpperCase()}.toList()..sort();

  static String _modeLine(WifiAccessMode m, int count) => switch (m) {
        WifiAccessMode.everyone => 'Everyone',
        WifiAccessMode.onlyListed => 'Only $count chosen device${count == 1 ? '' : 's'}',
        WifiAccessMode.blockListed => '$count blocked device${count == 1 ? '' : 's'}',
      };

  /// Sets the mode and list in one change.
  ///
  /// [phoneMac] is this phone's hardware address on the router, when the app could work it out.
  /// [phoneOnThisNetwork] is true when the phone is connected through this very network.
  static PlanResult set(WifiAccess current, WifiAccessMode mode, Iterable<String> macs,
      {String? phoneMac, bool phoneOnThisNetwork = false}) {
    var list = normalise(macs);
    final phone = phoneMac?.toUpperCase();
    if (mode == WifiAccessMode.onlyListed) {
      if (phoneOnThisNetwork && phone == null) {
        return const PlanInvalid("This phone is on this Wi-Fi but the app can't tell its hardware address, so an "
            'allow list could lock it out. Make the change from another network, or use a block list instead.');
      }
      // The phone always stays on an allow list.
      if (phone != null && !list.contains(phone)) list = normalise([...list, phone]);
      if (list.isEmpty) return const PlanInvalid('Pick at least one device that may join.');
    }
    if (mode == WifiAccessMode.blockListed) {
      if (phone != null && list.contains(phone)) return const PlanInvalid("This phone can't block itself.");
      if (list.isEmpty) return const PlanInvalid('Pick at least one device to block.');
    }
    if (mode == WifiAccessMode.everyone) list = const [];
    final same = mode == current.mode && (mode == WifiAccessMode.everyone || _sameList(list, normalise(current.list)));
    if (same) return const PlanInvalid('Nothing to change.');
    final values = <String, Object>{'macfilter': mode.uci};
    return PlanReady(ChangePlan(
      title: mode == WifiAccessMode.everyone
          ? 'Let every device join ${current.networkName}?'
          : 'Change who can join ${current.networkName}?',
      lines: [
        ChangeLine('Who can join', _modeLine(current.mode, current.list.length), _modeLine(mode, list.length)),
      ],
      ops: [
        UciSet('wireless', current.section, values),
        if (list.isEmpty)
          UciDeleteOption('wireless', current.section, 'maclist')
        else
          UciSet('wireless', current.section, {'maclist': list}),
      ],
      longWait: phoneOnThisNetwork,
      note: [
        'Devices already connected may drop for a few seconds while the Wi-Fi restarts.',
        if (mode == WifiAccessMode.onlyListed && phone != null) 'This phone stays on the list so you keep access.',
        'If this phone loses the router, the router puts the old setting back within 2 minutes.',
      ].join(' '),
    ));
  }

  /// One-tap block or unblock of a single device, keeping the rest of the setting.
  static PlanResult toggleDevice(WifiAccess current, String mac, String deviceName, {String? phoneMac, bool phoneOnThisNetwork = false}) {
    final m = mac.toUpperCase();
    switch (current.mode) {
      case WifiAccessMode.everyone:
        return set(current, WifiAccessMode.blockListed, [m], phoneMac: phoneMac, phoneOnThisNetwork: phoneOnThisNetwork);
      case WifiAccessMode.blockListed:
        final next = current.lists(m) ? current.list.where((x) => x != m) : [...current.list, m];
        if (next.isEmpty) return set(current, WifiAccessMode.everyone, const []);
        return set(current, WifiAccessMode.blockListed, next, phoneMac: phoneMac, phoneOnThisNetwork: phoneOnThisNetwork);
      case WifiAccessMode.onlyListed:
        final next = current.lists(m) ? current.list.where((x) => x != m) : [...current.list, m];
        if (phoneMac != null && m == phoneMac.toUpperCase() && current.lists(m)) {
          return PlanInvalid("$deviceName is this phone. It has to stay on the list so you don't lock yourself out.");
        }
        return set(current, WifiAccessMode.onlyListed, next, phoneMac: phoneMac, phoneOnThisNetwork: phoneOnThisNetwork);
    }
  }

  static bool _sameList(List<String> a, List<String> b) => a.length == b.length && a.every(b.contains);
}
