import 'dart:convert';

import 'package:material_ui/material_ui.dart';

const rawJsonLabel = 'Raw JSON';
const rawJsonIndent = '  ';

String formatJson(String body) {
  try {
    return const JsonEncoder.withIndent(rawJsonIndent)
        .convert(jsonDecode(body));
  } on FormatException {
    return body;
  }
}

class RawJson extends StatefulWidget {
  const RawJson({super.key, required this.body});

  final String body;

  @override
  State<RawJson> createState() => _RawJsonState();
}

class _RawJsonState extends State<RawJson> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SwitchListTile(
        key: const Key('raw-toggle'),
        dense: true,
        title: const Text(rawJsonLabel),
        value: _shown,
        onChanged: (v) => setState(() => _shown = v),
      ),
      if (_shown)
        SelectableText(
          formatJson(widget.body),
          key: const Key('raw-text'),
          style: const TextStyle(fontFamily: 'monospace'),
        ),
    ],
  );
}
