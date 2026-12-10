import 'package:material_ui/material_ui.dart';

import 'recorder.dart';
import 'stats.dart';

const noReplyText = 'no reply';
const missingPhase = '-';

String formatMs(double? ms) =>
    ms == null ? missingPhase : ms.toStringAsFixed(1);

class DiagnosticsPanel extends StatefulWidget {
  const DiagnosticsPanel({super.key, required this.recorder});

  final Recorder recorder;

  @override
  State<DiagnosticsPanel> createState() => _DiagnosticsPanelState();
}

class _DiagnosticsPanelState extends State<DiagnosticsPanel> {
  bool _timing = false;
  bool _details = false;
  bool _statistics = false;

  Widget _box(String key, String label, bool value, void Function(bool) set) =>
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Checkbox(
            key: Key(key),
            value: value,
            onChanged: (v) => setState(() => set(v ?? false)),
          ),
          Text(label),
          const SizedBox(width: 16),
        ],
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.recorder,
    builder: (context, _) {
      final lookups = widget.recorder.lookups;
      return Container(
        key: const Key('diagnostics'),
        width: double.infinity,
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Diagnostics: '),
                _box('diag-timing', 'Timing', _timing, (v) => _timing = v),
                _box(
                  'diag-details',
                  'Request details',
                  _details,
                  (v) => _details = v,
                ),
                _box(
                  'diag-statistics',
                  'Statistics',
                  _statistics,
                  (v) => _statistics = v,
                ),
              ],
            ),
            if (_statistics) _statsTable(computeStats(lookups)),
            if (_timing || _details)
              for (final (i, lookup) in lookups.reversed.indexed)
                _lookupLines(lookups.length - i, lookup),
          ],
        ),
      );
    },
  );

  Widget _statsTable(List<RouteStats> stats) => Column(
    key: const Key('diag-stats'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final s in stats)
        Text(
          '${s.route}: count ${s.count}, errors ${s.errors}, '
          'min ${formatMs(s.min)}, avg ${formatMs(s.average)}, '
          'p95 ${formatMs(s.p95)}, max ${formatMs(s.max)} ms',
        ),
    ],
  );

  Widget _lookupLines(int number, Lookup lookup) {
    final server = lookup.serverTiming;
    final facts = lookup.facts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('#$number ${lookup.route}'),
        if (_timing)
          Text(
            'browser ${formatMs(lookup.browserMs)} ms; '
            'token ${formatMs(server['token'])}, '
            'api ${formatMs(server['api'])}, '
            'total ${formatMs(server['total'])} ms',
          ),
        if (_details)
          Text(
            facts == null
                ? noReplyText
                : 'sent: ${facts.upstreamRequest ?? missingPhase}; '
                      'reply: ${facts.status} '
                      '${facts.contentType ?? missingPhase} '
                      '${facts.length} bytes',
          ),
      ],
    );
  }
}
