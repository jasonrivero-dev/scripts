import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as io;
import 'package:web_test_server/config.dart';
import 'package:web_test_server/server.dart';
import 'package:web_test_server/token.dart';

Future<void> main(List<String> args) async {
  final Config config;
  try {
    config = Config.fromArgs(args);
    checkTokenFile(config.tokenFile);
    checkWebRoot(config.webRoot);
  } on ConfigError catch (e) {
    stderr.writeln('error: ${e.message}');
    exit(2);
  }
  final handler = buildHandler(
    config,
    token: TokenSource(config.tokenFile),
    client: http.Client(),
    log: stdout.writeln,
  );
  final server = await io.serve(
    handler,
    config.pageHosts.isEmpty
        ? InternetAddress.loopbackIPv4
        : InternetAddress(config.bind.host),
    config.bind.port,
  );
  stdout.writeln(
    'listening on http://${config.bind.host}:${server.port} endpoint ${config.endpointName} ${config.apiUrl}',
  );
}
