import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/mock_content.dart';
import 'package:web_test_app/screens/bundle_batch.dart';
import 'package:web_test_app/screens/bundle_list.dart';
import 'package:web_test_app/screens/robots.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');
const components = [
  {'package': 'novarc-ai-nn', 'pinned_version': '5.1.0'},
  {'package': 'novarc-luna', 'pinned_version': '1.5.1'},
];

Map<String, Object?> record(bool flags) => {
  'bundle': 'novarc-bundle-luna-7',
  'version': '7.0.2',
  'stage': 'staging',
  'released': false,
  'has_sbom': flags,
  'has_release_notes': flags,
  'components': components,
};

Future<void> pumpAndSubmit(
  WidgetTester tester,
  Widget Function(ApiClient) screen,
  Object body,
  String input,
  String inputKey,
  String submitKey,
) async {
  tester.view.physicalSize = const Size(1000, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final client = ApiClient(
    MockClient((r) async => http.Response(jsonEncode(body), 200)),
    origin,
  );
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: screen(client))));
  if (input.isNotEmpty) {
    await tester.enterText(find.byKey(Key(inputKey)), input);
  }
  await tester.tap(find.byKey(Key(submitKey)));
  await tester.pumpAndSettle();
}

void main() {
  group('mockContent', () {
    test('the same input gives the same output', () {
      final a = mockContent('novarc-bundle-a', '1.0.0', components);
      final b = mockContent('novarc-bundle-a', '1.0.0', components);
      expect(a.sbom, b.sbom);
      expect(a.releaseNotes, b.releaseNotes);
    });

    test('another bundle, version or component list changes the output', () {
      final base = mockContent('novarc-bundle-a', '1.0.0', components);
      expect(
        mockContent('novarc-bundle-b', '1.0.0', components).releaseNotes,
        isNot(base.releaseNotes),
      );
      expect(
        mockContent('novarc-bundle-a', '1.0.1', components).releaseNotes,
        isNot(base.releaseNotes),
      );
      expect(
        mockContent('novarc-bundle-a', '1.0.0', const []).sbom.length,
        lessThan(base.sbom.length),
      );
    });

    test('the SBOM holds the base entries and one entry per component', () {
      final content = mockContent('novarc-bundle-a', '1.0.0', components);
      expect(content.sbom.take(mockBaseEntries.length), mockBaseEntries);
      expect(content.sbom.length, mockBaseEntries.length + components.length);
      expect(content.sbom.last.name, 'novarc-luna');
      expect(content.sbom.last.version, '1.5.1');
      expect(mockLicenses, contains(content.sbom.last.license));
    });
  });

  group('mock panel beside every bundle version', () {
    for (final flags in [false, true]) {
      testWidgets('batch screen, has_sbom and has_release_notes $flags', (
        tester,
      ) async {
        await pumpAndSubmit(
          tester,
          (c) => BundleBatchScreen(client: c),
          {
            'found': [record(flags)],
            'not_found': [],
          },
          'luna-7:7.0.2',
          'batch-input',
          'batch-submit',
        );
        expect(find.textContaining(mockLabel), findsOneWidget);
        await tester.tap(find.textContaining(mockLabel));
        await tester.pumpAndSettle();
        expect(find.textContaining('novarc-ai-nn 5.1.0 ('), findsOneWidget);
        expect(find.textContaining('Mock release notes'), findsOneWidget);
      });

      testWidgets('list screen, has_sbom and has_release_notes $flags', (
        tester,
      ) async {
        await pumpAndSubmit(
          tester,
          (c) => BundleListScreen(client: c),
          {
            'page': 1,
            'per_page': 50,
            'total': 2,
            'items': [record(flags), record(flags)],
          },
          '',
          '',
          'list-search',
        );
        expect(find.textContaining(mockLabel), findsNWidgets(2));
      });

      testWidgets('robots screen, has_sbom and has_release_notes $flags', (
        tester,
      ) async {
        await pumpAndSubmit(
          tester,
          (c) => RobotsScreen(client: c),
          {
            'found': [
              {
                'bucket': 'b',
                'robot_id': 'R-1',
                'report_outcome': 'ok',
                'snapshot_at': null,
                'last_checked': null,
                'bundles': [
                  {
                    'package': 'novarc-bundle-luna-7',
                    'version': '7.0.2',
                    'in_catalog': true,
                    'record': record(flags),
                    'components': components,
                  },
                ],
                'other_packages': [],
              },
            ],
            'not_found': [],
          },
          'R-1',
          'robots-input',
          'robots-submit',
        );
        expect(find.textContaining(mockLabel), findsOneWidget);
      });
    }
  });
}
