import 'dart:math';

import 'recorder.dart';

const percentile = 0.95;

class RouteStats {
  const RouteStats({
    required this.route,
    required this.count,
    required this.errors,
    required this.min,
    required this.average,
    required this.p95,
    required this.max,
  });

  final String route;
  final int count;
  final int errors;
  final double min;
  final double average;
  final double p95;
  final double max;
}

List<RouteStats> computeStats(List<Lookup> lookups) {
  final byRoute = <String, List<Lookup>>{};
  for (final lookup in lookups) {
    byRoute.putIfAbsent(lookup.route, () => []).add(lookup);
  }
  return [
    for (final entry in byRoute.entries) _statsFor(entry.key, entry.value),
  ];
}

RouteStats _statsFor(String route, List<Lookup> lookups) {
  final times = [for (final l in lookups) l.browserMs]..sort();
  final rank = max(1, (percentile * times.length).ceil());
  return RouteStats(
    route: route,
    count: lookups.length,
    errors: lookups.where((l) => !l.ok).length,
    min: times.first,
    average: times.reduce((a, b) => a + b) / times.length,
    p95: times[rank - 1],
    max: times.last,
  );
}
