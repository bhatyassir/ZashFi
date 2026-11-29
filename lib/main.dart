import 'dart:async';

import 'package:material_ui/material_ui.dart' hide FormField;
import 'package:workmanager/workmanager.dart';

import 'app_container.dart';
import 'core/platform/native_bridge.dart';
import 'data/profile_repository.dart';
import 'feature/alerts/alerts.dart';
import 'feature/demo/demo_mode.dart';
import 'feature/quick/quick_action.dart';
import 'feature/routers/ui/routers_screens.dart';
import 'feature/settings/ui/settings_screens.dart';
import 'feature/web/ui/router_shell.dart';
import 'ui/common/common.dart';
import 'ui/theme/theme.dart';
import 'ui/theme/tokens.dart';

/// Background alert check (WorkManager). Runs without the UI.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, _) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      final container = await AppContainer.open();
      await runAlertCheck(container.alertDeps());
    } catch (_) {
      // A failed check waits for the next run; nothing to retry here.
    }
    return true;
  });
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final container = await AppContainer.open();
  container.pinSavedRouters();
  final (enabled, timeout) = container.lockSettings.load();
  container.appLock.configure(enabled, timeout);
  try {
    await Workmanager().initialize(callbackDispatcher);
  } catch (_) {
    // Not available on this platform.
  }
  runApp(ZashFiApp(container: container));
}

class ZashFiApp extends StatefulWidget {
  const ZashFiApp({super.key, required this.container});
  final AppContainer container;
  @override
  State<ZashFiApp> createState() => _ZashFiAppState();
}

class _ZashFiAppState extends State<ZashFiApp> with WidgetsBindingObserver {
  AppContainer get container => widget.container;
  RouterProfile? selected;
  bool demo = false;
  QuickAction? quickAction;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _takeLaunchAction();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        container.appLock.onAppStopped();
      case AppLifecycleState.resumed:
        container.appLock.onAppStarted();
        _takeLaunchAction();
      default:
        break;
    }
  }

  /// A Quick Settings tile opened the app: go to its screen on the only saved router.
  Future<void> _takeLaunchAction() async {
    final action = QuickAction.parse((await NativeBridge.takeLaunchAction())?[QuickAction.extra]);
    if (action == null || !mounted) return;
    final router = QuickAction.routerFor(container.profileRepository.profiles.value);
    setState(() {
      quickAction = action;
      if (router != null && selected?.id != router.id) {
        selected = router;
        demo = false;
      }
    });
  }

  void _home() => setState(() {
        selected = null;
        demo = false;
      });

  @override
  Widget build(BuildContext context) {
    return Watch<ThemeChoice>(container.themeStore.current, (context, choice) {
      final systemDark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
      final dark = choice.isDark(systemDark);
      return MaterialApp(
        title: appName,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(false),
        darkTheme: buildTheme(true),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        builder: (context, child) => SfTheme(
          colors: dark ? SfTokens.dark : SfTokens.light,
          child: Watch<bool>(container.appLock.locked, (context, locked) {
            return Stack(children: [
              child!,
              if (locked) Positioned.fill(child: LockScreen(lock: container.appLock, gate: container.biometricGate)),
            ]);
          }),
        ),
        home: _page(),
      );
    });
  }

  Widget _page() {
    if (demo) {
      return RouterShell(
        key: const ValueKey('demo'),
        container: container,
        profile: DemoMode.profile,
        session: DemoMode.session,
        onSignOut: _home,
      );
    }
    final profile = selected;
    if (profile != null) {
      return SignInScreen(
        key: ValueKey(profile.id),
        container: container,
        profile: profile,
        quickAction: quickAction,
        onQuickActionUsed: () => quickAction = null,
        onBack: _home,
      );
    }
    return RoutersScreen(
      container: container,
      onSelectProfile: (p) => setState(() => selected = p),
      onTryDemo: () => setState(() => demo = true),
    );
  }
}
