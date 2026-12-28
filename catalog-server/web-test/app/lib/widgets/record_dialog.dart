import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'raw_json.dart';

const closeLabel = 'Close';

String formatValue(Object? value) =>
    value is Map || value is List ? jsonEncode(value) : '$value';

Future<void> showRecordDialog(
  BuildContext context,
  Map<dynamic, dynamic> record,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(
      '${record['bundle'] ?? record['package']}:${record['version']}',
    ),
    content: SizedBox(
      width: 600,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final entry in record.entries)
              SelectableText('${entry.key}: ${formatValue(entry.value)}'),
            RawJson(body: jsonEncode(record)),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text(closeLabel),
      ),
    ],
  ),
);
