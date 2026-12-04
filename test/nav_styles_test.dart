import 'package:material_ui/material_ui.dart' hide FormField;
import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/app_container.dart';
import 'package:zashfi/feature/web/shell_nav.dart';
import 'package:zashfi/feature/web/ui/nav_styles.dart';
import 'package:zashfi/main.dart';

void main() {
  test('each wheel page opens the screen it claims', () {
    const start = ShellNavState();
    for (var i = 0; i < shellDestinations.length; i++) {
      expect(destinationIndex(shellDestinations[i].open(start)), i, reason: shellDestinations[i].label);
    }
    // A More page without its own wheel slot falls under More.
    expect(shellDestinations[destinationIndex(start.openMore(const MoreAbout()))].label, 'More');
  });

  test('the carousel turns the short way round', () {
    expect(wrapIndex(-1, 12), 11);
    expect(wrapIndex(13, 12), 1);
    // From page 11 (turn -11) to page 0, go forward one step, not back eleven.
    expect(nearestTurn(-11, 0, 12), -12);
    expect(nearestTurn(0, 3, 12), -3);
  });

  test('the style is remembered, tabs by default', () async {
    final c = AppContainer.inMemory();
    expect(c.navStyle.current.value, NavStyle.tabs);
    await c.navStyle.set(NavStyle.carousel);
    expect(NavStyleStore(c.store).current.value, NavStyle.carousel);
    expect(NavStyle.parse('nonsense'), NavStyle.tabs);
  });

  for (final style in [NavStyle.crown, NavStyle.carousel]) {
    testWidgets('${style.label}: dragging and tapping move between pages', (t) async {
      await t.binding.setSurfaceSize(const Size(412, 915));
      final c = AppContainer.inMemory();
      await c.navStyle.set(style);
      await t.pumpWidget(ZashFiApp(container: c));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.textContaining('Try the demo').first);
      await t.pump(const Duration(seconds: 1));
      final bar = style == NavStyle.crown ? find.byType(CrownBar) : find.byType(CarouselStage);
      expect(bar, findsOneWidget);
      await t.drag(bar, const Offset(-200, 0));
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(t.takeException(), isNull);
      expect(find.textContaining('Back to Home'), findsNothing);
      await t.tap(find.descendant(of: bar, matching: find.text('Devices')).first);
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(minutes: 2));
    });
  }
}
