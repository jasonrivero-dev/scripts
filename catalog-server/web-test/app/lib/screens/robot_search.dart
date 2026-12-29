import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api_client.dart';
import '../diagnostics/recorder.dart';
import '../error_display.dart';
import '../models.dart';
import '../notes_field.dart';
import '../widgets/content_panel.dart';
import '../widgets/pager.dart';
import '../widgets/raw_json.dart';
import '../widgets/record_dialog.dart';
import 'robots.dart';

const searchPath = '/proxy/robots/search';
const searchScreen = 'robot-search';
const noMatchText = 'No robot matches.';

List<String> parseLines(String input) => [
  for (final line in const LineSplitter().convert(input))
    if (line.trim().isNotEmpty) line.trim(),
];

class RobotSearchScreen extends StatefulWidget {
  const RobotSearchScreen({super.key, required this.client, this.endpoint});

  final ApiClient client;
  final EndpointInfo? endpoint;

  @override
  State<RobotSearchScreen> createState() => _RobotSearchScreenState();
}

class _RobotSearchScreenState extends State<RobotSearchScreen> {
  final _bundle = TextEditingController();
  final _version = TextEditingController();
  final _stage = TextEditingController();
  final _perPage = TextEditingController();
  final _buckets = TextEditingController();
  final _robots = TextEditingController();
  Map<String, Object> _filters = {};
  bool _busy = false;
  ApiResult? _result;
  int _page = firstPage;

  @override
  void dispose() {
    for (final c in [_bundle, _version, _stage, _perPage, _buckets, _robots]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, Object> _typedFilters() {
    final buckets = parseLines(_buckets.text);
    final robots = parseRobots(_robots.text);
    final perPage = _perPage.text;
    return {
      if (_bundle.text.isNotEmpty) 'bundle': _bundle.text,
      if (_version.text.isNotEmpty) 'version': _version.text,
      if (buckets.isNotEmpty) 'buckets': buckets,
      if (robots.isNotEmpty) 'robots': robots,
      if (_stage.text.isNotEmpty) 'stage': _stage.text,
      if (perPage.isNotEmpty) 'per_page': int.tryParse(perPage) ?? perPage,
    };
  }

  Future<void> _load(Map<String, Object> filters, int page) async {
    final watch = Stopwatch()..start();
    setState(() => _busy = true);
    final result = await widget.client.post(
      searchPath,
      jsonEncode({...filters, 'page': page}),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _filters = filters;
      _page = page;
      _result = result;
    });
    widget.client.recorder.recordAfterFrame(
      routeLabel('POST', searchPath),
      result,
      watch,
    );
  }

  Widget _field(
    String key,
    String label,
    TextEditingController controller, {
    double width = 220,
    int lines = 1,
  }) => SizedBox(
    width: width,
    child: TextField(
      key: Key(key),
      controller: controller,
      minLines: lines,
      maxLines: lines,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  Widget _form() => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      _field('search-bundle', 'bundle', _bundle, width: 300),
      _field('search-version', 'version', _version),
      _field('search-stage', 'stage', _stage),
      _field('search-per-page', 'per_page', _perPage),
      _field(
        'search-buckets',
        'buckets: one full bucket name per line',
        _buckets,
        width: 420,
        lines: 3,
      ),
      _field(
        'search-robots',
        'robots: one bucket:robot_id per line',
        _robots,
        width: 420,
        lines: 3,
      ),
      FilledButton(
        key: const Key('search-submit'),
        onPressed: _busy ? null : () => _load(_typedFilters(), firstPage),
        child: const Text('Search'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final data = decodePage(result);
    final items = (data?['items'] as List?) ?? const [];
    final header = <Widget>[
      _form(),
      const SizedBox(height: 16),
      if (result is ApiFailure)
        ErrorDisplay(failure: result, endpoint: widget.endpoint),
      if (result is ApiOk && data == null)
        const ErrorDisplay(failure: ApiFailure(ApiFailureKind.unexpectedReply)),
      if (data != null)
        Pager(
          data: data,
          page: _page,
          busy: _busy,
          onPage: (page) => _load(_filters, page),
        ),
      if (data != null && data['total'] == 0) const Text(noMatchText),
      if (result is ApiOk) RawJson(body: result.body),
    ];
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: header.length + items.length + 2,
      itemBuilder: (context, index) {
        if (index < header.length) return header[index];
        final itemIndex = index - header.length;
        if (itemIndex < items.length) return _item(context, items[itemIndex]);
        if (itemIndex == items.length) return const SizedBox(height: 16);
        return NotesField(
          client: widget.client,
          screen: searchScreen,
          endpoint: widget.endpoint,
        );
      },
    );
  }

  Widget _item(BuildContext context, Object? item) {
    if (item is! Map) return const SizedBox.shrink();
    return Column(
      key: const Key('search-item'),
      children: [
        ListTile(
          dense: true,
          onTap: () => showRecordDialog(context, item),
          title: Text('${item['bucket']}:${item['robot_id']}'),
          subtitle: Text(
            '${item['package']}:${item['version']}, '
            'in_catalog ${item['in_catalog']}, '
            'released ${item['released'] ?? noneText}, '
            'stage ${item['stage'] ?? noneText}\n'
            'snapshot: ${item['snapshot_at'] ?? noneText}, '
            'last checked: ${item['last_checked'] ?? noneText}',
          ),
        ),
        ContentPanel(
          client: widget.client,
          endpoint: widget.endpoint,
          reply: _result,
          bundle: '${item['package']}',
          version: '${item['version']}',
        ),
      ],
    );
  }
}
