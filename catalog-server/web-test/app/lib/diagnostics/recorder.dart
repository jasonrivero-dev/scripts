import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../models.dart';

const maxLookups = 100;
const phaseNames = ['token', 'api', 'total'];

String routeLabel(String method, String path) => '$method $path';

Map<String, double> parseServerTiming(String? header) {
  final timings = <String, double>{};
  if (header == null) return timings;
  for (final part in header.split(',')) {
    final fields = part.trim().split(';');
    final name = fields.first.trim();
    for (final field in fields.skip(1)) {
      final pair = field.trim().split('=');
      if (pair.length == 2 && pair.first == 'dur') {
        final value = double.tryParse(pair.last);
        if (value != null) timings[name] = value;
      }
    }
  }
  return timings;
}

class Lookup {
  const Lookup({
    required this.route,
    required this.browserMs,
    required this.ok,
    this.facts,
  });

  final String route;
  final double browserMs;
  final bool ok;
  final ReplyFacts? facts;

  Map<String, double> get serverTiming =>
      parseServerTiming(facts?.serverTiming);
}

class Recorder extends ChangeNotifier {
  final List<Lookup> _lookups = [];

  List<Lookup> get lookups => List.unmodifiable(_lookups);

  void add(Lookup lookup) {
    _lookups.add(lookup);
    if (_lookups.length > maxLookups) _lookups.removeAt(0);
    notifyListeners();
  }

  void recordAfterFrame(String route, ApiResult result, Stopwatch watch) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      watch.stop();
      add(
        Lookup(
          route: route,
          browserMs:
              watch.elapsedMicroseconds / Duration.microsecondsPerMillisecond,
          ok: result is ApiOk,
          facts: result.facts,
        ),
      );
    });
  }
}
