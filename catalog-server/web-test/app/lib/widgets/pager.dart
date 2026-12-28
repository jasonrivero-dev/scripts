import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../models.dart';

const firstPage = 1;

/// The JSON object of a page reply, or null when the reply is not one.
Map<dynamic, dynamic>? decodePage(ApiResult? result) {
  if (result is! ApiOk) return null;
  try {
    final json = jsonDecode(result.body);
    return json is Map ? json : null;
  } on FormatException {
    return null;
  }
}

class Pager extends StatelessWidget {
  const Pager({
    super.key,
    required this.data,
    required this.page,
    required this.busy,
    required this.onPage,
  });

  final Map<dynamic, dynamic> data;
  final int page;
  final bool busy;
  final void Function(int page) onPage;

  @override
  Widget build(BuildContext context) {
    final total = data['total'] as int? ?? 0;
    final perPage = data['per_page'] as int? ?? 0;
    return Row(
      children: [
        Text('Total: $total, page $page', key: const Key('list-summary')),
        const SizedBox(width: 16),
        OutlinedButton(
          key: const Key('list-previous'),
          onPressed: busy || page <= firstPage ? null : () => onPage(page - 1),
          child: const Text('Previous'),
        ),
        const SizedBox(width: 8),
        OutlinedButton(
          key: const Key('list-next'),
          onPressed: busy || page * perPage >= total
              ? null
              : () => onPage(page + 1),
          child: const Text('Next'),
        ),
      ],
    );
  }
}
