import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';

import 'guards.dart';
import 'log.dart';
import 'proxy.dart';
import 'token.dart';

const noteScreens = ['bundle-batch', 'bundle-list', 'robots', 'robot-search'];
const noteHeading = '# API gaps found with the web test server';

const messageNoteNotJson =
    'The request must be JSON with a string screen and a string text.';
const messageNoteScreen =
    'The screen must be one of bundle-batch, bundle-list, robots or robot-search.';
const messageNoteEmpty = 'The text is empty.';
const messageNoteToken = 'The text must not contain the token.';

final _controlCharacters = RegExp(r'[\x00-\x1F\x7F]');

class Notes {
  Notes({
    required this.file,
    required this.maxChars,
    required this.maxBodyBytes,
    required this.token,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final String file;
  final int maxChars;
  final int maxBodyBytes;
  final TokenSource token;
  final DateTime Function() _now;

  Response _invalid(String message) =>
      errorReply(400, 'invalid_input', message);

  Future<Response> handle(Request request) async {
    if (request.method != 'POST') {
      return errorReply(
        405,
        'method_not_allowed',
        messageMethodNotAllowed,
      ).change(headers: {'allow': 'POST'});
    }
    if (request.mimeType != 'application/json') {
      return _invalid(messageNoteNotJson);
    }
    final declared = request.contentLength;
    if (declared != null && declared > maxBodyBytes) return _tooLarge();
    final body = <int>[];
    await for (final chunk in request.read()) {
      body.addAll(chunk);
      if (body.length > maxBodyBytes) return _tooLarge();
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(body));
    } on FormatException {
      return _invalid(messageNoteNotJson);
    }
    if (decoded is! Map) return _invalid(messageNoteNotJson);
    final screen = decoded['screen'];
    final rawText = decoded['text'];
    if (screen is! String || rawText is! String) {
      return _invalid(messageNoteNotJson);
    }
    if (!noteScreens.contains(screen)) return _invalid(messageNoteScreen);

    final text = rawText.replaceAll(_controlCharacters, ' ').trim();
    if (text.isEmpty) return _invalid(messageNoteEmpty);
    if (text.runes.length > maxChars) {
      return _invalid('The text is longer than $maxChars characters.');
    }
    final secret = token.read();
    if (secret != null && (rawText.contains(secret) || text.contains(secret))) {
      return _invalid(messageNoteToken);
    }

    final target = File(file);
    if (!target.existsSync()) {
      target.parent.createSync(recursive: true);
      target.writeAsStringSync('$noteHeading\n\n');
    }
    target.writeAsStringSync(
      '- ${utcStamp(_now())} [$screen] $text\n',
      mode: FileMode.append,
    );
    return Response.ok(
      jsonEncode({'saved': true}),
      headers: {'content-type': 'application/json'},
    );
  }

  Response _tooLarge() => errorReply(413, 'too_large', messageTooLarge);
}
