import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:web_test_server/config.dart';
import 'package:web_test_server/notes.dart';
import 'package:web_test_server/server.dart';
import 'package:web_test_server/token.dart';

const token = 'eyJhbGciOiJSUzI1NiJ9.test-payload.test-signature';
const webPort = 8490;
const maxChars = 500;
const maxBody = 4096;

void main() {
  late Directory dir;
  late String tokenFile;
  late String notesFile;
  late Notes notes;
  final fixed = DateTime.utc(2026, 12, 10, 19, 42, 7);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('web-test-notes');
    tokenFile = '${dir.path}/token';
    notesFile = '${dir.path}/projects/API-GAPS.md';
    File(tokenFile).writeAsStringSync('$token\n');
    notes = Notes(
      file: notesFile,
      maxChars: maxChars,
      maxBodyBytes: maxBody,
      token: TokenSource(tokenFile),
      clock: () => fixed,
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Request post(
    Object? body, {
    String contentType = 'application/json',
    String method = 'POST',
  }) => Request(
    method,
    Uri.parse('http://127.0.0.1:$webPort/notes'),
    headers: {
      'host': '127.0.0.1:$webPort',
      if (contentType.isNotEmpty) 'content-type': contentType,
    },
    body: body,
  );

  String note(String screen, String text) =>
      jsonEncode({'screen': screen, 'text': text});

  Future<void> expectInvalid(Response response, String message) async {
    expect(response.statusCode, 400);
    expect(
      await response.readAsString(),
      '{"error":"invalid_input","message":"$message"}',
    );
    expect(File(notesFile).existsSync(), isFalse);
  }

  group('saving', () {
    test(
      'creates the file with the heading, a blank line and the line',
      () async {
        final response = await notes.handle(
          post(note('bundle-list', 'no way to filter by build_status')),
        );
        expect(response.statusCode, 200);
        expect(await response.readAsString(), '{"saved":true}');
        expect(
          File(notesFile).readAsStringSync(),
          '$noteHeading\n\n- 2026-12-10T19:42:07Z [bundle-list] no way to filter by build_status\n',
        );
      },
    );

    test('a second note is appended and the heading stays once', () async {
      await notes.handle(post(note('bundle-batch', 'first')));
      await notes.handle(post(note('robots', 'second')));
      final lines = File(notesFile).readAsLinesSync();
      expect(lines.where((l) => l == noteHeading), hasLength(1));
      expect(lines.where((l) => l.startsWith('- ')), [
        '- 2026-12-10T19:42:07Z [bundle-batch] first',
        '- 2026-12-10T19:42:07Z [robots] second',
      ]);
    });

    test('an existing file is appended to without a second heading', () async {
      Directory('${dir.path}/projects').createSync();
      File(notesFile).writeAsStringSync('my own text\n');
      await notes.handle(post(note('robots', 'later')));
      expect(
        File(notesFile).readAsStringSync(),
        'my own text\n- 2026-12-10T19:42:07Z [robots] later\n',
      );
    });

    test(
      'newlines and control characters become a space, the text is trimmed',
      () async {
        await notes.handle(post(note('robots', '  a\nb\tc\u0007d\r\ne  ')));
        expect(
          File(notesFile).readAsLinesSync().last,
          '- 2026-12-10T19:42:07Z [robots] a b c d  e',
        );
      },
    );

    test('the folder is created when it is missing', () async {
      expect(Directory('${dir.path}/projects').existsSync(), isFalse);
      final response = await notes.handle(post(note('robots', 'x')));
      expect(response.statusCode, 200);
      expect(File(notesFile).existsSync(), isTrue);
    });

    test('extra keys are ignored', () async {
      final body = jsonEncode({'screen': 'robots', 'text': 'x', 'other': 1});
      expect((await notes.handle(post(body))).statusCode, 200);
    });

    test('application/json with a charset is accepted', () async {
      final response = await notes.handle(
        post(
          note('robots', 'x'),
          contentType: 'application/json; charset=utf-8',
        ),
      );
      expect(response.statusCode, 200);
    });

    test(
      'the length counts characters: 500 accents pass, 501 are refused',
      () async {
        final ok = await notes.handle(post(note('robots', 'é' * maxChars)));
        expect(ok.statusCode, 200);
        File(notesFile).deleteSync();
        final tooLong = await notes.handle(
          post(note('robots', 'é' * (maxChars + 1))),
        );
        await expectInvalid(
          tooLong,
          'The text is longer than $maxChars characters.',
        );
      },
    );

    test('a missing token file does not stop a note', () async {
      File(tokenFile).deleteSync();
      expect((await notes.handle(post(note('robots', 'x')))).statusCode, 200);
    });

    test('an empty token file does not stop a note', () async {
      File(tokenFile).writeAsStringSync('\n');
      expect((await notes.handle(post(note('robots', 'x')))).statusCode, 200);
    });
  });

  group('refusals', () {
    test('a body that is not JSON', () async {
      await expectInvalid(
        await notes.handle(post('not json')),
        messageNoteNotJson,
      );
    });

    test('JSON that is not an object', () async {
      await expectInvalid(
        await notes.handle(post('[1,2]')),
        messageNoteNotJson,
      );
    });

    test('malformed UTF-8', () async {
      await expectInvalid(
        await notes.handle(post([0xff, 0xfe, 0x7b])),
        messageNoteNotJson,
      );
    });

    test('a missing screen, a missing text and non-string values', () async {
      for (final body in [
        '{"text":"x"}',
        '{"screen":"robots"}',
        '{"screen":1,"text":"x"}',
        '{"screen":"robots","text":2}',
      ]) {
        await expectInvalid(await notes.handle(post(body)), messageNoteNotJson);
      }
    });

    test('a screen that is not in the list', () async {
      await expectInvalid(
        await notes.handle(post(note('admin', 'x'))),
        messageNoteScreen,
      );
    });

    test(
      'an empty text and a text of only whitespace and control characters',
      () async {
        await expectInvalid(
          await notes.handle(post(note('robots', ''))),
          messageNoteEmpty,
        );
        await expectInvalid(
          await notes.handle(post(note('robots', ' \n\t '))),
          messageNoteEmpty,
        );
      },
    );

    test(
      'a text containing the token is refused and nothing is written',
      () async {
        final response = await notes.handle(
          post(note('robots', 'I pasted $token by mistake')),
        );
        final body = await response.readAsString();
        expect(response.statusCode, 400);
        expect(body, '{"error":"invalid_input","message":"$messageNoteToken"}');
        expect(body, isNot(contains(token)));
        expect(File(notesFile).existsSync(), isFalse);
      },
    );

    test('a wrong or missing content type', () async {
      for (final type in [
        'text/plain',
        'application/x-www-form-urlencoded',
        '',
      ]) {
        await expectInvalid(
          await notes.handle(post(note('robots', 'x'), contentType: type)),
          messageNoteNotJson,
        );
      }
    });

    test(
      'a body over the limit gives 413 with and without a content length',
      () async {
        final big = note('robots', 'x' * maxBody);
        final declared = await notes.handle(post(big));
        expect(declared.statusCode, 413);
        expect(
          await declared.readAsString(),
          '{"error":"too_large","message":"Request body too large."}',
        );
        final streamed = await notes.handle(
          post(
            Stream.fromIterable([
              utf8.encode(big.substring(0, 100)),
              utf8.encode(big.substring(100)),
            ]),
          ),
        );
        expect(streamed.statusCode, 413);
        expect(File(notesFile).existsSync(), isFalse);
      },
    );

    test('another method gives 405 with the allowed method', () async {
      final response = await notes.handle(post(null, method: 'GET'));
      expect(response.statusCode, 405);
      expect(response.headers['allow'], 'POST');
    });
  });

  test('the written file never holds the token', () async {
    await notes.handle(post(note('robots', 'one')));
    await notes.handle(post(note('robots', 'with $token inside')));
    await notes.handle(post(note('bundle-list', 'two')));
    expect(File(notesFile).readAsStringSync(), isNot(contains(token)));
  });

  group('through the handler', () {
    late Handler handler;

    setUp(() {
      final config = Config.fromArgs([
        '--bind',
        '127.0.0.1:$webPort',
        '--endpoint-name',
        'local',
        '--api-url',
        'https://127.0.0.1:1',
        '--token-file',
        tokenFile,
        '--notes-file',
        notesFile,
        '--web-root',
        '/tmp/web',
        '--note-max-chars',
        '$maxChars',
        '--note-body-max-bytes',
        '$maxBody',
        '--proxy-body-max-bytes',
        '65536',
        '--proxy-search-body-max-bytes',
        '262144',
        '--api-timeout-seconds',
        '1',
      ]);
      handler = buildHandler(
        config,
        token: TokenSource(tokenFile),
        client: http.Client(),
        log: (_) {},
        clock: () => fixed,
      );
    });

    test('POST /notes saves a note', () async {
      final response = await handler(post(note('robots', 'through the route')));
      expect(response.statusCode, 200);
      expect(
        File(notesFile).readAsStringSync(),
        contains('[robots] through the route'),
      );
    });

    test('POST /notes saves a note of the robot search screen', () async {
      final response = await handler(post(note('robot-search', 'no filter')));
      expect(response.statusCode, 200);
      expect(
        File(notesFile).readAsStringSync(),
        contains('[robot-search] no filter'),
      );
    });

    test('a note from another Host is refused before it is read', () async {
      final response = await handler(
        Request(
          'POST',
          Uri.parse('http://127.0.0.1:$webPort/notes'),
          headers: {
            'host': 'evil.example.com',
            'content-type': 'application/json',
          },
          body: note('robots', 'x'),
        ),
      );
      expect(response.statusCode, 403);
      expect(File(notesFile).existsSync(), isFalse);
    });
  });
}
