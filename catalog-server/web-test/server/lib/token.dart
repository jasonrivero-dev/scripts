import 'dart:io';

import 'config.dart';

const _ownerOnlyMode = 384; // 0600 in octal

class TokenSource {
  TokenSource(this.path);
  final String path;

  String? read() {
    try {
      final token = File(path).readAsStringSync().trim();
      return token.isEmpty ? null : token;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }
}

void checkTokenFile(String path) {
  final stat = FileStat.statSync(path);
  if (stat.type == FileSystemEntityType.notFound)
    throw ConfigError('token file is missing: $path');
  if (stat.type != FileSystemEntityType.file)
    throw ConfigError('token file is not a regular file: $path');
  if ((stat.mode & 4095) != _ownerOnlyMode)
    throw ConfigError('token file must have mode 600: $path');
}
