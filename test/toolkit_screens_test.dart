import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/feature/toolkit/speed_test.dart';
import 'package:zashfi/feature/toolkit/ui/app_store_screen.dart';
import 'package:zashfi/feature/toolkit/ui/channel_screen.dart';
import 'package:zashfi/feature/toolkit/ui/speed_test_screen.dart';
import 'package:zashfi/ui/theme/theme.dart';

Widget host(Widget child, {bool dark = false}) => MaterialApp(
      theme: buildTheme(dark),
      home: SfTheme(colors: dark ? SfTokens.dark : SfTokens.light, child: Scaffold(body: child)),
    );

void main() {
  testWidgets('channel advisor (demo) suggests a channel per band', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 1400));
    await tester.pumpWidget(host(const ChannelScreen(reader: null, onPlan: null)));
    await tester.pumpAndSettle();
    expect(find.text('2.4 GHz'), findsOneWidget);
    expect(find.text('Switch to channel 11'), findsOneWidget);
    await tester.tap(find.text('Switch to channel 11'));
    await tester.pump();
    expect(find.text('Demo: nothing is sent.'), findsOneWidget);
  });

  testWidgets('speed test (demo) moves through the phases to a result', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 1200));
    await tester.pumpWidget(host(SpeedTestScreen(
      demo: true,
      newTest: () => SpeedTest(DemoSpeedTransport(),
          phaseTime: const Duration(seconds: 1), tick: const Duration(milliseconds: 100), pings: 2),
    )));
    // The test measures with real clocks, so it runs outside the fake test clock.
    await tester.runAsync(() async {
      await tester.tap(find.text('Start test'));
      await Future<void>.delayed(const Duration(seconds: 4));
    });
    await tester.pumpAndSettle();
    expect(find.text('Test again'), findsOneWidget);
    expect(find.text('What this means'), findsOneWidget);
    expect(find.textContaining('fast'), findsWidgets);
  });

  testWidgets('app store (demo) shows featured add-ons, installed and updates', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 2400));
    await tester.pumpWidget(host(AppStoreScreen(backend: DemoStoreBackend())));
    await tester.pumpAndSettle();
    expect(find.text('Router App Store'), findsOneWidget);
    expect(find.text('AdGuard Home'), findsWidgets);
    await tester.tap(find.text('Updates (1)'));
    await tester.pumpAndSettle();
    expect(find.text('tailscale'), findsOneWidget);
    await tester.tap(find.text('Installed'));
    await tester.pumpAndSettle();
    expect(find.text('Usage tracker'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'iperf');
    await tester.pumpAndSettle();
    expect(find.text('iperf3'), findsOneWidget);
  });
}
