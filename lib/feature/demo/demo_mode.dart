import '../../core/session/session_manager.dart';
import '../../data/profile_repository.dart';
import '../devices/devices.dart';
import '../devices/internet_timer.dart';
import '../router/feature_mappers.dart';
import '../router/feature_models.dart';
import '../router/phase4.dart';
import '../router/router_changes.dart';
import '../router/router_reader.dart';
import '../web/shell_nav.dart';

/// Offline demo ("Demo mode reachable from the first screen, for reviewers"). Every screen shows
/// built-in sample data; nothing is sent to any network. Pages that only make sense on a real
/// router (its own web pages, LuCI, settings) say so instead.
class DemoMode {
  DemoMode._();

  static const profileId = 'shaazifi-demo';

  /// A pretend router. Its address is never contacted in demo mode.
  static final profile = RouterProfile(
    id: profileId,
    name: 'Demo router',
    address: 'https://192.168.1.1/',
    certificateFingerprint: 'DEMO',
    createdAt: 0,
  );

  /// A pretend session so the signed-in screens can open. The token is never sent anywhere.
  static final session = LoggedIn(profile: profile, token: 'demo', timeoutSeconds: 0);

  /// The demo router, or an older profile whose name contains "Demo".
  static bool isDemo(RouterProfile p) => p.id == profileId || p.name.toLowerCase().contains('demo');

  /// Pages under More that need a real router are closed in demo mode.
  static bool pageAvailable(MorePage page) => switch (page) {
        MoreFeature() || MoreDiagnostics() || MoreAbout() || MoreActivity() || MoreAllDevices() => true,
        MoreSpeedTest() || MoreAppStore() => true,
        MoreRouterPages() || MoreSettings() || MoreBackup() => false,
      };
}

/// Applies a confirmed change to the demo data instead of a router.
class DemoRouterChanges {
  DemoRouterChanges(this.devices, this.services);
  final LoadHolder<DeviceList> devices;
  final LoadHolder<FeatureView> Function() services;
  int _ruleNumber = 0;

  ChangeOutcome run(ChangePlan plan) {
    final call = plan.ubusCall;
    if (call?.obj == 'rc' && call?.method == 'init') {
      final name = '${call!.args['name'] ?? ''}';
      final action = '${call.args['action'] ?? ''}';
      if (!Phase4.isAllowedServiceAction(name, action)) return const ChangeFailed('Action unavailable.');
      services().updateDemo((view) => FeatureMappers.services(view.services.map((s) {
            if (s.name != name) return s;
            return switch (action) {
              'start' || 'restart' => RouterService(s.name, s.start, s.enabled, true),
              'stop' => RouterService(s.name, s.start, s.enabled, false),
              'enable' => RouterService(s.name, s.start, true, s.running),
              'disable' => RouterService(s.name, s.start, false, s.running),
              _ => s,
            };
          }).toList()));
    } else if (plan.ops.isNotEmpty && plan.ops.every((op) => op.config == 'firewall')) {
      devices.updateDemo((list) {
        final rules = [...?list.accessRules];
        final timers = {for (final d in list.devices) if (d.timer != null) d.mac: d.timer!};
        for (final op in plan.ops) {
          switch (op) {
            case UciAdd():
              final options = op.values.map((k, v) => MapEntry(k, v is List ? v.whereType<String>().toList() : ['$v']));
              final section = UciSection('demo-rule-${++_ruleNumber}', op.type, options);
              final timer = InternetTimer.read(section, list.zone);
              if (timer != null) timers[timer.mac] = timer;
              final rule = AccessRule.parseRule(section);
              if (rule != null) rules.add(rule);
            case UciSet():
              for (var i = 0; i < rules.length; i++) {
                if (rules[i].id == op.section) rules[i] = rules[i].copyWith(enabled: op.values['enabled'] == '1');
              }
            case UciDelete():
              timers.removeWhere((_, timer) => timer.id == op.section);
              rules.removeWhere((r) => r.id == op.section);
            default:
              break;
          }
        }
        return list.copyWith(
          accessRules: rules,
          devices: list.devices
              .map((d) => d.copyWith(
                  timer: timers[d.mac],
                  clearTimer: !timers.containsKey(d.mac),
                  blocked: rules.any((r) => r.mac == d.mac && r.enabled && !r.scheduled)))
              .toList(),
        );
      });
    } else {
      return const ChangeFailed('This change needs a real router.');
    }
    return const ChangeKept();
  }
}
