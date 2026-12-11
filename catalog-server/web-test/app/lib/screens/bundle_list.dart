import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api_client.dart';
import '../diagnostics/recorder.dart';
import '../error_display.dart';
import '../models.dart';
import '../notes_field.dart';
import '../widgets/mock_panel.dart';
import '../widgets/raw_json.dart';
import '../widgets/record_dialog.dart';

const listPath = '/proxy/bundle-versions';
const listScreen = 'bundle-list';
const firstPage = 1;
const anyReleased = 'any';

class BundleListScreen extends StatefulWidget {
  const BundleListScreen({super.key, required this.client, this.endpoint});

  final ApiClient client;
  final EndpointInfo? endpoint;

  @override
  State<BundleListScreen> createState() => _BundleListScreenState();
}

class _BundleListScreenState extends State<BundleListScreen> {
  final _bundle = TextEditingController();
  final _stage = TextEditingController();
  final _perPage = TextEditingController();
  String _released = anyReleased;
  Map<String, String> _filters = {};
  bool _busy = false;
  ApiResult? _result;
  int _page = firstPage;

  @override
  void dispose() {
    for (final c in [_bundle, _stage, _perPage]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, String> _typedFilters() => {
    for (final (key, controller) in [
      ('bundle', _bundle),
      ('stage', _stage),
      ('per_page', _perPage),
    ])
      if (controller.text.isNotEmpty) key: controller.text,
    if (_released != anyReleased) 'released': _released,
  };

  Future<void> _load(Map<String, String> filters, int page) async {
    final watch = Stopwatch()..start();
    setState(() => _busy = true);
    final result = await widget.client.get(
      listPath,
      query: {...filters, 'page': '$page'},
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _filters = filters;
      _page = page;
      _result = result;
    });
    widget.client.recorder.recordAfterFrame(
      routeLabel('GET', listPath),
      result,
      watch,
    );
  }

  Widget _field(String key, String label, TextEditingController controller) =>
      SizedBox(
        width: 220,
        child: TextField(
          key: Key(key),
          controller: controller,
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
          ),
        ),
      );

  Widget _releasedChoice() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Text('released'),
      const SizedBox(width: 8),
      SegmentedButton<String>(
        key: const Key('list-released'),
        showSelectedIcon: false,
        segments: [
          for (final value in [anyReleased, 'true', 'false'])
            ButtonSegment(
              value: value,
              label: Text(value, key: Key('list-released-$value')),
            ),
        ],
        selected: {_released},
        onSelectionChanged: (chosen) =>
            setState(() => _released = chosen.first),
      ),
    ],
  );

  Widget _form() => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      _field('list-bundle', 'bundle', _bundle),
      _releasedChoice(),
      _field('list-stage', 'stage', _stage),
      _field('list-per-page', 'per_page', _perPage),
      FilledButton(
        key: const Key('list-search'),
        onPressed: _busy ? null : () => _load(_typedFilters(), firstPage),
        child: const Text('Search'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final Map<dynamic, dynamic>? data = _decode(result);
    final items = (data?['items'] as List?) ?? const [];
    final total = data?['total'] as int? ?? 0;
    final perPage = data?['per_page'] as int? ?? 0;
    final header = <Widget>[
      _form(),
      const SizedBox(height: 16),
      if (result is ApiFailure)
        ErrorDisplay(failure: result, endpoint: widget.endpoint),
      if (result is ApiOk && data == null)
        const ErrorDisplay(failure: ApiFailure(ApiFailureKind.unexpectedReply)),
      if (data != null) _pager(total, perPage),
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
          screen: listScreen,
          endpoint: widget.endpoint,
        );
      },
    );
  }

  Map<dynamic, dynamic>? _decode(ApiResult? result) {
    if (result is! ApiOk) return null;
    try {
      final json = jsonDecode(result.body);
      return json is Map ? json : null;
    } on FormatException {
      return null;
    }
  }

  Widget _pager(int total, int perPage) => Row(
    children: [
      Text('Total: $total, page $_page', key: const Key('list-summary')),
      const SizedBox(width: 16),
      OutlinedButton(
        key: const Key('list-previous'),
        onPressed: _busy || _page <= firstPage
            ? null
            : () => _load(_filters, _page - 1),
        child: const Text('Previous'),
      ),
      const SizedBox(width: 8),
      OutlinedButton(
        key: const Key('list-next'),
        onPressed: _busy || _page * perPage >= total
            ? null
            : () => _load(_filters, _page + 1),
        child: const Text('Next'),
      ),
    ],
  );

  Widget _item(BuildContext context, Object? item) {
    if (item is! Map) return const SizedBox.shrink();
    return Column(
      key: const Key('list-item'),
      children: [
        ListTile(
          dense: true,
          onTap: () => showRecordDialog(context, item),
          title: Text('${item['bundle']}:${item['version']}'),
          subtitle: Text(
            'stage ${item['stage']}, released ${item['released']}',
          ),
        ),
        MockPanel(
          bundle: '${item['bundle']}',
          version: '${item['version']}',
          components: (item['components'] as List?) ?? const [],
        ),
      ],
    );
  }
}
