import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/error_display.dart';
import 'package:web_test_app/main.dart';
import 'package:web_test_app/models.dart';
import 'package:web_test_app/notes_field.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');
const local = EndpointInfo(
  name: 'local',
  address: 'https://localhost',
  kind: 'local',
);
const cloud = EndpointInfo(
  name: 'cloud',
  address: 'https://catalog.example.com',
  kind: 'remote',
);

ApiFailure failure(
  ApiFailureKind kind, {
  int? status,
  String? code,
  String? message,
}) => ApiFailure(kind, status: status, code: code, message: message);

Widget host(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

http.Response endpointReply(EndpointInfo info) => http.Response(
  jsonEncode({'name': info.name, 'address': info.address, 'kind': info.kind}),
  200,
);

void main() {
  group('describeFailure', () {
    test('an API error shows the status, the code and the message', () {
      for (final status in [400, 500, 503]) {
        expect(
          describeFailure(
            failure(
              ApiFailureKind.apiError,
              status: status,
              code: 'c$status',
              message: 'm$status',
            ),
            local,
          ),
          'HTTP $status c$status: m$status',
        );
      }
    });

    test('the token and unreachable sentences for the host', () {
      const host = EndpointInfo(
        name: 'catalog-dev',
        address: 'https://localhost',
        kind: 'host',
      );
      expect(
        describeFailure(
          failure(ApiFailureKind.tokenRefused, status: 401),
          host,
        ),
        'Endpoint catalog-dev: the token was refused; run catalog-host.sh token on the laptop.',
      );
      expect(
        describeFailure(
          failure(ApiFailureKind.apiUnreachable, status: 502),
          host,
        ),
        'Endpoint catalog-dev: the API server cannot be reached; check it with catalog-host.sh status on the laptop.',
      );
    });

    test('the token and unreachable sentences for local', () {
      expect(
        describeFailure(
          failure(ApiFailureKind.tokenRefused, status: 401),
          local,
        ),
        'Endpoint local: the token was refused; run api-token.sh.',
      );
      expect(
        describeFailure(
          failure(ApiFailureKind.apiUnreachable, status: 502),
          local,
        ),
        'Endpoint local: the API server cannot be reached; check it with cat-ctl.sh status all.',
      );
    });

    test('the token and unreachable sentences for cloud', () {
      expect(
        describeFailure(
          failure(ApiFailureKind.tokenRefused, status: 401),
          cloud,
        ),
        'Endpoint cloud: the token was refused; renew the file named for cloud in web-test.conf.',
      );
      expect(
        describeFailure(
          failure(ApiFailureKind.apiUnreachable, status: 502),
          cloud,
        ),
        'Endpoint cloud: the API server cannot be reached; check the address in web-test.conf and the network.',
      );
    });

    test('the web test server and unexpected reply sentences', () {
      expect(
        describeFailure(failure(ApiFailureKind.serverUnreachable), local),
        'The web test server cannot be reached; check that it is still running.',
      );
      expect(
        describeFailure(
          failure(ApiFailureKind.unexpectedReply, status: 502),
          local,
        ),
        'HTTP 502: The reply was not the expected JSON.',
      );
    });
  });

  group('ErrorDisplay keeps the form usable', () {
    final cases = {
      '400': failure(
        ApiFailureKind.apiError,
        status: 400,
        code: 'invalid_input',
        message: 'bad',
      ),
      '503': failure(
        ApiFailureKind.apiError,
        status: 503,
        code: 'database_unavailable',
        message: 'down',
      ),
      '500': failure(
        ApiFailureKind.apiError,
        status: 500,
        code: 'internal',
        message: 'oops',
      ),
      '401': failure(
        ApiFailureKind.tokenRefused,
        status: 401,
        code: 'token_missing',
        message: 'm',
      ),
      '502': failure(
        ApiFailureKind.apiUnreachable,
        status: 502,
        code: 'api_unreachable',
        message: 'm',
      ),
    };
    for (final entry in cases.entries) {
      for (final endpoint in [local, cloud]) {
        testWidgets('${entry.key} for ${endpoint.name}', (tester) async {
          var taps = 0;
          await tester.pumpWidget(
            host(
              Column(
                children: [
                  ErrorDisplay(failure: entry.value, endpoint: endpoint),
                  TextField(key: const Key('form-field')),
                  FilledButton(
                    key: const Key('form-submit'),
                    onPressed: () => taps++,
                    child: const Text('Submit'),
                  ),
                ],
              ),
            ),
          );
          expect(
            find.text(describeFailure(entry.value, endpoint)),
            findsOneWidget,
          );
          await tester.enterText(
            find.byKey(const Key('form-field')),
            'still typing',
          );
          await tester.tap(find.byKey(const Key('form-submit')));
          expect(taps, 1);
          expect(find.text('still typing'), findsOneWidget);
        });
      }
    }
  });

  group('banner and shell', () {
    testWidgets('the banner shows the name and address and no control', (
      tester,
    ) async {
      final client = ApiClient(
        MockClient((request) async => endpointReply(local)),
        origin,
      );
      await tester.pumpWidget(WebTestApp(client: client));
      await tester.pumpAndSettle();
      expect(find.text('Endpoint: local (https://localhost)'), findsOneWidget);
      for (final type in [
        TextField,
        FilledButton,
        ElevatedButton,
        TextButton,
        DropdownButton<String>,
        Checkbox,
        Switch,
      ]) {
        expect(
          find.descendant(
            of: find.byKey(const Key('banner')),
            matching: find.byType(type),
          ),
          findsNothing,
          reason: '$type',
        );
      }
    });

    testWidgets(
      'a remote endpoint has an orange banner and a local one does not',
      (tester) async {
        Color? colorOf(WidgetTester t) =>
            (t.widget<Container>(find.byKey(const Key('banner'))).color);
        await tester.pumpWidget(
          WebTestApp(
            client: ApiClient(
              MockClient((r) async => endpointReply(cloud)),
              origin,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Endpoint: cloud (https://catalog.example.com)'),
          findsOneWidget,
        );
        final remote = colorOf(tester);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          WebTestApp(
            client: ApiClient(
              MockClient((r) async => endpointReply(local)),
              origin,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(colorOf(tester), isNot(remote));
      },
    );

    testWidgets('four tabs with their labels and their screens', (
      tester,
    ) async {
      final client = ApiClient(
        MockClient((request) async => endpointReply(local)),
        origin,
      );
      await tester.pumpWidget(WebTestApp(client: client));
      await tester.pumpAndSettle();
      for (final label in [
        'Bundle batch',
        'Bundle list',
        'Robots',
        'Robot search',
      ]) {
        expect(find.widgetWithText(Tab, label), findsOneWidget);
      }
      expect(find.byKey(const Key('batch-input')), findsOneWidget);
      await tester.tap(find.widgetWithText(Tab, 'Robots'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('robots-input')), findsOneWidget);
      await tester.tap(find.widgetWithText(Tab, 'Robot search'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-bundle')), findsOneWidget);
    });

    testWidgets(
      'a web test server that cannot be reached shows its sentence, not a blank page',
      (tester) async {
        final client = ApiClient(
          MockClient((request) async => throw http.ClientException('failed')),
          origin,
        );
        await tester.pumpWidget(WebTestApp(client: client));
        await tester.pumpAndSettle();
        expect(
          find.text(
            'The web test server cannot be reached; check that it is still running.',
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('batch-input')), findsOneWidget);
      },
    );
  });

  group('notes field', () {
    late List<http.Request> seen;

    ApiClient clientWith(http.Response Function() reply) {
      seen = [];
      return ApiClient(
        MockClient((request) async {
          seen.add(request);
          return reply();
        }),
        origin,
      );
    }

    testWidgets(
      'a note is posted with the screen name, then the field is cleared',
      (tester) async {
        final client = clientWith(() => http.Response('{"saved":true}', 200));
        await tester.pumpWidget(
          host(
            NotesField(client: client, screen: 'bundle-list', endpoint: local),
          ),
        );
        await tester.enterText(
          find.byKey(const Key('note-text')),
          'no filter for build_status',
        );
        await tester.tap(find.byKey(const Key('note-submit')));
        await tester.pumpAndSettle();
        expect(seen.single.url.path, '/notes');
        expect(jsonDecode(seen.single.body), {
          'screen': 'bundle-list',
          'text': 'no filter for build_status',
        });
        expect(find.text(noteSavedText), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('note-text')))
              .controller!
              .text,
          isEmpty,
        );
      },
    );

    testWidgets('a failure keeps the text and shows the error as defined', (
      tester,
    ) async {
      final client = clientWith(
        () => http.Response(
          '{"error":"invalid_input","message":"The text is empty."}',
          400,
        ),
      );
      await tester.pumpWidget(
        host(NotesField(client: client, screen: 'robots', endpoint: local)),
      );
      await tester.enterText(find.byKey(const Key('note-text')), 'kept text');
      await tester.tap(find.byKey(const Key('note-submit')));
      await tester.pumpAndSettle();
      expect(
        find.text('HTTP 400 invalid_input: The text is empty.'),
        findsOneWidget,
      );
      expect(find.text(noteSavedText), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('note-text')))
            .controller!
            .text,
        'kept text',
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('note-submit')))
            .onPressed,
        isNotNull,
      );
    });
  });
}
