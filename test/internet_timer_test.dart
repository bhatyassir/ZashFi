import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zashfi/feature/demo/demo_mode.dart';
import 'package:zashfi/feature/devices/devices.dart';
import 'package:zashfi/feature/devices/ui/devices_screens.dart';
import 'package:zashfi/feature/router/feature_models.dart';
import 'package:zashfi/feature/router/router_changes.dart';
import 'package:zashfi/feature/router/router_reader.dart';
import 'package:zashfi/ui/common/common.dart';
import 'package:zashfi/ui/theme/theme.dart';

void main() {
  const mac = '02:00:00:00:00:01';
  const tv = Device(mac, 'TV', '', true, Connection.wired, null, false);
  final now = DateTime.utc(2027, 1, 1, 22, 45);

  testWidgets('parental controls review and apply a timer before offering cancel or replace', (tester) async {
    final holder = LoadHolder<DeviceList>(() async => throw StateError('Network'), demo: demoDevices);
    final demo = DemoRouterChanges(holder, () => throw StateError('Services'));
    final controller = ChangeController((plan) async => demo.run(plan));
    addTearDown(controller.dispose);
    addTearDown(holder.dispose);
    await holder.reload();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(false),
        builder: (_, child) => SfTheme(colors: SfTokens.light, child: child!),
        home: Scaffold(
          body: ChangeHost(
            controller: controller,
            demo: true,
            child: ParentalScreen(
              holder: holder,
              selectedMac: mac,
              profileId: null,
              drafts: const [],
              changes: controller,
              onSignInAgain: () {},
              onProfile: (_) {},
              onAssign: (_) {},
              onSelect: (_) {},
              onCreate: (_) {},
              onDiscard: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow internet for…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, '15');
    await tester.ensureVisible(find.text('Review'));
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.textContaining('phone time'), findsOneWidget);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    controller.dismiss();
    await tester.pumpAndSettle();
    expect(find.text('Replace timer'), findsOneWidget);
    expect(find.text('Cancel timer'), findsOneWidget);
  });

  test('review crosses midnight, waits for confirmation and preserves schedules', () async {
    const rules = [
      AccessRule('paused', mac, true),
      AccessRule('scheduled', mac, true, days: 'Mon'),
      AccessRule('other', '02:00:00:00:00:02', true),
    ];
    final sent = <ChangePlan>[];
    final controller = ChangeController((plan) async {
      sent.add(plan);
      return const ChangeKept();
    });
    addTearDown(controller.dispose);
    final result = allowInternetFor(tv, rules, 95, 'UTC', now: now);
    controller.requestResult(result);
    expect(sent, isEmpty);
    expect(controller.state.value, isA<ChangeConfirming>());
    await controller.confirm();
    final plan = sent.single;
    expect(plan.reloadFirewall, isTrue);
    expect(plan.ops, hasLength(2));
    expect((plan.ops.first as UciSet).section, 'paused');
    final add = plan.ops.last as UciAdd;
    expect(add.values['start_date'], '2027-01-02T00:20:00');
    final (method, args) = RouterWriter.argsFor(add);
    expect(RouterWriter.isAllowedWrite('uci', method, args), isTrue);
    expect(RouterWriter.isAllowedWrite('uci', method, {...args, 'type': 'redirect'}), isFalse);
    for (final date in ['2027-02-30T12:00:00', '2038-01-01T00:00:00', '12:00']) {
      expect(
        RouterWriter.isAllowedWrite('uci', method, {
          ...args,
          'values': {...add.values, 'start_date': date},
        }),
        isFalse,
      );
    }
  });

  test('Android timer survives a device refresh, replacement and resume', () {
    const options = {
      'name': ['ZashFi internet timer'],
      'src': ['lan'],
      'dest': ['wan'],
      'proto': ['all'],
      'target': ['REJECT'],
      'enabled': ['1'],
      'src_mac': [mac],
      'start_date': ['2027-01-02T04:30:00'],
    };
    const firewall = UciConfig([UciSection('old', 'rule', options)]);
    final list = DevicesParsers.merge(null, null, {}, false, null, firewall, zone: 'Asia/Kolkata');
    final device = list.withNetworks(null, firewall).devices.single;
    final end = now.add(const Duration(minutes: 15));
    expect(device.timer!.end, end);
    expect(list.accessRules, isEmpty);
    final plan = (allowInternetFor(device, [], 30, list.zone, now: now) as PlanReady).plan;
    expect((plan.ops.first as UciDelete).section, 'old');
    expect((plan.ops.last as UciAdd).values['start_date'], '2027-01-02T04:45:00');
    final resume = (changeInternet(device, [], now: end) as PlanReady).plan;
    expect((resume.ops.single as UciDelete).section, 'old');
    final pause = (changeInternet(device, [], now: now) as PlanReady).plan;
    expect(pause.ops.whereType<UciDelete>().single.section, 'old');
    expect(pause.ops.whereType<UciAdd>().single.values, isNot(contains('start_date')));
  });

  test('validates duration, router time zone, DST overlap, LAN and family pause', () {
    for (final minutes in [1, 10080]) {
      expect(allowInternetFor(tv, [], minutes, 'UTC', now: now), isA<PlanReady>());
    }
    for (final minutes in [0, 10081]) {
      expect(allowInternetFor(tv, [], minutes, 'UTC', now: now), isA<PlanInvalid>());
    }
    expect(allowInternetFor(tv, [], 5, null), isA<PlanInvalid>());
    expect(allowInternetFor(tv, [], 5, 'Invalid/Name'), isA<PlanInvalid>());
    expect(allowInternetFor(tv, [], 30, 'America/New_York', now: DateTime.utc(2027, 11, 7, 5)), isA<PlanInvalid>());
    final guest = tv.copyWith(network: const DeviceNetwork('guest', '', 'guest'));
    expect(allowInternetFor(guest, [], 5, 'UTC'), isA<PlanInvalid>());
    const family = AccessRule('family', mac, true, family: FamilyTag('1234567890abcdef', 'member', 'Kids'));
    expect(allowInternetFor(tv, [family], 5, 'UTC'), isA<PlanInvalid>());
  });

  test('demo shows and cancels a confirmed timer', () async {
    final holder = LoadHolder<DeviceList>(() async => throw StateError('Network'), demo: demoDevices);
    addTearDown(holder.dispose);
    await holder.reload();
    final demo = DemoRouterChanges(holder, () => throw StateError('Services'));
    final plan = (allowInternetFor(tv, [], 20, demoDevices.zone) as PlanReady).plan;
    demo.run(plan);
    Device current() => (holder.state.value as DemoData<DeviceList>).value.devices.firstWhere((d) => d.mac == mac);
    expect(current().timer, isNotNull);
    demo.run(cancelInternetTimer(current()).plan);
    expect(current().timer, isNull);
  });
}
