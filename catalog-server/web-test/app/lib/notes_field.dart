import 'package:material_ui/material_ui.dart';

import 'api_client.dart';
import 'error_display.dart';
import 'models.dart';

const noteSavedText = 'Note saved.';

class NotesField extends StatefulWidget {
  const NotesField({
    super.key,
    required this.client,
    required this.screen,
    this.endpoint,
  });

  final ApiClient client;
  final String screen;
  final EndpointInfo? endpoint;

  @override
  State<NotesField> createState() => _NotesFieldState();
}

class _NotesFieldState extends State<NotesField> {
  final _controller = TextEditingController();
  bool _busy = false;
  bool _saved = false;
  ApiFailure? _failure;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _saved = false;
      _failure = null;
    });
    final result = await widget.client.postNote(
      widget.screen,
      _controller.text,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      switch (result) {
        case ApiOk():
          _saved = true;
          _controller.clear();
        case ApiFailure():
          _failure = result;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final failure = _failure;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const Key('note-text'),
          controller: _controller,
          decoration: const InputDecoration(
            labelText: 'Note about what the API lacks',
            border: OutlineInputBorder(),
          ),
          minLines: 1,
          maxLines: 4,
        ),
        const SizedBox(height: 8),
        FilledButton(
          key: const Key('note-submit'),
          onPressed: _busy ? null : _submit,
          child: const Text('Add note'),
        ),
        if (_saved)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(noteSavedText),
          ),
        if (failure != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ErrorDisplay(failure: failure, endpoint: widget.endpoint),
          ),
      ],
    );
  }
}
