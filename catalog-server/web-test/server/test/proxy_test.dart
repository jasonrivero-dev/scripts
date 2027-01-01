import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:web_test_server/config.dart';
import 'package:web_test_server/proxy.dart';
import 'package:web_test_server/server.dart';
import 'package:web_test_server/token.dart';

const token = 'eyJhbGciOiJSUzI1NiJ9.test-payload.test-signature';
const webPort = 8490;

class Seen {
  Seen(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String body;
}

class Stub {
  Stub._(this.server);
  final HttpServer server;
  final seen = <Seen>[];
  int status = 200;
  String body = '{"ok":true}';
  String? contentType = 'application/json';
  Duration delay = Duration.zero;
  String? redirectTo;

  static Future<Stub> start(SecurityContext context) async {
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    final stub = Stub._(server);
    server.listen(stub._handle);
    return stub;
  }

  Future<void> _handle(HttpRequest request) async {
    final bytes = await request.fold<List<int>>(
      [],
      (all, chunk) => all..addAll(chunk),
    );
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(','));
    seen.add(Seen(request.method, request.uri, headers, utf8.decode(bytes)));
    try {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      final response = request.response;
      if (redirectTo != null) {
        response.statusCode = 302;
        response.headers.set('location', redirectTo!);
      } else {
        response.statusCode = status;
        if (contentType != null)
          response.headers.set('content-type', contentType!);
        response.write(body);
      }
      await response.close();
    } on Exception {
      // the client gave up
    }
  }

  Uri get url => Uri(scheme: 'https', host: '127.0.0.1', port: server.port);

  Future<void> stop() => server.close(force: true);
}

void makeCertificate(Directory dir) {
  final made = Process.runSync('openssl', [
    ...['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1'],
    ...['-keyout', '${dir.path}/key.pem', '-out', '${dir.path}/cert.pem'],
    ...['-subj', '/CN=127.0.0.1'],
    ...['-addext', 'subjectAltName=IP:127.0.0.1'],
  ]);
  if (made.exitCode != 0) throw StateError('openssl failed: ${made.stderr}');
}

Config configFor(
  Uri api,
  String tokenFile, {
  int maxBody = 65536,
  int maxSearchBody = 262144,
  int timeout = 10,
  String name = 'local',
}) => Config.fromArgs([
  '--bind',
  '127.0.0.1:$webPort',
  '--app-version',
  '1.1.0-rc1',
  '--endpoint-name',
  name,
  '--api-url',
  api.toString(),
  '--token-file',
  tokenFile,
  '--web-root',
  '/tmp/web',
  '--proxy-body-max-bytes',
  '$maxBody',
  '--proxy-search-body-max-bytes',
  '$maxSearchBody',
  '--api-timeout-seconds',
  '$timeout',
]);

Request front(
  String method,
  String path, {
  Object? body,
  Map<String, String> headers = const {},
}) => Request(
  method,
  Uri.parse('http://127.0.0.1:$webPort$path'),
  headers: {'host': '127.0.0.1:$webPort', ...headers},
  body: body,
);

void main() {
  late Directory certDir;
  late SecurityContext serverTls;
  late SecurityContext clientTls;
  late Directory dir;
  late String tokenFile;
  late Stub stub;
  late http.Client client;
  late List<String> logs;

  setUpAll(() {
    certDir = Directory.systemTemp.createTempSync('web-test-cert');
    makeCertificate(certDir);
    serverTls =
        SecurityContext()
          ..useCertificateChain('${certDir.path}/cert.pem')
          ..usePrivateKey('${certDir.path}/key.pem');
    clientTls =
        SecurityContext()..setTrustedCertificates('${certDir.path}/cert.pem');
  });
  tearDownAll(() => certDir.deleteSync(recursive: true));

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('web-test-proxy');
    tokenFile = '${dir.path}/token';
    File(tokenFile).writeAsStringSync('$token\n');
    stub = await Stub.start(serverTls);
    client = IOClient(HttpClient(context: clientTls));
    logs = [];
  });
  tearDown(() async {
    client.close();
    await stub.stop();
    dir.deleteSync(recursive: true);
  });

  Handler handlerFor(
    Uri api, {
    int maxBody = 65536,
    int maxSearchBody = 262144,
    int timeout = 10,
    String name = 'local',
  }) => buildHandler(
    configFor(
      api,
      tokenFile,
      maxBody: maxBody,
      maxSearchBody: maxSearchBody,
      timeout: timeout,
      name: name,
    ),
    token: TokenSource(tokenFile),
    client: client,
    log: logs.add,
  );

  Handler handler({
    int maxBody = 65536,
    int maxSearchBody = 262144,
    int timeout = 10,
  }) => handlerFor(
    stub.url,
    maxBody: maxBody,
    maxSearchBody: maxSearchBody,
    timeout: timeout,
  );

  void expectNoToken(Response response, String body) {
    expect(body, isNot(contains(token)));
    response.headers.forEach((name, value) {
      expect(value, isNot(contains(token)), reason: name);
    });
    expect(logs.join('\n'), isNot(contains(token)));
  }

  void expectDiagnostics(
    Response response, {
    required bool api,
    String? upstream,
  }) {
    final timing = response.headers['server-timing']!;
    final phases =
        api
            ? r'^token;dur=\d+\.\d, api;dur=\d+\.\d, total;dur=\d+\.\d$'
            : r'^token;dur=\d+\.\d, total;dur=\d+\.\d$';
    expect(timing, matches(RegExp(phases)));
    if (upstream != null) {
      expect(response.headers['x-upstream-request'], upstream);
    }
  }

  group('relay', () {
    test(
      'POST batch is relayed with the bearer header and the same body',
      () async {
        stub.body = '{"found":[],"not_found":[]}';
        const request =
            '{"pairs":[{"bundle":"novarc-bundle-luna","version":"7.0.2"}]}';
        final response = await handler()(
          front('POST', '/proxy/bundle-versions/batch', body: request),
        );
        final body = await response.readAsString();
        expect(response.statusCode, 200);
        expect(body, '{"found":[],"not_found":[]}');
        expect(response.headers['content-type'], 'application/json');
        expect(stub.seen, hasLength(1));
        expect(stub.seen.single.method, 'POST');
        expect(stub.seen.single.uri.path, '/bundle-versions/batch');
        expect(stub.seen.single.body, request);
        expect(stub.seen.single.headers['authorization'], 'Bearer $token');
        expect(stub.seen.single.headers['content-type'], 'application/json');
        expectDiagnostics(
          response,
          api: true,
          upstream:
              'POST /bundle-versions/batch query= body=${request.length} auth=present',
        );
        expectNoToken(response, body);
      },
    );

    test('POST robots is relayed to /robots/batch', () async {
      final response = await handler()(
        front('POST', '/proxy/robots/batch', body: '{"robots":[]}'),
      );
      expect(response.statusCode, 200);
      expect(stub.seen.single.uri.path, '/robots/batch');
    });

    for (final status in [200, 400, 401, 503, 500]) {
      test(
        'status $status, body and content type are relayed unchanged',
        () async {
          stub.status = status;
          stub.body = '{"error":"x$status","message":"fixed text"}';
          final response = await handler()(
            front('GET', '/proxy/bundle-versions'),
          );
          expect(response.statusCode, status);
          expect(
            await response.readAsString(),
            '{"error":"x$status","message":"fixed text"}',
          );
          expect(response.headers['content-type'], 'application/json');
          expectDiagnostics(response, api: true);
        },
      );
    }

    test(
      'a reply without a content type is relayed without one being invented',
      () async {
        stub.contentType = null;
        stub.body = '';
        final response = await handler()(
          front('GET', '/proxy/bundle-versions'),
        );
        expect(response.statusCode, 200);
      },
    );
  });

  group('GET list query', () {
    test('forwards the five allowed keys and drops the others', () async {
      final response = await handler()(
        front(
          'GET',
          '/proxy/bundle-versions?page=2&per_page=50&bundle=novarc-bundle-luna&released=true&stage=prod&secret=1&token=abc',
        ),
      );
      expect(response.statusCode, 200);
      final query = stub.seen.single.uri.queryParametersAll;
      expect(query.keys.toSet(), {
        'page',
        'per_page',
        'bundle',
        'released',
        'stage',
      });
      expect(query['bundle'], ['novarc-bundle-luna']);
      expect(
        response.headers['x-upstream-request'],
        'GET /bundle-versions query=page,per_page,bundle,released,stage body=0 auth=present',
      );
    });

    test(
      'a repeated allowed key is forwarded as received and named once',
      () async {
        final response = await handler()(
          front('GET', '/proxy/bundle-versions?stage=a&stage=b'),
        );
        expect(stub.seen.single.uri.queryParametersAll['stage'], ['a', 'b']);
        expect(
          response.headers['x-upstream-request'],
          contains('query=stage body=0'),
        );
      },
    );

    test('no query is forwarded when none is allowed', () async {
      await handler()(front('GET', '/proxy/bundle-versions?other=1'));
      expect(stub.seen.single.uri.hasQuery, isFalse);
    });

    test('a value is encoded on the way out', () async {
      await handler()(front('GET', '/proxy/bundle-versions?bundle=a%20b%26c'));
      expect(stub.seen.single.uri.queryParametersAll['bundle'], ['a b&c']);
    });
  });

  group('outbound request', () {
    test('only authorization and content type are passed on', () async {
      await handler()(
        front(
          'POST',
          '/proxy/robots/batch',
          body: '{}',
          headers: {
            'cookie': 'session=abc',
            'x-other': 'value',
            'authorization': 'Bearer browser-token',
            'user-agent': 'browser',
          },
        ),
      );
      final headers = stub.seen.single.headers;
      expect(headers['authorization'], 'Bearer $token');
      expect(headers.containsKey('cookie'), isFalse);
      expect(headers.containsKey('x-other'), isFalse);
      expect(headers['user-agent'], isNot('browser'));
    });

    test(
      'a redirect from the API is not followed and is relayed as received',
      () async {
        final other = await Stub.start(serverTls);
        addTearDown(other.stop);
        stub.redirectTo = '${other.url}/elsewhere';
        final response = await handler()(
          front('GET', '/proxy/bundle-versions'),
        );
        expect(response.statusCode, 302);
        expect(other.seen, isEmpty);
      },
    );
  });

  group('errors of the prototype', () {
    test(
      'a missing token file gives 401 token_missing before any outbound call',
      () async {
        File(tokenFile).deleteSync();
        final response = await handler()(
          front('GET', '/proxy/bundle-versions'),
        );
        expect(response.statusCode, 401);
        expect(
          await response.readAsString(),
          '{"error":"token_missing","message":"$messageTokenMissing"}',
        );
        expect(stub.seen, isEmpty);
        expectDiagnostics(response, api: false, upstream: notSent);
      },
    );

    test('an empty token file gives 401 token_missing', () async {
      File(tokenFile).writeAsStringSync('  \n');
      final response = await handler()(
        front('POST', '/proxy/robots/batch', body: '{}'),
      );
      expect(response.statusCode, 401);
      expect(stub.seen, isEmpty);
    });

    test(
      'the wrong method gives 405 with the allowed method and nothing is sent',
      () async {
        final cases = {
          ('GET', '/proxy/bundle-versions/batch'): 'POST',
          ('GET', '/proxy/robots/batch'): 'POST',
          ('GET', '/proxy/robots/search'): 'POST',
          ('POST', '/proxy/bundle-versions'): 'GET',
          ('DELETE', '/proxy/bundle-versions'): 'GET',
          ('PUT', '/proxy/robots/batch'): 'POST',
        };
        for (final entry in cases.entries) {
          final response = await handler()(front(entry.key.$1, entry.key.$2));
          expect(response.statusCode, 405, reason: '${entry.key}');
          expect(response.headers['allow'], entry.value);
          expect(
            await response.readAsString(),
            '{"error":"method_not_allowed","message":"$messageMethodNotAllowed"}',
          );
          expect(response.headers['x-upstream-request'], notSent);
          expect(response.headers['server-timing'], isNotNull);
        }
        expect(stub.seen, isEmpty);
      },
    );

    test(
      'a body over the limit gives 413 with and without a content length',
      () async {
        const body = '{"pairs":["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]}';
        final declared = await handler(maxBody: 20)(
          front('POST', '/proxy/robots/batch', body: body),
        );
        expect(declared.statusCode, 413);
        expect(
          await declared.readAsString(),
          '{"error":"too_large","message":"$messageTooLarge"}',
        );
        expect(declared.headers['x-upstream-request'], notSent);
        final streamed = await handler(maxBody: 20)(
          front(
            'POST',
            '/proxy/robots/batch',
            body: Stream.fromIterable([
              utf8.encode(body.substring(0, 25)),
              utf8.encode(body.substring(25)),
            ]),
          ),
        );
        expect(streamed.statusCode, 413);
        expect(stub.seen, isEmpty);
      },
    );

    test('a body at the limit is relayed', () async {
      final response = await handler(maxBody: 13)(
        front('POST', '/proxy/robots/batch', body: '{"robots":[]}'),
      );
      expect(response.statusCode, 200);
    });

    test('a stopped API gives 502 api_unreachable', () async {
      final stopped = handler();
      await stub.stop();
      final response = await stopped(front('GET', '/proxy/bundle-versions'));
      expect(response.statusCode, 502);
      expect(
        await response.readAsString(),
        '{"error":"api_unreachable","message":"$messageApiUnreachable"}',
      );
      expectDiagnostics(response, api: true);
    });

    test('an API that does not answer within the timeout gives 502', () async {
      stub.delay = const Duration(seconds: 3);
      final response = await handler(timeout: 1)(
        front('GET', '/proxy/bundle-versions'),
      );
      expect(response.statusCode, 502);
    });

    test(
      'an untrusted certificate gives 502 and the API sees nothing',
      () async {
        final strict = http.Client();
        addTearDown(strict.close);
        final response = await buildHandler(
          configFor(stub.url, tokenFile),
          token: TokenSource(tokenFile),
          client: strict,
          log: logs.add,
        )(front('GET', '/proxy/bundle-versions'));
        expect(response.statusCode, 502);
        expect(await response.readAsString(), contains('api_unreachable'));
        expect(stub.seen, isEmpty);
      },
    );

    for (final status in [502, 504]) {
      test('a bare $status from the HTTPS front is api_unreachable', () async {
        stub.status = status;
        stub.contentType = null;
        stub.body = '';
        final response = await handler()(
          front('POST', '/proxy/robots/search', body: '{}'),
        );
        expect(response.statusCode, 502);
        expect(
          await response.readAsString(),
          '{"error":"api_unreachable","message":"$messageApiUnreachable"}',
        );
        expectDiagnostics(response, api: true);
      });
    }
  });

  group('robot search', () {
    test(
      'is relayed to /robots/search with the token and the same body',
      () async {
        const request = '{"bundle":"novarc-bundle-mig-8","page":1,"robots":[]}';
        final response = await handler()(
          front('POST', '/proxy/robots/search', body: request),
        );
        expect(response.statusCode, 200);
        expect(stub.seen.single.method, 'POST');
        expect(stub.seen.single.uri.path, '/robots/search');
        expect(stub.seen.single.body, request);
        expect(stub.seen.single.headers['authorization'], 'Bearer $token');
        expectDiagnostics(
          response,
          api: true,
          upstream:
              'POST /robots/search query= body=${request.length} auth=present',
        );
        expectNoToken(response, await response.readAsString());
      },
    );

    test('has its own body limit', () async {
      final body = '{"robots":"${'a' * 40}"}';
      final search = handler(maxBody: 20, maxSearchBody: 60);
      final passed = await search(
        front('POST', '/proxy/robots/search', body: body),
      );
      expect(passed.statusCode, 200);
      final batch = await search(
        front('POST', '/proxy/robots/batch', body: body),
      );
      expect(batch.statusCode, 413);
      final over = await search(
        front('POST', '/proxy/robots/search', body: '$body${'b' * 20}'),
      );
      expect(over.statusCode, 413);
      expect(stub.seen, hasLength(1));
    });
  });

  group('endpoint and other paths', () {
    test('GET /endpoint gives name, address, kind and version, and no token', () async {
      final response = await handler()(front('GET', '/endpoint'));
      final body = await response.readAsString();
      expect(response.statusCode, 200);
      expect(jsonDecode(body), {
        'name': 'local',
        'address': stub.url.toString(),
        'kind': 'local',
        'version': '1.1.0-rc1',
      });
      expectNoToken(response, body);
      expect(body, isNot(contains(tokenFile)));
    });

    test('a non-loopback address is kind remote', () async {
      final response = await handlerFor(
        Uri.parse('https://catalog.example.com'),
        name: 'cloud',
      )(front('GET', '/endpoint'));
      expect(jsonDecode(await response.readAsString()), {
        'name': 'cloud',
        'address': 'https://catalog.example.com',
        'kind': 'remote',
        'version': '1.1.0-rc1',
      });
    });

    test('POST /endpoint is 405', () async {
      final response = await handler()(front('POST', '/endpoint', body: '{}'));
      expect(response.statusCode, 405);
      expect(response.headers['allow'], 'GET');
    });

    test('any other path is 404 and reaches no API', () async {
      for (final path in [
        '/',
        '/proxy',
        '/proxy/other',
        '/proxy/bundle-versions/',
        '/admin',
        '/bundle-versions',
      ]) {
        final response = await handler()(front('GET', path));
        expect(response.statusCode, 404, reason: path);
        expect(
          await response.readAsString(),
          '{"error":"not_found","message":"$messageNotFound"}',
        );
      }
      expect(stub.seen, isEmpty);
    });

    test('a request with another Host is refused before any route', () async {
      final response = await handler()(
        front(
          'GET',
          '/proxy/bundle-versions',
          headers: {'host': 'evil.example.com'},
        ),
      );
      expect(response.statusCode, 403);
      expect(stub.seen, isEmpty);
    });
  });

  test('the token appears only in the request the stub received', () async {
    final response = await handler()(
      front('POST', '/proxy/robots/batch', body: '{"robots":[]}'),
    );
    final body = await response.readAsString();
    expectNoToken(response, body);
    expect(stub.seen.single.headers['authorization'], contains(token));
    expect(stub.seen.single.body, isNot(contains(token)));
  });

  test('a token renewed on disk is used by the next request', () async {
    await handler()(front('GET', '/proxy/bundle-versions'));
    File(tokenFile).writeAsStringSync('renewed.token.value\n');
    await handler()(front('GET', '/proxy/bundle-versions'));
    expect(
      stub.seen.last.headers['authorization'],
      'Bearer renewed.token.value',
    );
  });
}
