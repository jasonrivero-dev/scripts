import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;
import 'package:web_test_server/config.dart';
import 'package:web_test_server/guards.dart';
import 'package:web_test_server/log.dart';
import 'package:web_test_server/token.dart';

Future<void> main(List<String> args) async {
  final Config config;
  try {
    config = Config.fromArgs(args);
    checkTokenFile(config.tokenFile);
  } on ConfigError catch (e) {
    stderr.writeln('error: ${e.message}');
    exit(2);
  }
  final handler = const Pipeline()
      .addMiddleware(requestLog(stdout.writeln))
      .addMiddleware(hostGuard(config.bind.port))
      .addHandler((request) => errorReply(404, 'not_found', 'No such page.'));
  final server = await io.serve(
    handler,
    InternetAddress.loopbackIPv4,
    config.bind.port,
  );
  stdout.writeln(
    'listening on http://${config.bind.host}:${server.port} endpoint ${config.endpointName} ${config.apiUrl}',
  );
}
