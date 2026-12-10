import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/models.dart';

final origin = Uri.parse('http://127.0.0.1:8490/some/page?x=1#frag');

void main() {
  group('requests', () {
    late List<http.Request> seen;
    late ApiClient client;

    setUp(() {
      seen = [];
      client = ApiClient(
        MockClient((request) async {
          seen.add(request);
          return http.Response('{}', 200);
        }),
        origin,
      );
    });

    test(
      'every request goes to the page origin, whatever the page path',
      () async {
        await client.getEndpoint();
        await client.get(
          '/proxy/bundle-versions',
          query: {'page': '2', 'bundle': 'a b'},
        );
        await client.post('/proxy/robots/batch', '{"robots":[]}');
        expect(
          seen.map((r) => r.url.origin),
          everyElement('http://127.0.0.1:8490'),
        );
        expect(seen[0].url.path, '/endpoint');
        expect(seen[1].url.path, '/proxy/bundle-versions');
        expect(seen[1].url.queryParameters, {'page': '2', 'bundle': 'a b'});
        expect(seen[1].url.hasFragment, isFalse);
        expect(seen[2].url.path, '/proxy/robots/batch');
      },
    );

    test('a POST is JSON', () async {
      await client.post('/proxy/robots/batch', '{"robots":[]}');
      expect(seen.single.method, 'POST');
      expect(seen.single.headers['content-type'], contains('application/json'));
      expect(seen.single.body, '{"robots":[]}');
    });

    test('postNote sends the screen and the text to /notes', () async {
      await client.postNote('robots', 'text');
      expect(seen.single.url.path, '/notes');
      expect(jsonDecode(seen.single.body), {
        'screen': 'robots',
        'text': 'text',
      });
    });

    test('no request carries an authorization header', () async {
      await client.getEndpoint();
      await client.post('/proxy/robots/batch', '{}');
      for (final request in seen) {
        expect(request.headers.containsKey('authorization'), isFalse);
      }
    });
  });

  group('classify', () {
    ApiResult classify(int status, String body) =>
        ApiClient.classify(http.Response(body, status));

    test('2xx is ok and keeps the body and headers', () {
      final result = ApiClient.classify(
        http.Response('{"a":1}', 200, headers: {'x-upstream-request': 'x'}),
      );
      expect(result, isA<ApiOk>());
      result as ApiOk;
      expect(result.status, 200);
      expect(result.body, '{"a":1}');
      expect(result.headers['x-upstream-request'], 'x');
    });

    test('400, 500 and 503 with an error body are API errors', () {
      for (final status in [400, 500, 503]) {
        final result = classify(
          status,
          '{"error":"code_$status","message":"fixed $status"}',
        );
        expect(result, isA<ApiFailure>());
        result as ApiFailure;
        expect(result.kind, ApiFailureKind.apiError);
        expect(result.status, status);
        expect(result.code, 'code_$status');
        expect(result.message, 'fixed $status');
      }
    });

    test('a 401 from the prototype or from the API is a refused token', () {
      for (final code in ['token_missing', 'unauthorized']) {
        final result =
            classify(401, '{"error":"$code","message":"m"}') as ApiFailure;
        expect(result.kind, ApiFailureKind.tokenRefused);
        expect(result.code, code);
      }
    });

    test(
      '502 api_unreachable is an unreachable API, another 502 is an API error',
      () {
        expect(
          (classify(
            502,
            '{"error":"api_unreachable","message":"m"}',
          ) as ApiFailure).kind,
          ApiFailureKind.apiUnreachable,
        );
        expect(
          (classify(
            502,
            '{"error":"bad_gateway","message":"m"}',
          ) as ApiFailure).kind,
          ApiFailureKind.apiError,
        );
      },
    );

    test(
      'a non-2xx reply that is not the expected JSON is an unexpected reply',
      () {
        for (final body in [
          '<html>bad gateway</html>',
          '',
          '{"error":1}',
          '[1]',
          '{"message":"m"}',
        ]) {
          final result = classify(502, body) as ApiFailure;
          expect(result.kind, ApiFailureKind.unexpectedReply, reason: body);
          expect(result.status, 502);
        }
      },
    );
  });

  group('failures of the request itself', () {
    test('an exception from the client is a web test server that cannot be reached', () async {
      final client = ApiClient(
        MockClient(
          (request) async => throw http.ClientException('connection failed'),
        ),
        origin,
      );
      for (final result in [
        await client.getEndpoint(),
        await client.get('/proxy/bundle-versions'),
        await client.post('/notes', '{}'),
      ]) {
        expect(result, isA<ApiFailure>());
        expect((result as ApiFailure).kind, ApiFailureKind.serverUnreachable);
      }
    });
  });

  group('EndpointInfo', () {
    test('parses the endpoint reply', () {
      final info = EndpointInfo.tryParse(
        '{"name":"cloud","address":"https://h","kind":"remote"}',
      )!;
      expect(info.name, 'cloud');
      expect(info.address, 'https://h');
      expect(info.remote, isTrue);
    });

    test('anything else gives null', () {
      for (final body in [
        '',
        'x',
        '[]',
        '{"name":"a"}',
        '{"name":1,"address":"a","kind":"local"}',
      ]) {
        expect(EndpointInfo.tryParse(body), isNull, reason: body);
      }
    });
  });
}
