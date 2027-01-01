import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/api_description.dart';
import 'package:web_test_app/error_display.dart';
import 'package:web_test_app/main.dart';
import 'package:web_test_app/screens/api_page.dart';

final file = File('web/openapi.json').readAsStringSync();
final origin = Uri.parse('http://127.0.0.1:8490/');

ApiClient clientWith(String description, {int status = 200}) => ApiClient(
  MockClient(
    (request) async => request.url.path == descriptionPath
        ? http.Response(description, status)
        : http.Response(
            jsonEncode({
              'name': 'local',
              'address': 'https://localhost',
              'kind': 'local',
            }),
            200,
          ),
  ),
  origin,
);

void main() {
  final api = ApiDescription.tryParse(file)!;

  test('the file gives the endpoints with their parameters', () {
    expect(
      [for (final e in api.endpoints) '${e.method} ${e.path} ${e.tab}'],
      [
        'POST /bundle-versions/batch Bundle batch',
        'GET /bundle-versions Bundle list',
        'POST /robots/batch Robots',
        'POST /robots/search Robot search',
      ],
    );
    expect(
      [for (final e in api.endpoints) e.tab],
      [for (final tab in screens) tab.label],
    );
    List<String> names(int i, {bool? required}) => [
      for (final p in api.endpoints[i].params)
        if (required == null || p.required == required) p.name,
    ];
    expect(names(0), ['pairs', 'pairs[].bundle', 'pairs[].version', 'include']);
    expect(names(1, required: true), isEmpty);
    expect(names(2, required: false), ['robots[].bucket']);
    expect(names(3, required: true), [
      'bundle',
      'robots[].bucket',
      'robots[].robot_id',
    ]);
    for (final e in api.endpoints) {
      for (final p in e.params) {
        expect(p.text, isNotEmpty, reason: '${e.path} ${p.name}');
      }
    }
  });

  testWidgets('the API link opens the page and back returns to the tabs', (
    tester,
  ) async {
    await tester.pumpWidget(WebTestApp(client: clientWith(file)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('batch-input')), '3rd:1.1.0');
    await tester.tap(find.byKey(const Key('api-link')));
    await tester.pumpAndSettle();
    for (final e in api.endpoints) {
      expect(find.text('${e.method} ${e.path}'), findsOneWidget);
      expect(find.text(e.summary), findsOneWidget);
    }
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('3rd:1.1.0'), findsOneWidget);
  });

  testWidgets('examples open, and the button downloads the file', (
    tester,
  ) async {
    final downloads = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ApiPage(client: clientWith(file), download: downloads.add),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('api-download')));
    expect(downloads, ['/openapi.json']);
    final title = find.text('Example request').first;
    await tester.ensureVisible(title);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.textContaining('"version": "9.9.9"'), findsOneWidget);
  });

  testWidgets('a file that is missing or not readable shows an error', (
    tester,
  ) async {
    for (final client in [
      clientWith(
        '{"error":"not_found","message":"No such page."}',
        status: 404,
      ),
      clientWith('{"paths":1}'),
      clientWith('<html>'),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: ApiPage(client: client),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('api-download')), findsNothing);
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorDisplay), findsOneWidget);
    }
  });
}
