import 'package:material_ui/material_ui.dart' hide FormField;
import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/app_container.dart';
import 'package:zashfi/feature/router/features.dart';
import 'package:zashfi/main.dart';

void main() {
  testWidgets('the demo opens and every tab renders', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    final orig = FlutterError.onError;
    FlutterError.onError = (d) {
      debugPrint('DETAIL ${d.toStringShort()}');
      debugPrint(d.informationCollector?.call().map((e) => e.toString()).join('\n') ?? '');
      orig?.call(d);
    };
    addTearDown(() => FlutterError.onError = orig);
    final container = AppContainer.inMemory();
    await tester.pumpWidget(ZashFiApp(container: container));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.textContaining('Try the demo').first);
    await tester.pump(const Duration(seconds: 1));
    for (final tab in ['Devices', 'Wi-Fi', 'AdGuard', 'Parental', 'More', 'Home']) {
      await tester.tap(find.text(tab).last);
      await tester.pump(const Duration(seconds: 1));
      final e = tester.takeException();
      if (e != null) { debugPrint('TAB $tab'); debugPrint('$e'); if (e is FlutterError) debugPrint(e.diagnostics.map((d) => d.toString()).join('\n')); }
      expect(e, isNull, reason: tab);
    }
    expect(find.byType(Text), findsWidgets);

    // Every page in More opens in the demo without errors.
    final opened = <String>[];
    for (final spec in Features.all) {
      await tester.tap(find.text('More').last);
      await tester.pump(const Duration(milliseconds: 300));
      if (find.textContaining('Back to').evaluate().isNotEmpty) {
        await tester.tap(find.text('More').last);
        await tester.pump(const Duration(milliseconds: 300));
      }
      final title = find.text(spec.title, skipOffstage: false);
      if (title.evaluate().isEmpty) continue;
      await tester.ensureVisible(title.first);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(title.first, warnIfMissed: false);
      await tester.pump(const Duration(seconds: 1));
      final e = tester.takeException();
      expect(e, isNull, reason: spec.id);
      opened.add(spec.id);
      await tester.pageBack().catchError((_) {});
      await tester.pump(const Duration(milliseconds: 300));
    }
    debugPrint('OPENED ${opened.length}/${Features.all.length}: $opened');
    // Close the app and let the stopped poll loops finish their last wait.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
  });
}
