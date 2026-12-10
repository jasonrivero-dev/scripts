import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:web_test_server/log.dart';

void main() {
  final fixed = DateTime.utc(2026, 12, 10, 19, 42, 7);
  const token = 'eyJhbGciOiJSUzI1NiJ9.payload.signature';

  Request get(
    String url, {
    Map<String, String> headers = const {},
    String? body,
  }) => Request(
    body == null ? 'GET' : 'POST',
    Uri.parse(url),
    headers: headers,
    body: body,
  );

  test('one line: time, method, path, status and milliseconds', () async {
    final lines = <String>[];
    final handler = requestLog(lines.add, clock: () => fixed)(
      (request) => Response.ok('x'),
    );
    await handler(get('http://127.0.0.1:8490/proxy/bundle-versions'));
    expect(lines, hasLength(1));
    expect(
      lines.single,
      matches(
        RegExp(r'^2026-12-10T19:42:07Z GET /proxy/bundle-versions 200 \d+ms$'),
      ),
    );
  });

  test('the line holds no query string, no body and no header value', () async {
    final lines = <String>[];
    final handler = requestLog(lines.add, clock: () => fixed)(
      (request) => Response.ok('reply-body-text'),
    );
    await handler(
      get(
        'http://127.0.0.1:8490/proxy/robots/batch?bundle=secretbundle&page=2',
        headers: {'authorization': 'Bearer $token', 'x-other': 'headervalue'},
        body: 'request-body-text',
      ),
    );
    final line = lines.single;
    expect(line, isNot(contains('secretbundle')));
    expect(line, isNot(contains('page=2')));
    expect(line, isNot(contains(token)));
    expect(line, isNot(contains('headervalue')));
    expect(line, isNot(contains('request-body-text')));
    expect(line, isNot(contains('reply-body-text')));
  });

  test(
    'an exception is logged by type only and answered with the fixed 500',
    () async {
      final lines = <String>[];
      final handler = requestLog(lines.add, clock: () => fixed)(
        (request) => throw StateError('detail with $token'),
      );
      final response = await handler(get('http://127.0.0.1:8490/x'));
      expect(response.statusCode, 500);
      expect(
        await response.readAsString(),
        '{"error":"internal","message":"Internal error."}',
      );
      expect(
        lines.single,
        matches(RegExp(r' GET /x 500 \d+ms error=StateError$')),
      );
      expect(lines.single, isNot(contains(token)));
      expect(lines.single, isNot(contains('detail')));
    },
  );
}
