import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/main.dart';
import 'package:web_test_app/widgets/about_line.dart';

const built = '2026-12-31T23:23:00.000Z';
const installed = '2026-12-31T23:24:00.000Z';

Future<void> open(WidgetTester tester, [Map<String, String> dates = const {}]) {
  final reply = {
    'name': 'local',
    'address': 'https://localhost',
    'kind': 'local',
    ...dates,
  };
  final client = ApiClient(
    MockClient((request) async => http.Response(jsonEncode(reply), 200)),
    Uri.parse('http://127.0.0.1:8490/'),
  );
  return tester
      .pumpWidget(WebTestApp(client: client))
      .then((_) => tester.pumpAndSettle());
}

void main() {
  group('help of the tabs', () {
    testWidgets('shows on the whole tab, one at a time, and goes away', (
      tester,
    ) async {
      await open(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      final bar = tester.getRect(find.byType(TabBar));
      final width = bar.width / screens.length;
      for (final (i, tab) in screens.indexed) {
        for (final x in [width * i + 4, width * (i + 0.5)]) {
          await mouse.moveTo(Offset(bar.left + x, bar.center.dy));
          await tester.pumpAndSettle();
          for (final other in screens) {
            expect(
              find.text(other.help),
              other == tab ? findsOneWidget : findsNothing,
              reason: '${tab.label} at $x: ${other.label}',
            );
          }
        }
      }
      await tester.pump(const Duration(seconds: 10));
      expect(find.text(screens.last.help), findsOneWidget);
      await mouse.moveTo(const Offset(5, 400));
      await tester.pumpAndSettle();
      expect(find.text(screens.last.help), findsNothing);
    });

    testWidgets('a click still opens the tab while its help shows', (
      tester,
    ) async {
      await open(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      final place = tester.getCenter(find.widgetWithText(Tab, 'Robots'));
      await mouse.moveTo(place);
      await tester.pumpAndSettle();
      await mouse.down(place);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('robots-input')), findsOneWidget);
    });
  });

  group('version and dates at the bottom', () {
    String local(String time) => formatMinute(DateTime.parse(time));

    testWidgets('built only, when nothing is installed', (tester) async {
      await open(tester, {'version': '1.1.0-rc1', 'built': built});
      expect(
        find.text('Version 1.1.0-rc1, built ${local(built)}'),
        findsOneWidget,
      );
    });

    testWidgets('built and installed, below Diagnostics', (tester) async {
      await open(tester, {
        'version': '1.1.0-rc1',
        'built': built,
        'installed': installed,
      });
      final dates = find.text(
        'Version 1.1.0-rc1, built ${local(built)}, installed ${local(installed)}',
      );
      expect(dates, findsOneWidget);
      expect(
        tester.getTopLeft(dates).dy,
        greaterThanOrEqualTo(
          tester.getBottomLeft(find.byKey(const Key('diagnostics'))).dy,
        ),
      );
    });

    testWidgets('no line without a version', (tester) async {
      await open(tester);
      expect(find.byKey(const Key('about')), findsNothing);
    });

    test('the time is written to the minute', () {
      expect(formatMinute(DateTime(2027, 1, 2, 3, 4)), '2027-01-02 03:04');
    });
  });
}
