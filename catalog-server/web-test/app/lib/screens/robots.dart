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

const robotsPath = '/proxy/robots/batch';
const robotsScreen = 'robots';
const noneText = 'none';

List<Map<String, String>> parseRobots(String input) {
  final robots = <Map<String, String>>[];
  for (final raw in const LineSplitter().convert(input)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final colon = line.indexOf(':');
    if (colon < 0) {
      robots.add({'robot_id': line});
    } else {
      robots.add({
        'bucket': line.substring(0, colon).trim(),
        'robot_id': line.substring(colon + 1).trim(),
      });
    }
  }
  return robots;
}

class RobotsScreen extends StatefulWidget {
  const RobotsScreen({super.key, required this.client, this.endpoint});

  final ApiClient client;
  final EndpointInfo? endpoint;

  @override
  State<RobotsScreen> createState() => _RobotsScreenState();
}

class _RobotsScreenState extends State<RobotsScreen> {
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
    final body = jsonEncode({'robots': parseRobots(_controller.text)});
    final result = await widget.client.post(robotsPath, body);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
    widget.client.recorder.recordAfterFrame(
      routeLabel('POST', robotsPath),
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
          key: const Key('robots-input'),
          controller: _controller,
          minLines: 4,
          maxLines: 12,
          decoration: const InputDecoration(
            labelText: 'One robot_id or bucket:robot_id per line',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            key: const Key('robots-submit'),
            onPressed: _busy ? null : _submit,
            child: const Text('Look up'),
          ),
        ),
        const SizedBox(height: 16),
        if (result is ApiFailure)
          ErrorDisplay(failure: result, endpoint: widget.endpoint),
        if (result is ApiOk) ...[
          _RobotsResult(
            reply: result,
            client: widget.client,
            endpoint: widget.endpoint,
          ),
          RawJson(body: result.body),
        ],
        const SizedBox(height: 16),
        NotesField(
          client: widget.client,
          screen: robotsScreen,
          endpoint: widget.endpoint,
        ),
      ],
    );
  }
}

class _RobotsResult extends StatelessWidget {
  const _RobotsResult({
    required this.reply,
    required this.client,
    required this.endpoint,
  });

  final ApiOk reply;
  final ApiClient client;
  final EndpointInfo? endpoint;

  @override
  Widget build(BuildContext context) {
    Object? json;
    try {
      json = jsonDecode(reply.body);
    } on FormatException {
      json = null;
    }
    if (json is! Map) {
      return const ErrorDisplay(
        failure: ApiFailure(ApiFailureKind.unexpectedReply),
      );
    }
    final found = (json['found'] as List?) ?? const [];
    final notFound = (json['not_found'] as List?) ?? const [];
    final style = Theme.of(context).textTheme.titleMedium;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Found (${found.length})', style: style),
        for (final robot in found)
          if (robot is Map)
            _Robot(
              robot: robot,
              reply: reply,
              client: client,
              endpoint: endpoint,
            ),
        const SizedBox(height: 16),
        Text('Not found (${notFound.length})', style: style),
        for (final ref in notFound)
          if (ref is Map)
            ListTile(
              dense: true,
              title: Text(
                ref['bucket'] == null
                    ? '${ref['robot_id']}'
                    : '${ref['bucket']}:${ref['robot_id']}',
              ),
            ),
      ],
    );
  }
}

class _Robot extends StatelessWidget {
  const _Robot({
    required this.robot,
    required this.reply,
    required this.client,
    required this.endpoint,
  });

  final Map<dynamic, dynamic> robot;
  final ApiOk reply;
  final ApiClient client;
  final EndpointInfo? endpoint;

  String _time(Object? value) => value == null ? noneText : '$value';

  @override
  Widget build(BuildContext context) {
    final bundles = (robot['bundles'] as List?) ?? const [];
    final others = (robot['other_packages'] as List?) ?? const [];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${robot['bucket']}:${robot['robot_id']}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text('report outcome: ${robot['report_outcome']}'),
            Text('snapshot: ${_time(robot['snapshot_at'])}'),
            Text('last checked: ${_time(robot['last_checked'])}'),
            const SizedBox(height: 8),
            Text('Bundles (${bundles.length})'),
            for (final bundle in bundles)
              if (bundle is Map) _bundle(context, bundle),
            const SizedBox(height: 8),
            Text('Other packages (${others.length})'),
            for (final other in others)
              if (other is Map)
                Text(
                  '${other['name']} ${other['version']}, '
                  'is_novarc ${other['is_novarc']}',
                ),
          ],
        ),
      ),
    );
  }

  Widget _bundle(BuildContext context, Map<dynamic, dynamic> bundle) {
    final components = (bundle['components'] as List?) ?? const [];
    final record = bundle['record'];
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: record is Map
                ? () => showRecordDialog(context, record)
                : null,
            child: Text(
              '${bundle['package']}:${bundle['version']}, '
              'in_catalog ${bundle['in_catalog']}',
            ),
          ),
          for (final c in components)
            if (c is Map)
              Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Text(
                  '${c['package']} ${c['pinned_version']}, '
                  'installed ${c['installed']}',
                ),
              ),
          ContentPanel(
            client: client,
            endpoint: endpoint,
            reply: reply,
            bundle: '${bundle['package']}',
            version: '${bundle['version']}',
          ),
        ],
      ),
    );
  }
}
