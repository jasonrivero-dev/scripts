import 'dart:js_interop';

@JS('window.open')
external void _open(String url, String target);

/// The server sends the file as an attachment, so the page stays open.
void downloadFile(String path) => _open(path, '_self');
