// Web build: stand-ins for native.dart. The browser handles HTTPS itself.
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:http/http.dart' as http;

http.Client makeHttpClient(bool verifySsl) => http.Client();

Future<void> writeFileBytes(String path, Uint8List bytes) async =>
    throw UnsupportedError('Saving files directly is not available in the browser.');

String? sendRawWindows(String printerName, Uint8List data) => 'RAW printing is only available in the Windows app.';

/// Browser: the file is downloaded.
Future<String> saveAndOpen(String name, Uint8List bytes, String mime) async {
  await XFile.fromData(bytes, name: name, mimeType: mime).saveTo(name);
  return name;
}
