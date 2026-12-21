import 'package:material_ui/material_ui.dart' hide FormField;
import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/app_container.dart';
import 'package:zashfi/feature/devices/makers.dart';
import 'package:zashfi/feature/router/phase3.dart';
import 'package:zashfi/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => Makers.load());

  test('device traffic stays in Mbps at idle, low and high rates', () {
    expect(RealtimeStats.rateText(0), '0 Mbps');
    expect(RealtimeStats.rateText(100), '<0.001 Mbps');
    expect(RealtimeStats.rateText(62500), '0.500 Mbps');
    expect(RealtimeStats.rateText(1250000), '10.0 Mbps');
    expect(RealtimeStats.rateText(150000000), '1200.0 Mbps');
  });

  test('short brands and labels for devices without a name', () {
    expect(Makers.brand('Beijing Xiaomi Mobile Software'), 'Xiaomi');
    expect(Makers.brand('Xiaomi Communications'), 'Xiaomi');
    expect(Makers.brand('Tp-Link Technologies'), 'TP-Link');
    expect(Makers.brand('Samsung Electronics'), 'Samsung');
    expect(Makers.brand('Apple'), 'Apple');
    expect(deviceLabel('YasirDesktop', '192.168.1.9', '00:11:22:33:44:55', null), 'YasirDesktop');
    expect(deviceLabel('192.168.1.9', '192.168.1.9', '9E:41:0B:77:D2:18', null), 'Private address');
    expect(deviceLabel('192.168.1.9', '192.168.1.9', '00:11:22:33:44:55', null), 'Unknown device');
  });

  testWidgets('the Devices tab opens as a live tree with the pull-up desk', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    await tester.pumpWidget(ZashFiApp(container: AppContainer.inMemory()));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.textContaining('Try the demo').first);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Devices').last);
    await tester.pump(const Duration(seconds: 1));

    // The tree: internet, router, branches, devices.
    expect(find.text('Internet'), findsOneWidget);
    expect(find.text('ZashFi router'), findsOneWidget);
    expect(find.text('Cable'), findsOneWidget);
    expect(find.text('5 GHz'), findsOneWidget);

    // The busiest device is open in the desk to start with, with its pause button.
    expect(find.text('Smart TV'), findsNWidgets(2));
    expect(find.text('Pause internet'), findsOneWidget);

    // Tapping another device swaps the desk to it.
    await tester.tap(find.text('Office laptop').first);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Office laptop'), findsNWidgets(2));
    expect(find.text('Smart TV'), findsOneWidget);

    // Only devices connected right now are drawn; paused ones stay so they can be let back on.
    expect(find.text('Paused'), findsWidgets);
    expect(find.text('Offline'), findsNothing);
    expect(find.textContaining('8 active now'), findsOneWidget);
    expect(find.text('Desktop PC'), findsNothing);
    expect(find.text('Not active now'), findsOneWidget); // Desktop PC and an IPv6-only entry
    await tester.ensureVisible(find.text('Not active now'));
    await tester.tap(find.text('Not active now'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Desktop PC'), findsOneWidget);
    expect(find.textContaining('IPv6 · '), findsOneWidget);
    await tester.tap(find.text('Not active now'));
    await tester.pump(const Duration(milliseconds: 500));

    // Devices without a name are folded into one box per branch, and get a description.
    expect(find.text('2 unnamed ▸'), findsOneWidget);
    expect(find.text('192.168.1.105'), findsNothing);
    await tester.tap(find.text('2 unnamed ▸').last);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Xiaomi device'), findsOneWidget);
    expect(find.text('Private address'), findsOneWidget);
    await tester.tap(find.text('Xiaomi device'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Give it a name'), findsNothing); // the demo changes nothing
    expect(find.textContaining('00:9E:C8:41:22:07'), findsWidgets);

    // Layouts A, B and C sit beside the tree, and the list is one tap away, and back again.
    for (final layout in ['Sections', 'Wrapped', 'Named first']) {
      await tester.ensureVisible(find.text(layout));
      await tester.pump();
      await tester.tap(find.text(layout));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('ZashFi router'), findsOneWidget, reason: layout);
      expect(find.text('Office laptop'), findsWidgets, reason: layout);
      expect(find.text('Desktop PC'), findsNothing, reason: layout);
      expect(tester.takeException(), isNull, reason: layout);
    }
    expect(find.textContaining('Your devices · '), findsOneWidget);
    await tester.ensureVisible(find.text('List'));
    await tester.pump();
    await tester.tap(find.text('List'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Tree view'), findsOneWidget);
    expect(find.text('ZashFi router'), findsNothing);
    await tester.tap(find.text('Tree view'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('ZashFi router'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
  });
}
