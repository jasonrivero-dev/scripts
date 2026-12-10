import 'package:shelf/shelf.dart';

import 'guards.dart';

String utcStamp(DateTime time) =>
    '${time.toUtc().toIso8601String().split('.').first}Z';

Middleware requestLog(
  void Function(String line) sink, {
  DateTime Function()? clock,
}) {
  final now = clock ?? DateTime.now;
  return (inner) => (request) async {
    final watch = Stopwatch()..start();
    Response response;
    String? failure;
    try {
      response = await inner(request);
    } catch (e) {
      failure = e.runtimeType.toString();
      response = errorReply(500, 'internal', messageInternal);
    }
    final suffix = failure == null ? '' : ' error=$failure';
    sink(
      '${utcStamp(now())} ${request.method} ${request.requestedUri.path} ${response.statusCode} ${watch.elapsedMilliseconds}ms$suffix',
    );
    return response;
  };
}
