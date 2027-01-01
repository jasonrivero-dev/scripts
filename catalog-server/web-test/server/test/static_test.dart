import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:web_test_server/config.dart';
import 'package:web_test_server/server.dart';
import 'package:web_test_server/token.dart';

const token = 'eyJhbGciOiJSUzI1NiJ9.test-payload.test-signature';
const webPort = 8490;

void main() {
  late Directory dir;
  late Directory root;
  late String tokenFile;
  late Handler handler;
  late List<String> logs;

  Config configFor(String webRoot, {bool onHost = false}) => Config.fromArgs([
    if (onHost) ...['--page-hosts', 'catalog-dev'],
    '--bind',
    '127.0.0.1:$webPort',
    '--app-version',
    '1.1.0-rc1',
    '--endpoint-name',
    'local',
    '--api-url',
    'https://127.0.0.1:1',
    '--token-file',
    tokenFile,
    '--web-root',
    webRoot,
    '--proxy-body-max-bytes',
    '65536',
    '--proxy-search-body-max-bytes',
    '262144',
    '--api-timeout-seconds',
    '1',
  ]);

  Handler handlerFor(String webRoot) => buildHandler(
    configFor(webRoot),
    token: TokenSource(tokenFile),
    client: http.Client(),
    log: logs.add,
  );

  Request get(
    String path, {
    String method = 'GET',
    String host = '127.0.0.1:$webPort',
  }) => Request(
    method,
    Uri.parse('http://127.0.0.1:$webPort$path'),
    headers: {'host': host},
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('web-test-static');
    root = Directory('${dir.path}/web')..createSync();
    tokenFile = '${dir.path}/token';
    File(tokenFile).writeAsStringSync('$token\n');
    File('${dir.path}/secret.txt').writeAsStringSync('outside the web root');
    File('${root.path}/index.html').writeAsStringSync('<html>home</html>');
    File('${root.path}/app.js').writeAsStringSync('console.log(1);');
    Directory('${root.path}/sub').createSync();
    File('${root.path}/sub/page.html').writeAsStringSync('<html>sub</html>');
    Directory('${root.path}/proxy').createSync();
    File('${root.path}/proxy/other').writeAsStringSync('shadow');
    logs = [];
    handler = handlerFor(root.path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> expectNotFound(Response response) async {
    expect(response.statusCode, 404);
    expect(response.headers['content-type'], 'application/json');
    expect(
      await response.readAsString(),
      '{"error":"not_found","message":"No such page."}',
    );
  }

  group('files', () {
    test('/ gives index.html', () async {
      final response = await handler(get('/'));
      expect(response.statusCode, 200);
      expect(await response.readAsString(), '<html>home</html>');
    });

    test(
      'a file and a file in a folder are served with their content type',
      () async {
        final js = await handler(get('/app.js'));
        expect(js.statusCode, 200);
        expect(js.headers['content-type'], contains('javascript'));
        expect(await js.readAsString(), 'console.log(1);');
        final page = await handler(get('/sub/page.html'));
        expect(await page.readAsString(), '<html>sub</html>');
      },
    );

    test('files are sent with Cache-Control: no-store', () async {
      expect(
        (await handler(get('/app.js'))).headers['cache-control'],
        'no-store',
      );
      expect((await handler(get('/'))).headers['cache-control'], 'no-store');
    });

    test('HEAD answers with the headers and no body', () async {
      final response = await handler(get('/index.html', method: 'HEAD'));
      expect(response.statusCode, 200);
      expect(await response.readAsString(), '');
    });
  });

  group('not found', () {
    test('an unknown path gives the fixed JSON 404', () async {
      await expectNotFound(await handler(get('/nothing.html')));
      await expectNotFound(await handler(get('/sub/nothing')));
    });

    test('a folder without an index.html is not listed', () async {
      await expectNotFound(await handler(get('/sub/')));
      await expectNotFound(await handler(get('/sub')));
    });

    test('a path above the web root gives 404', () async {
      await expectNotFound(await handler(get('/%2e%2e/secret.txt')));
      await expectNotFound(await handler(get('/..%2fsecret.txt')));
      await expectNotFound(await handler(get('/%2e%2e/token')));
    });

    test(
      'a link inside the web root to a file outside it is not served',
      () async {
        Link('${root.path}/link.txt').createSync('${dir.path}/secret.txt');
        await expectNotFound(await handler(get('/link.txt')));
      },
    );

    test('no served file holds the token', () async {
      for (final path in ['/', '/app.js', '/sub/page.html']) {
        final response = await handler(get(path));
        expect(await response.readAsString(), isNot(contains(token)));
      }
    });
  });

  group('methods', () {
    test(
      'another method on a static path gives 405 with the allowed methods',
      () async {
        for (final method in ['POST', 'PUT', 'DELETE', 'PATCH']) {
          final response = await handler(get('/index.html', method: method));
          expect(response.statusCode, 405, reason: method);
          expect(response.headers['allow'], 'GET, HEAD');
          expect(
            await response.readAsString(),
            '{"error":"method_not_allowed","message":"Method not allowed."}',
          );
        }
      },
    );
  });

  group('reserved paths', () {
    test(
      'an unknown /proxy path is a 404 even when a file with that name exists',
      () async {
        await expectNotFound(await handler(get('/proxy/other')));
        await expectNotFound(await handler(get('/proxy')));
      },
    );

    test('the routes still win over the web root', () async {
      File('${root.path}/endpoint').writeAsStringSync('shadow');
      final endpoint = await handler(get('/endpoint'));
      expect(endpoint.statusCode, 200);
      expect(await endpoint.readAsString(), contains('"name":"local"'));
    });
  });

  group('page dates', () {
    final built = DateTime.utc(2026, 1, 2, 3, 4);
    setUp(
      () => File('${root.path}/index.html').setLastModifiedSync(built),
    );

    test('on the laptop: the build date only', () {
      expect(pageDates(configFor(root.path)), {
        'built': '2026-01-02T03:04:00.000Z',
      });
    });

    test('on the host: also when the file was put there', () {
      final before = DateTime.now().subtract(const Duration(minutes: 1));
      final dates = pageDates(configFor(root.path, onHost: true));
      expect(dates['built'], '2026-01-02T03:04:00.000Z');
      expect(DateTime.parse(dates['installed']!).isAfter(before), isTrue);
    });

    test('/endpoint carries the version and them; a missing page gives none', () async {
      final reply = await handler(get('/endpoint'));
      expect(
        await reply.readAsString(),
        contains('"version":"1.1.0-rc1","built":"2026-01-02T03:04:00.000Z"'),
      );
      expect(pageDates(configFor('${dir.path}/nothing')), isEmpty);
    });
  });

  group('guards and start', () {
    test('another Host is refused before a file is read', () async {
      final response = await handler(get('/', host: 'evil.example.com'));
      expect(response.statusCode, 403);
      expect(logs.single, contains(' GET / 403 '));
    });

    test(
      'a missing web root answers 404 and checkWebRoot refuses it',
      () async {
        final missing = '${dir.path}/nothing';
        await expectNotFound(await handlerFor(missing)(get('/')));
        expect(
          () => checkWebRoot(missing),
          throwsA(
            isA<ConfigError>().having(
              (e) => e.message,
              'message',
              'web root is missing: $missing',
            ),
          ),
        );
        expect(() => checkWebRoot(root.path), returnsNormally);
      },
    );
  });
}
