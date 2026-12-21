import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/ubus/ubus_client.dart';
import '../../core/util/json.dart';
import '../devices/internet_timer.dart';
import '../home/home_parsers.dart';
import '../home/home_repository.dart';
import '../toolkit/speed_limits.dart';
import 'phase4.dart';
import 'router_reader.dart' show sameList;
import 'wifi_radio.dart';

/*
 * Safe-change core (PROJECT.md invariant 10).
 *
 * Every change to router settings goes: plan -> shown to the user -> confirmed -> staged
 * (uci set/add/delete) -> `uci apply {rollback: true, timeout: 120}` -> service reload if
 * needed -> the app checks it can still reach the router -> `uci confirm`. If the router
 * cannot be reached, the app does not confirm and the router restores the old settings
 * by itself when the 120 s timer ends.
 */

/// A whole file the app owns, replaced in one go (today only the speed limits file).
/// [previous] is what was there before (null: no file), put back if the router rejects the new one.
class FileWrite {
  const FileWrite(this.path, this.content, {this.previous});
  final String path, content;
  final String? previous;
}

/// One staged UCI operation. Values are strings or lists of strings, as UCI stores them.
sealed class UciOp {
  const UciOp(this.config);
  final String config;
}

class UciSet extends UciOp {
  const UciSet(super.config, this.section, this.values);
  final String section;
  final Map<String, Object> values;
}

/// [name] makes a named section (for example network `wwan`); null lets UCI pick one.
class UciAdd extends UciOp {
  const UciAdd(super.config, this.type, this.values, {this.name});
  final String type;
  final Map<String, Object> values;
  final String? name;
}

class UciDelete extends UciOp {
  const UciDelete(super.config, this.section);
  final String section;
}

/// Removes one option from a section (for example a parental schedule's times).
class UciDeleteOption extends UciOp {
  const UciDeleteOption(super.config, this.section, this.option);
  final String section, option;
}

/// Deletes every section of [type] whose options equal [match]. Used only to remove Wi-Fi
/// client links (mode sta): access points never match.
class UciDeleteWhere extends UciOp {
  const UciDeleteWhere(super.config, this.type, this.match);
  final String type;
  final Map<String, String> match;
}

/// One line of the confirmation: what changes, from what, to what.
class ChangeLine {
  const ChangeLine(this.label, this.before, this.after);
  final String label, before, after;
  @override
  bool operator ==(Object o) => o is ChangeLine && o.label == label && o.before == before && o.after == after;
  @override
  int get hashCode => Object.hash(label, before, after);
  @override
  String toString() => 'ChangeLine($label, $before, $after)';
}

/// A service command: (path, arguments).
typedef ServiceCommand = (String, List<String>);

/// A change the user is asked to confirm. [command] is for one-shot actions that are not
/// settings (wake a device): they run once, with no apply and no rollback.
class ChangePlan {
  const ChangePlan({
    required this.title,
    required this.lines,
    required this.ops,
    this.reloadFirewall = false,
    this.note,
    this.command,
    this.extraServices = const [],
    this.longWait = false,
    this.checkInternet = false,
    this.checkDns = false,
    this.ubusCall,
    this.fileWrite,
  });
  final String title;
  final List<ChangeLine> lines;
  final List<UciOp> ops;
  final bool reloadFirewall;
  final String? note;
  final ServiceCommand? command;

  /// Service commands run after the apply (best effort), e.g. restarting miniupnpd.
  final List<ServiceCommand> extraServices;

  /// The phone is expected to drop off (Wi-Fi name or password change), so the app keeps
  /// checking for longer before giving up, still inside the router's 120 s undo timer.
  final bool longWait;

  /// After the change, the internet (WAN) must come back up with an address before the app keeps it.
  final bool checkInternet;

  /// After the change, the router must still look up a name through its own DNS before the app keeps it.
  final bool checkDns;

  /// A one-shot router action (service, password, reboot): runs once, no apply, no undo.
  final UbusCall? ubusCall;

  /// Replaces one app-owned firewall file, checks it with `fw4 check`, then reloads the firewall.
  /// No uci apply: the firewall keeps its old rules if the file is refused.
  final FileWrite? fileWrite;

  /// All service commands to run after the apply, in order.
  List<ServiceCommand> get services => [
        if (reloadFirewall) ('/etc/init.d/firewall', const ['reload']),
        ...extraServices,
      ];
}

sealed class PlanResult {
  const PlanResult();
}

class PlanReady extends PlanResult {
  const PlanReady(this.plan);
  final ChangePlan plan;
}

class PlanInvalid extends PlanResult {
  const PlanInvalid(this.message);
  final String message;
  @override
  String toString() => 'PlanInvalid($message)';
}

sealed class ChangeOutcome {
  const ChangeOutcome();
}

/// Applied and confirmed (or the one-shot command ran).
class ChangeKept extends ChangeOutcome {
  const ChangeKept();
}

/// The app lost the router after applying; it did not confirm, so the router undoes the change.
class ChangeLostConnection extends ChangeOutcome {
  const ChangeLostConnection();
}

/// The router answered but the internet did not come back; the router undoes the change.
class ChangeInternetNotBack extends ChangeOutcome {
  const ChangeInternetNotBack();
}

/// The router answered but could no longer look up names; the router undoes the change.
class ChangeDnsNotWorking extends ChangeOutcome {
  const ChangeDnsNotWorking();
}

class ChangeFailed extends ChangeOutcome {
  const ChangeFailed(this.message);
  final String message;
}

/// What native changes may touch, per config.
class ConfigRule {
  const ConfigRule({
    this.addTypes = const {},
    required this.setOptions,
    this.deleteSections = false,
    this.deleteOptions = const {},
    this.addOptions,
  });
  final Set<String> addTypes;
  final Set<String> setOptions;
  final bool deleteSections;
  final Set<String> deleteOptions;

  /// Options allowed when adding a section; defaults to [setOptions].
  final Set<String>? addOptions;
}

bool _sameKeys(JsonMap m, Set<String> keys) => m.length == keys.length && keys.every(m.containsKey);

/// The only path that changes router settings. Like the reader, every call is checked against
/// a fixed list first; anything else is refused before sending.
class RouterWriter {
  RouterWriter(this._caller);
  final UbusCaller _caller;

  static const _firewallOptions = {
    'name', 'src', 'dest', 'src_mac', 'proto', 'target', 'enabled', //
    'src_dport', 'dest_ip', 'dest_port', 'weekdays', 'start_time', 'stop_time',
  };

  static final Map<String, ConfigRule> rules = {
    'dhcp': const ConfigRule(
        addTypes: {'host'},
        setOptions: {'mac', 'ip', 'name', 'start', 'limit', 'leasetime', 'server', 'noresolv'},
        addOptions: {'mac', 'ip', 'name'},
        deleteSections: true,
        deleteOptions: {'server', 'noresolv'}),
    'firewall': ConfigRule(
      addTypes: const {'rule', 'redirect'},
      setOptions: {..._firewallOptions, 'network', 'input', 'output', 'forward', 'masq', 'mtu_fix'},
      addOptions: _firewallOptions,
      deleteSections: true,
      deleteOptions: const {'weekdays', 'start_time', 'stop_time'},
    ),
    'wireless': const ConfigRule(
      addTypes: {'wifi-iface'},
      setOptions: {'disabled', 'ssid', 'key', 'channel', 'htmode', 'country', 'txpower', 'macfilter', 'maclist'},
      addOptions: {'device', 'mode', 'network', 'ssid', 'encryption', 'key'},
      deleteOptions: {'txpower', 'maclist'},
    ),
    'system': const ConfigRule(setOptions: {'hostname', 'zonename', 'timezone'}),
    'minidlna': const ConfigRule(setOptions: {'enabled'}),
    'adblock': const ConfigRule(setOptions: {'adb_enabled'}),
    'banip': const ConfigRule(setOptions: {'ban_enabled'}),
    'openvpn': const ConfigRule(setOptions: {'enabled'}),
    'upnpd': const ConfigRule(setOptions: {'enabled', 'enable_upnp', 'enable_natpmp'}),
    'ddns': const ConfigRule(setOptions: {'enabled'}),
    'sqm': const ConfigRule(setOptions: {'enabled', 'download', 'upload'}),
  };

  /// The DNS check run after a [ChangePlan.checkDns] change: one lookup through the router's own DNS.
  static const dnsCheck = ('/usr/bin/nslookup', ['openwrt.org', '127.0.0.1']);

  static Set<String> get writableConfigs => rules.keys.toSet();

  /// Service commands allowed after an apply.
  static const _services = {
    '/etc/init.d/firewall reload',
    '/etc/init.d/miniupnpd restart',
    '/etc/init.d/miniupnpd stop',
    '/etc/init.d/miniupnpd enable',
    '/etc/init.d/ddns reload',
    '/etc/init.d/sqm restart',
    '/etc/init.d/minidlna restart',
    '/etc/init.d/minidlna stop',
    '/etc/init.d/minidlna enable',
    '/etc/init.d/dnsmasq restart',
  };

  static bool isAllowedService(String command, List<String> params) =>
      params.length == 1 && _services.contains('$command ${params[0]}');

  /// Internet settings that may be changed on the `wan` interface. Never `disabled`, never the LAN.
  static const _wanOptions = {'proto', 'ipaddr', 'netmask', 'gateway', 'dns', 'peerdns', 'username', 'password'};

  static bool _networkSetAllowed(String section, Set<String> keys) => switch (section) {
        'lan' || 'loopback' => false,
        'wan' => _wanOptions.containsAll(keys),
        _ => keys.length == 1 && keys.contains('disabled'),
      };

  static const rollbackSeconds = 120;

  static final _mac = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');

  static bool isAllowedWrite(String ubusObject, String method, JsonMap args) {
    String? str(String k) => asStr(args[k]);
    final rule = str('config') == null ? null : rules[str('config')];
    final valueKeys = asObj(args['values'])?.keys.toSet();
    switch ('$ubusObject $method') {
      case 'uci set':
        if (!_sameKeys(args, {'config', 'section', 'values'}) || valueKeys == null || valueKeys.isEmpty) return false;
        final section = str('section');
        if (section == null) return false;
        if (str('config') == 'network') return _networkSetAllowed(section, valueKeys);
        // Flow offloading may only be turned off (it lets traffic skip speed limits).
        if (str('config') == 'firewall' && valueKeys.any((k) => k.startsWith('flow_offloading'))) {
          final values = asObj(args['values'])!;
          return valueKeys.every((k) => k == 'flow_offloading' || k == 'flow_offloading_hw') &&
              values.values.every((v) => v == '0');
        }
        return rule != null && rule.setOptions.containsAll(valueKeys);
      case 'uci add':
        final values = asObj(args['values']);
        if (values == null) return false;
        if (str('config') == 'network' && str('type') == 'route') {
          return _sameKeys(args, {'config', 'type', 'values'}) &&
              values.keys.toSet().containsAll({'interface', 'target'}) &&
              {'interface', 'target', 'gateway', 'metric'}.containsAll(values.keys);
        }
        if (str('config') == 'network') {
          return _sameKeys(args, {'config', 'type', 'name', 'values'}) &&
              str('type') == 'interface' &&
              str('name') == WifiRadio.clientNetwork &&
              _sameKeys(values, {'proto'}) &&
              values['proto'] == 'dhcp';
        }
        if (!_sameKeys(args, {'config', 'type', 'values'}) || rule == null || !rule.addTypes.contains(str('type'))) {
          return false;
        }
        if (str('config') == 'firewall' && values.containsKey('start_date')) {
          return str('type') == 'rule' && isTimerRule(values);
        }
        if (str('config') == 'wireless' && values['mode'] != 'sta') return false;
        return valueKeys != null && (rule.addOptions ?? rule.setOptions).containsAll(valueKeys);
      case 'uci delete':
        if (_sameKeys(args, {'config', 'type', 'match'}) && str('config') == 'network') {
          final match = asObj(args['match']);
          if (match == null) return false;
          return str('type') == 'route' && _sameKeys(match, {'interface', 'target'});
        }
        if (str('config') == 'network') {
          return _sameKeys(args, {'config', 'section'}) && str('section') == WifiRadio.clientNetwork;
        }
        if (_sameKeys(args, {'config', 'type', 'match'})) {
          final match = asObj(args['match']);
          if (match == null) return false;
          return str('config') == 'wireless' &&
              str('type') == 'wifi-iface' &&
              _sameKeys(match, {'mode'}) &&
              match['mode'] == 'sta';
        }
        if (rule == null || str('section') == null) return false;
        if (_sameKeys(args, {'config', 'section'})) return rule.deleteSections;
        if (_sameKeys(args, {'config', 'section', 'option'})) return rule.deleteOptions.contains(str('option'));
        return false;
      case 'uci revert':
        return _sameKeys(args, {'config'}) && (writableConfigs.contains(str('config')) || str('config') == 'network');
      case 'uci apply':
        return _sameKeys(args, {'rollback', 'timeout'}) && args['rollback'] == true && args['timeout'] == rollbackSeconds;
      case 'uci confirm' || 'uci rollback' || 'system board' || 'system reboot' || 'network.interface dump':
        return args.isEmpty;
      case 'rc init':
        final name = str('name'), action = str('action');
        return _sameKeys(args, {'name', 'action'}) &&
            name != null &&
            action != null &&
            Phase4.isAllowedServiceAction(name, action);
      case 'file write':
        // Only the speed limits file, and only as the app itself writes it.
        final data = str('data');
        return _sameKeys(args, {'path', 'data'}) &&
            str('path') == SpeedLimits.path &&
            data != null &&
            SpeedLimits.isOwnFile(data);
      case 'luci setPassword':
        return _sameKeys(args, {'username', 'password'}) &&
            str('username') == 'root' &&
            (str('password')?.isNotEmpty ?? false);
      case 'file exec':
        final command = str('command');
        final rawParams = asArr(args['params']);
        if (command == null || rawParams == null || rawParams.any((p) => p is! String)) return false;
        final params = rawParams.cast<String>();
        if (!_sameKeys(args, {'command', 'params'})) return false;
        if (isAllowedService(command, params)) return true;
        if (command == dnsCheck.$1 && sameList(params, dnsCheck.$2)) return true;
        if (command == SpeedLimits.check.$1 && sameList(params, SpeedLimits.check.$2)) return true;
        if (command == '/usr/bin/etherwake' || command == '/usr/bin/ether-wake') {
          return params.length == 3 && params[0] == '-i' && params[1] == 'br-lan' && _mac.hasMatch(params[2]);
        }
        return false;
    }
    return false;
  }

  static JsonMap _toJson(Map<String, Object> values) => {
        for (final MapEntry(:key, :value) in values.entries)
          key: value is List ? [for (final v in value) v.toString()] : value.toString(),
      };

  static (String, JsonMap) argsFor(UciOp op) => switch (op) {
        UciSet() => ('set', {'config': op.config, 'section': op.section, 'values': _toJson(op.values)}),
        UciAdd() => (
            'add',
            {'config': op.config, 'type': op.type, if (op.name != null) 'name': op.name, 'values': _toJson(op.values)}
          ),
        UciDelete() => ('delete', {'config': op.config, 'section': op.section}),
        UciDeleteOption() => ('delete', {'config': op.config, 'section': op.section, 'option': op.option}),
        UciDeleteWhere() => ('delete', {'config': op.config, 'type': op.type, 'match': Map<String, dynamic>.of(op.match)}),
      };

  Future<JsonMap> send(String ubusObject, String method, JsonMap args) {
    if (!isAllowedWrite(ubusObject, method, args)) throw StateError('Changes may not call $ubusObject $method');
    return _caller.call(ubusObject, method, args);
  }
}

/// Runs a confirmed [ChangePlan] with the router's rollback safety net.
class SafeChangeRunner {
  SafeChangeRunner(
    this._writer, {
    this.probeAttempts = 10,
    this.probeDelay = const Duration(seconds: 3),
    this.longWaitAttempts = 33,
    this.internetAttempts = 20,
    Future<void> Function(Duration)? delay,
  }) : _delay = delay ?? Future<void>.delayed;

  final RouterWriter _writer;
  final int probeAttempts;
  final Duration probeDelay;

  /// About 100 s at 3 s apart: inside the router's 120 s undo timer.
  final int longWaitAttempts;

  /// About 60 s at 3 s apart for the internet to come back after a WAN change.
  final int internetAttempts;
  final Future<void> Function(Duration) _delay;

  Future<ChangeOutcome> run(ChangePlan plan) async {
    final call = plan.ubusCall;
    if (call != null) {
      try {
        final reply = await _writer.send(call.obj, call.method, Map<String, dynamic>.of(call.args));
        // luci setPassword answers {result: true/false}; other actions answer nothing on success.
        return reply['result'] == false ? const ChangeFailed('The router refused the change.') : const ChangeKept();
      } on IOException catch (e) {
        // A reboot may cut the connection before the answer arrives.
        return call.method == 'reboot' ? const ChangeKept() : ChangeFailed(_describe(e));
      }
    }
    final command = plan.command;
    if (command != null) {
      try {
        final reply = await _writer.send('file', 'exec', {'command': command.$1, 'params': command.$2});
        final code = asIntOrNull(reply['code']) ?? 0;
        return code == 0
            ? const ChangeKept()
            : ChangeFailed(asStr(reply['stderr'])?.nullIfBlank ?? 'The command ended with code $code.');
      } on IOException catch (e) {
        return ChangeFailed(_describe(e));
      }
    }

    final file = plan.fileWrite;
    if (file != null) return _runFile(file);

    final staged = <String>{};
    try {
      for (final op in plan.ops) {
        staged.add(op.config);
        final (method, args) = RouterWriter.argsFor(op);
        await _writer.send('uci', method, args);
      }
    } on IOException catch (e) {
      await _revert(staged);
      return ChangeFailed(_describe(e));
    }

    try {
      await _writer.send('uci', 'apply', {'rollback': true, 'timeout': RouterWriter.rollbackSeconds});
    } on IOException catch (e) {
      await _revert(staged);
      return ChangeFailed(_describe(e));
    }

    // Services that need a nudge after the apply. Best effort.
    for (final (cmd, params) in plan.services) {
      try {
        await _writer.send('file', 'exec', {'command': cmd, 'params': params});
      } on IOException {
        // ignore
      }
    }

    // Only keep the change once the app can still reach the router.
    final attempts = plan.longWait ? longWaitAttempts : probeAttempts;
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (attempt > 0) await _delay(probeDelay);
      bool reachable;
      try {
        await _writer.send('system', 'board', {});
        reachable = true;
      } on IOException {
        reachable = false;
      }
      if (reachable) {
        if (plan.checkInternet && !await _internetCameBack()) return const ChangeInternetNotBack();
        if (plan.checkDns && !await _dnsWorks()) return const ChangeDnsNotWorking();
        try {
          await _writer.send('uci', 'confirm', {});
          return const ChangeKept();
        } on IOException {
          return const ChangeLostConnection();
        }
      }
    }
    return const ChangeLostConnection();
  }

  /// Replace the file, let `fw4 check` judge it (old file back if not), reload the firewall,
  /// and make sure the router still answers.
  Future<ChangeOutcome> _runFile(FileWrite file) async {
    final previous = file.previous ?? SpeedLimits.render(const []);
    try {
      await _writer.send('file', 'write', {'path': file.path, 'data': file.content});
    } on UbusAccessDenied {
      return const ChangeFailed("The router's permission list doesn't let the app save this yet. "
          'Install the updated ZashFi permission file on the router once.');
    } on IOException catch (e) {
      return ChangeFailed(_describe(e));
    }
    Future<void> putBack() async {
      try {
        await _writer.send('file', 'write', {'path': file.path, 'data': previous});
      } on IOException {
        // ignore
      }
    }

    try {
      final (cmd, params) = SpeedLimits.check;
      final reply = await _writer.send('file', 'exec', {'command': cmd, 'params': params});
      if ((asIntOrNull(reply['code']) ?? 1) != 0) {
        await putBack();
        return const ChangeFailed("The router's firewall didn't accept the new rules, so nothing changed.");
      }
    } on IOException catch (e) {
      await putBack();
      return ChangeFailed(_describe(e));
    }
    try {
      await _writer.send('file', 'exec', {'command': '/etc/init.d/firewall', 'params': ['reload']});
    } on IOException {
      // The reload may drop the answer; the probe below tells.
    }
    for (var attempt = 0; attempt < probeAttempts; attempt++) {
      if (attempt > 0) await _delay(probeDelay);
      try {
        await _writer.send('system', 'board', {});
        return const ChangeKept();
      } on IOException {
        // keep trying
      }
    }
    return const ChangeLostConnection();
  }

  /// True once `network.interface dump` shows the WAN up with an IPv4 address.
  Future<bool> _internetCameBack() async {
    for (var attempt = 0; attempt < internetAttempts; attempt++) {
      if (attempt > 0) await _delay(probeDelay);
      try {
        final wan = HomeParsers.parseWan(await _writer.send('network.interface', 'dump', {}));
        if (wan.up && wan.ipv4 != null) return true;
      } on IOException {
        // keep trying
      }
    }
    return false;
  }

  /// True once the router resolves a name through its own DNS (dnsmasq may take a moment to restart).
  Future<bool> _dnsWorks() async {
    for (var attempt = 0; attempt < 6; attempt++) {
      if (attempt > 0) await _delay(probeDelay);
      try {
        final (cmd, params) = RouterWriter.dnsCheck;
        final reply = await _writer.send('file', 'exec', {'command': cmd, 'params': params});
        final out = contentOf(reply['stdout']) ?? '';
        if ((asIntOrNull(reply['code']) ?? 1) == 0 && out.contains('Name:')) return true;
      } on IOException {
        // keep trying
      }
    }
    return false;
  }

  Future<void> _revert(Set<String> configs) async {
    for (final config in configs) {
      try {
        await _writer.send('uci', 'revert', {'config': config});
      } on IOException {
        // ignore
      }
    }
  }

  String _describe(IOException e) => switch (e) {
        UbusAccessDenied() => 'The router did not allow this change.',
        UbusNetworkError() || UbusHttpError() => 'Lost the connection to the router. Nothing was changed.',
        UbusRpcError(:final code) => 'The router refused the change (code $code).',
        _ => 'The change did not go through: $e',
      };
}

sealed class ChangeUiState {
  const ChangeUiState();
}

class ChangeIdle extends ChangeUiState {
  const ChangeIdle();
}

class ChangeConfirming extends ChangeUiState {
  const ChangeConfirming(this.plan);
  final ChangePlan plan;
}

class ChangeRunning extends ChangeUiState {
  const ChangeRunning(this.plan);
  final ChangePlan plan;
}

class ChangeDone extends ChangeUiState {
  const ChangeDone(this.outcome);
  final ChangeOutcome outcome;
}

/// Screen-side state for one change at a time. [request] only shows the plan; nothing is sent
/// to the router until [confirm].
class ChangeController {
  ChangeController(this._runPlan, {Future<void> Function()? onKept, Future<void> Function(ChangePlan, ChangeOutcome)? onDone})
      : _onKept = onKept,
        _onDone = onDone;

  ChangeController.withRunner(SafeChangeRunner runner,
      {Future<void> Function()? onKept, Future<void> Function(ChangePlan, ChangeOutcome)? onDone})
      : this(runner.run, onKept: onKept, onDone: onDone);

  final Future<ChangeOutcome> Function(ChangePlan) _runPlan;
  final Future<void> Function()? _onKept;
  final Future<void> Function(ChangePlan, ChangeOutcome)? _onDone;

  final ValueNotifier<ChangeUiState> state = ValueNotifier(const ChangeIdle());

  void request(ChangePlan plan) {
    if (state.value is ChangeRunning) return;
    state.value = ChangeConfirming(plan);
  }

  /// Shows a [PlanResult]: the plan for confirmation, or returns the message when invalid.
  String? requestResult(PlanResult r) => switch (r) {
        PlanReady(:final plan) => (() {
            request(plan);
            return null;
          })(),
        PlanInvalid(:final message) => message,
      };

  void cancel() {
    if (state.value is ChangeConfirming) state.value = const ChangeIdle();
  }

  Future<void> confirm() async {
    final s = state.value;
    if (s is! ChangeConfirming) return;
    state.value = ChangeRunning(s.plan);
    final outcome = await _runPlan(s.plan);
    state.value = ChangeDone(outcome);
    try {
      await _onDone?.call(s.plan, outcome);
    } catch (_) {
      // the activity log is best effort
    }
    if (outcome is ChangeKept) await _onKept?.call();
  }

  void dismiss() {
    if (state.value is ChangeDone) state.value = const ChangeIdle();
  }

  void dispose() => state.dispose();
}
