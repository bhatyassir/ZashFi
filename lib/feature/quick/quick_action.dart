import '../../data/profile_repository.dart';
import '../demo/demo_mode.dart';
import '../web/shell_nav.dart';

/// Quick Settings tiles: "Pause AdGuard 10 min" and "Guest Wi-Fi". A tile is only a shortcut:
/// it opens the app at the right screen. Nothing changes until the owner signs in and confirms
/// the change in the app's usual dialog. The launch carries only the shortcut's name, never a
/// password, token or router address.
enum QuickAction {
  adguardPause('adguard_pause'),
  guestWifi('guest_wifi');

  const QuickAction(this.key);
  final String key;

  static const extra = 'com.shaazifi.app.QUICK_ACTION';
  static const pauseMs = 10 * 60000;

  /// Where the signed-in app opens for this shortcut.
  ShellNavState startNav() => switch (this) {
        adguardPause => const ShellNavState().select(MainTab.adGuard),
        guestWifi => const ShellNavState().openWifiFeature('guest'),
      };

  static QuickAction? parse(String? value) {
    for (final a in values) {
      if (a.key == value) return a;
    }
    return null;
  }

  /// Everything the launch carries.
  static Map<String, String> extrasFor(QuickAction action) => {extra: action.key};

  /// The router a shortcut uses: the only saved real router. With several, the owner picks.
  static RouterProfile? routerFor(List<RouterProfile> profiles) {
    final real = profiles.where((p) => !DemoMode.isDemo(p)).toList();
    return real.length == 1 ? real.single : null;
  }
}
