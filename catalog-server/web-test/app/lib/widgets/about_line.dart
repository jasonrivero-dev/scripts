import 'package:material_ui/material_ui.dart';

import '../models.dart';

String formatMinute(DateTime time) {
  final t = time.toLocal();
  String two(int n) => '$n'.padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

class AboutLine extends StatelessWidget {
  const AboutLine({super.key, required this.info});

  final EndpointInfo? info;

  @override
  Widget build(BuildContext context) {
    final (version, built, installed) = (
      info?.version,
      info?.built,
      info?.installed,
    );
    if (version == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          [
            'Version $version',
            if (built != null) 'built ${formatMinute(built)}',
            if (installed != null) 'installed ${formatMinute(installed)}',
          ].join(', '),
          key: const Key('about'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    );
  }
}
