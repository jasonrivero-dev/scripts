import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api_client.dart';
import '../diagnostics/recorder.dart';
import '../error_display.dart';
import '../models.dart';
import '../notes_field.dart';
import '../widgets/content_panel.dart';
import '../widgets/raw_json.dart';
import '../widgets/record_dialog.dart';

const bundlePrefix = 'novarc-bundle-';
const batchScreen = 'bundle-batch';
const notFoundHeading = 'Not found';
const foundHeading = 'Found';

List<Map<String, String>> parsePairs(String input) {
  final pairs = <Map<String, String>>[];
  for (final raw in const LineSplitter().convert(input)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final colon = line.indexOf(':');
    final bundle = colon < 0 ? line : line.substring(0, colon).trim();
    final version = colon < 0 ? '' : line.substring(colon + 1).trim();
    pairs.add({
      'bundle': bundle.startsWith(bundlePrefix)
          ? bundle
          : '$bundlePrefix$bundle',
      'version': version,
    });
  }
  return pairs;
}

class BundleBatchScreen extends StatefulWidget {
  const BundleBatchScreen({super.key, required this.client, this.endpoint});

  final ApiClient client;
  final EndpointInfo? endpoint;

  @override
  State<BundleBatchScreen> createState() => _BundleBatchScreenState();
}

class _BundleBatchScreenState extends State<BundleBatchScreen> {
  final _controller = TextEditingController();
  bool _busy = false;
  ApiResult? _result;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final watch = Stopwatch()..start();
    setState(() => _busy = true);
    final body = jsonEncode({'pairs': parsePairs(_controller.text)});
    final result = await widget.client.post(batchPath, body);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
    widget.client.recorder.recordAfterFrame(
      routeLabel('POST', batchPath),
      result,
      watch,
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          key: const Key('batch-input'),
          controller: _controller,
          minLines: 4,
          maxLines: 12,
          decoration: const InputDecoration(
            labelText: 'One bundle:version per line',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            key: const Key('batch-submit'),
            onPressed: _busy ? null : _submit,
            child: const Text('Look up'),
          ),
        ),
        const SizedBox(height: 16),
        if (result is ApiFailure)
          ErrorDisplay(failure: result, endpoint: widget.endpoint),
        if (result is ApiOk) ...[
          _BatchResult(
            reply: result,
            client: widget.client,
            endpoint: widget.endpoint,
          ),
          RawJson(body: result.body),
        ],
        const SizedBox(height: 16),
        NotesField(
          client: widget.client,
          screen: batchScreen,
          endpoint: widget.endpoint,
        ),
      ],
    );
  }
}

class _BatchResult extends StatelessWidget {
  const _BatchResult({
    required this.reply,
    required this.client,
    required this.endpoint,
  });

  final ApiOk reply;
  final ApiClient client;
  final EndpointInfo? endpoint;

  @override
  Widget build(BuildContext context) {
    final Object? json;
    try {
      json = jsonDecode(reply.body);
    } on FormatException {
      return const ErrorDisplay(
        failure: ApiFailure(ApiFailureKind.unexpectedReply),
      );
    }
    if (json is! Map) {
      return const ErrorDisplay(
        failure: ApiFailure(ApiFailureKind.unexpectedReply),
      );
    }
    final found = (json['found'] as List?) ?? const [];
    final notFound = (json['not_found'] as List?) ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$foundHeading (${found.length})',
          key: const Key('found-heading'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        for (final record in found)
          if (record is Map)
            _FoundRecord(
              record: record,
              panel: ContentPanel(
                client: client,
                endpoint: endpoint,
                reply: reply,
                bundle: '${record['bundle']}',
                version: '${record['version']}',
              ),
            ),
        const SizedBox(height: 16),
        Text(
          '$notFoundHeading (${notFound.length})',
          key: const Key('not-found-heading'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        for (final pair in notFound)
          if (pair is Map)
            ListTile(
              dense: true,
              title: Text('${pair['bundle']}:${pair['version']}'),
            ),
      ],
    );
  }
}

class _FoundRecord extends StatelessWidget {
  const _FoundRecord({required this.record, required this.panel});

  final Map<dynamic, dynamic> record;
  final Widget panel;

  @override
  Widget build(BuildContext context) {
    final components = (record['components'] as List?) ?? const [];
    return Card(
      child: Column(
        children: [
          ListTile(
            onTap: () => showRecordDialog(context, record),
            title: Text('${record['bundle']}:${record['version']}'),
            subtitle: Text(
              'stage ${record['stage']}, released ${record['released']}\n'
              'components: ${components.length}'
              '${components.isEmpty ? '' : '\n${components.map((c) => c is Map ? '${c['package']} ${c['pinned_version']}' : '').join('\n')}'}',
            ),
            isThreeLine: true,
          ),
          panel,
        ],
      ),
    );
  }
}
