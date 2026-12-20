// Windows / Android only: things a browser cannot do. The web build uses native_web.dart instead.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:win32/win32.dart';

/// HTTP client; [verifySsl] false accepts a self-signed Odoo certificate.
http.Client makeHttpClient(bool verifySsl) {
  if (verifySsl) return http.Client();
  final hc = HttpClient()..badCertificateCallback = (cert, host, port) => true;
  return IOClient(hc);
}

Future<void> writeFileBytes(String path, Uint8List bytes) => File(path).writeAsBytes(bytes);

/// Phones: save a file in the app's folder and open it in the app chosen for it (Excel, Sheets...).
Future<String> saveAndOpen(String name, Uint8List bytes, String mime) async {
  final dir = await getApplicationDocumentsDirectory();
  final f = File('${dir.path}${Platform.pathSeparator}$name');
  await f.writeAsBytes(bytes);
  await OpenFilex.open(f.path, type: mime);
  return f.path;
}

/// ESC/POS bytes straight to a Windows printer queue (no driver rendering). Returns an error text or null.
String? sendRawWindows(String printerName, Uint8List data) {
  String? err;
  using((Arena arena) {
    final phPrinter = arena<HANDLE>();
    final pName = printerName.toNativeUtf16(allocator: arena);
    if (OpenPrinter(pName, phPrinter, nullptr) == 0) {
      err = 'Cannot open printer "$printerName".';
      return;
    }
    final h = phPrinter.value;
    try {
      final doc = arena<DOC_INFO_1>()
        ..ref.pDocName = 'Inventory'.toNativeUtf16(allocator: arena)
        ..ref.pOutputFile = nullptr
        ..ref.pDatatype = 'RAW'.toNativeUtf16(allocator: arena);
      if (StartDocPrinter(h, 1, doc.cast()) == 0) {
        err = 'The printer refused the job.';
        return;
      }
      StartPagePrinter(h);
      final buf = arena<Uint8>(data.length);
      buf.asTypedList(data.length).setAll(0, data);
      final written = arena<DWORD>();
      WritePrinter(h, buf.cast(), data.length, written);
      EndPagePrinter(h);
      EndDocPrinter(h);
    } finally {
      ClosePrinter(h);
    }
  });
  return err;
}

/// ESC/POS bytes straight to a network receipt printer (raw TCP, usually port 9100, e.g. Epson TM-T20III).
/// Returns null when sent, or a message for the user.
Future<String?> sendNetwork(String host, int port, Uint8List data) async {
  Socket? s;
  try {
    s = await Socket.connect(host, port, timeout: const Duration(seconds: 5));
    s.add(data);
    await s.flush();
    // give the printer a moment to take the job before closing
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return null;
  } on SocketException catch (e) {
    return 'Printer $host:$port not reachable - check it is switched on and on the same network as this device.\n(${e.osError?.message ?? e.message})';
  } catch (e) {
    return 'Could not print to $host:$port: $e';
  } finally {
    try {
      await s?.close();
    } catch (_) {}
  }
}

/// Is the network printer answering? (connect only, prints nothing)
Future<String?> checkNetwork(String host, int port) async {
  try {
    final s = await Socket.connect(host, port, timeout: const Duration(seconds: 4));
    await s.close();
    return null;
  } catch (e) {
    return 'Printer $host:$port not reachable - check it is switched on and on the same network as this device.';
  }
}
