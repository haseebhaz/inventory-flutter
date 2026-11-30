// Web build: stand-ins for native.dart. The browser handles HTTPS itself.
import 'dart:typed_data';

import 'package:http/http.dart' as http;

http.Client makeHttpClient(bool verifySsl) => http.Client();

Future<void> writeFileBytes(String path, Uint8List bytes) async =>
    throw UnsupportedError('Saving files directly is not available in the browser.');

String? sendRawWindows(String printerName, Uint8List data) => 'RAW printing is only available in the Windows app.';
