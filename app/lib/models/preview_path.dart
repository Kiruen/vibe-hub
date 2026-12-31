// Markdown may serialize a Windows drive as a URL path. Send the same
// local path to the Bridge for both authorization and file preview.
String previewPath(String raw) {
  var path = raw.trim();
  if (path.toLowerCase().startsWith('file:///')) {
    path = path.substring(7);
  }
  if (RegExp(r'^/?[A-Za-z]:[\\/]').hasMatch(path)) {
    if (path.startsWith('/')) path = path.substring(1);
    path = path.replaceAll('\\', '/');
    path = path[0].toUpperCase() + path.substring(1);
  } else if (!path.startsWith('/') || path.startsWith('//')) {
    return path;
  }
  path = path.replaceFirst(
    RegExp(r'(#L\d+(-L?\d+)?|:\d+(:\d+)?)$', caseSensitive: false),
    '',
  );
  if (path.contains('%')) {
    try {
      final decoded = Uri.decodeComponent(path);
      // The host also decodes percent escapes. Avoid decoding twice.
      if (!decoded.contains('%')) path = decoded;
    } on FormatException {
      // A literal percent sign is valid in a filename.
    } on ArgumentError {
      // Keep malformed URI escapes intact.
    }
  }
  return path;
}
