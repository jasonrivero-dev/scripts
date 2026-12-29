import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:web_test_server/config.dart';
import 'package:web_test_server/guards.dart';
import 'package:web_test_server/server.dart';
import 'package:web_test_server/token.dart';

List<String> validArgs({
  Map<String, String> override = const {},
  List<String> drop = const [],
}) {
  final values = <String, String>{
    'bind': '127.0.0.1:8490',
    'endpoint-name': 'local',
    'api-url': 'https://localhost',
    'token-file': '/tmp/token',
    'notes-file': '/tmp/notes.md',
    'web-root': '/tmp/web',
    'note-max-chars': '500',
    'note-body-max-bytes': '4096',
    'proxy-body-max-bytes': '65536',
    'proxy-search-body-max-bytes': '262144',
    'api-timeout-seconds': '10',
    ...override,
  };
  drop.forEach(values.remove);
  return [
    for (final e in values.entries) ...['--${e.key}', e.value],
  ];
}

Matcher configError(String message) =>
    throwsA(isA<ConfigError>().having((e) => e.message, 'message', message));

void main() {
  group('Config.fromArgs', () {
    test('parses every option', () {
      final config = Config.fromArgs(validArgs());
      expect(config.bind.host, '127.0.0.1');
      expect(config.bind.port, 8490);
      expect(config.endpointName, 'local');
      expect(config.apiUrl.toString(), 'https://localhost');
      expect(config.proxySearchBodyMaxBytes, 262144);
      expect(config.noteMaxChars, 500);
      expect(config.apiTimeoutSeconds, 10);
    });

    for (final option in [
      'bind',
      'endpoint-name',
      'api-url',
      'token-file',
      'notes-file',
      'web-root',
      'note-max-chars',
      'note-body-max-bytes',
      'proxy-body-max-bytes',
      'proxy-search-body-max-bytes',
      'api-timeout-seconds',
    ]) {
      test('a missing --$option is refused and named', () {
        expect(
          () => Config.fromArgs(validArgs(drop: [option])),
          configError('missing option: --$option'),
        );
      });
    }

    test('an unknown option is refused', () {
      expect(
        () => Config.fromArgs([...validArgs(), '--bogus', 'x']),
        configError('unknown option: --bogus'),
      );
    });

    test('an option without a value is refused', () {
      expect(
        () => Config.fromArgs([...validArgs(), '--bind']),
        configError('missing value for --bind'),
      );
    });

    test('a limit that is not a whole number of 1 or more is refused', () {
      expect(
        () => Config.fromArgs(validArgs(override: {'note-max-chars': 'abc'})),
        configError('--note-max-chars must be a whole number of 1 or more'),
      );
      expect(
        () =>
            Config.fromArgs(validArgs(override: {'api-timeout-seconds': '0'})),
        configError(
          '--api-timeout-seconds must be a whole number of 1 or more',
        ),
      );
    });
  });

  group('parseBind', () {
    test('accepts 127.0.0.1 and localhost', () {
      expect(parseBind('127.0.0.1:8490').port, 8490);
      expect(parseBind('localhost:9000').host, 'localhost');
    });

    test('refuses another host', () {
      expect(() => parseBind('0.0.0.0:8490'), configError(msgBindHost));
      expect(() => parseBind('example.com:8490'), configError(msgBindHost));
    });

    test('refuses a missing or bad port', () {
      expect(() => parseBind('127.0.0.1'), configError(msgBindFormat));
      expect(() => parseBind('127.0.0.1:0'), configError(msgBindFormat));
      expect(() => parseBind('127.0.0.1:70000'), configError(msgBindFormat));
      expect(() => parseBind('127.0.0.1:abc'), configError(msgBindFormat));
    });
  });

  group('validateEndpointAddress', () {
    test('accepts https, on this machine too', () {
      expect(
        validateEndpointAddress('https://catalog.example.com').host,
        'catalog.example.com',
      );
      expect(validateEndpointAddress('https://catalog.example.com/').path, '/');
      expect(validateEndpointAddress('https://localhost').port, 443);
      expect(validateEndpointAddress('https://127.0.0.1:8443').port, 8443);
    });

    final refused = {
      '': msgAddressEmpty,
      '   ': msgAddressEmpty,
      'https://': msgAddressNoHost,
      'http://catalog.example.com': msgAddressScheme,
      'http://127.0.0.1:8480': msgAddressScheme,
      'http://localhost:8480': msgAddressScheme,
      'ftp://catalog.example.com': msgAddressScheme,
      'catalog.example.com': msgAddressNoHost,
      'https://user:secret@catalog.example.com': msgAddressUserInfo,
      'https://catalog.example.com/api': msgAddressPath,
      'https://catalog.example.com/?x=1': msgAddressQuery,
      'https://catalog.example.com/#frag': msgAddressQuery,
    };
    refused.forEach((address, message) {
      test('refuses "$address"', () {
        expect(() => validateEndpointAddress(address), configError(message));
      });
    });
  });

  group('TokenSource and checkTokenFile', () {
    late Directory dir;
    late String path;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('web-test-token');
      path = '${dir.path}/token';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    void chmod(String mode) => Process.runSync('chmod', [mode, path]);

    test('reads and trims the token on every call', () {
      File(path).writeAsStringSync('  abc.def.ghi\n');
      final source = TokenSource(path);
      expect(source.read(), 'abc.def.ghi');
      File(path).writeAsStringSync('new.token.value\n');
      expect(source.read(), 'new.token.value');
    });

    test('a missing file and an empty file give null', () {
      final source = TokenSource(path);
      expect(source.read(), isNull);
      File(path).writeAsStringSync(' \n');
      expect(source.read(), isNull);
    });

    test(
      'an unreadable file gives null',
      () {
        File(path).writeAsStringSync('abc');
        chmod('000');
        expect(TokenSource(path).read(), isNull);
      },
      skip:
          Process.runSync('id', ['-u']).stdout.toString().trim() == '0'
              ? 'root can read any file'
              : false,
    );

    test('checkTokenFile accepts mode 600', () {
      File(path).writeAsStringSync('abc');
      chmod('600');
      expect(() => checkTokenFile(path), returnsNormally);
    });

    test('checkTokenFile refuses another mode', () {
      File(path).writeAsStringSync('abc');
      chmod('644');
      expect(
        () => checkTokenFile(path),
        throwsA(
          isA<ConfigError>().having(
            (e) => e.message,
            'message',
            startsWith('token file must have mode 600'),
          ),
        ),
      );
    });

    test('checkTokenFile refuses a missing file and a directory', () {
      expect(
        () => checkTokenFile(path),
        throwsA(
          isA<ConfigError>().having(
            (e) => e.message,
            'message',
            startsWith('token file is missing'),
          ),
        ),
      );
      expect(
        () => checkTokenFile(dir.path),
        throwsA(
          isA<ConfigError>().having(
            (e) => e.message,
            'message',
            startsWith('token file is not a regular file'),
          ),
        ),
      );
    });
  });

  group('hostGuard', () {
    final handler = hostGuard(8490)((request) => Response.ok('ok'));
    Request withHost(String? host) => Request(
      'GET',
      Uri.parse('http://127.0.0.1:8490/x'),
      headers: host == null ? {} : {'host': host},
    );

    test('lets 127.0.0.1 and localhost with the server port through', () async {
      expect((await handler(withHost('127.0.0.1:8490'))).statusCode, 200);
      expect((await handler(withHost('localhost:8490'))).statusCode, 200);
      expect((await handler(withHost('LOCALHOST:8490'))).statusCode, 200);
    });

    test(
      'refuses another host, another port and a missing host with 403 host_refused',
      () async {
        for (final host in [
          'evil.example.com',
          'evil.example.com:8490',
          '127.0.0.1:9999',
          '127.0.0.1',
          null,
        ]) {
          final response = await handler(withHost(host));
          expect(response.statusCode, 403);
          expect(
            await response.readAsString(),
            '{"error":"host_refused","message":"$messageHostRefused"}',
          );
        }
      },
    );
  });

  group('page hosts', () {
    Request withHost(String? host) => Request(
      'GET',
      Uri.parse('http://127.0.0.1/x'),
      headers: host == null ? {} : {'host': host},
    );

    test(
      'port 80: the name and an IP address pass, with or without the port',
      () async {
        final handler = hostGuard(80, pageHosts: {'catalog-dev'})(
          (request) => Response.ok('ok'),
        );
        for (final host in [
          'catalog-dev',
          'Catalog-Dev:80',
          '184.36.98.115',
          '184.36.98.115:80',
          'localhost:80',
        ]) {
          expect((await handler(withHost(host))).statusCode, 200, reason: host);
        }
        for (final host in [
          'evil.example.com',
          'catalog-dev.evil.com',
          'catalog-dev:81',
          '184.36.98.115:81',
          '',
          null,
        ]) {
          expect(
            (await handler(withHost(host))).statusCode,
            403,
            reason: '$host',
          );
        }
      },
    );

    test('another port must be named', () async {
      final handler = hostGuard(8490, pageHosts: {'catalog-dev'})(
        (request) => Response.ok('ok'),
      );
      expect((await handler(withHost('catalog-dev:8490'))).statusCode, 200);
      expect((await handler(withHost('catalog-dev'))).statusCode, 403);
    });

    test('without page hosts an IP address is refused', () async {
      final handler = hostGuard(80)((request) => Response.ok('ok'));
      expect((await handler(withHost('184.36.98.115'))).statusCode, 403);
    });

    test('an outside address needs page hosts', () {
      expect(
        () => Config.fromArgs(validArgs(override: {'bind': '0.0.0.0:80'})),
        throwsA(
          isA<ConfigError>().having((e) => e.message, 'message', msgBindHost),
        ),
      );
      final config = Config.fromArgs([
        ...validArgs(override: {'bind': '0.0.0.0:80'}),
        '--page-hosts',
        'catalog-dev,Other.example',
      ]);
      expect(config.bind.host, '0.0.0.0');
      expect(config.pageHosts, {'catalog-dev', 'other.example'});
      expect(endpointKind(config), 'host');
    });

    test('bad page hosts are refused', () {
      for (final raw in ['', 'a,,b', '*', 'a b', 'http://x']) {
        expect(
          () => Config.fromArgs([...validArgs(), '--page-hosts', raw]),
          throwsA(
            isA<ConfigError>().having(
              (e) => e.message,
              'message',
              msgPageHosts,
            ),
          ),
          reason: raw,
        );
      }
    });
  });

  test(
    'errorReply is JSON with the error code and the fixed message',
    () async {
      final response = errorReply(404, 'not_found', 'No such page.');
      expect(response.statusCode, 404);
      expect(response.headers['content-type'], 'application/json');
      expect(
        await response.readAsString(),
        '{"error":"not_found","message":"No such page."}',
      );
    },
  );
}
