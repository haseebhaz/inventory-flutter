// Sends a Report to a printer.
//  Windows : A4 / 80mm through the printer's Windows driver (PDF), or ESC/POS RAW bytes to a
//            Windows printer queue (USB thermal, or a Bluetooth printer added on its COM port).
//  Android : 80mm Bluetooth thermal (ESC/POS text or image), A4 / PDF via Android's print screen.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:file_selector/file_selector.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:printing/printing.dart';
import 'package:win32/win32.dart';

import 'render.dart';
import 'reports.dart';

class PrintError implements Exception {
  final String message;
  PrintError(this.message);
  @override
  String toString() => message;
}

bool get isWindows => Platform.isWindows;
bool get isAndroid => Platform.isAndroid;

/// Installed Windows printers (empty on Android).
Future<List<String>> windowsPrinters() async {
  if (!isWindows) return [];
  try {
    return (await Printing.listPrinters()).map((p) => p.name).toList();
  } catch (_) {
    return [];
  }
}

/// Paired Bluetooth printers on Android: (name, address).
Future<List<(String, String)>> bluetoothPrinters() async {
  if (!isAndroid) return [];
  await _btPermissions();
  final list = await PrintBluetoothThermal.pairedBluetooths;
  return [for (final b in list) (b.name, b.macAdress)];
}

Future<void> _btPermissions() async {
  if (!isAndroid) return;
  await [Permission.bluetoothConnect, Permission.bluetoothScan].request();
}

Future<Uint8List> escposBytes(Report r, Map<String, dynamic> pc) async {
  final cut = pc['cut_paper'] != false;
  if (pc['escpos_mode'] == 'image') {
    return escposImage(r, widthDots: (pc['print_width_dots'] as num?)?.toInt() ?? 576, cut: cut);
  }
  return escposText(r, chars: (pc['chars_per_line'] as num?)?.toInt() ?? 48, cut: cut);
}

/// Thermal 80mm with the method chosen in Printer settings.
Future<void> printThermal(Report r, Map<String, dynamic> pc) async {
  final method = '${pc['thermal_method'] ?? (isAndroid ? 'bluetooth' : 'windows')}';
  if (isAndroid || method == 'bluetooth') {
    final addr = '${pc['bt_address'] ?? ''}';
    if (addr.isEmpty) throw PrintError('Choose the Bluetooth printer in Printer settings first.');
    await sendBluetooth(addr, await escposBytes(r, pc));
    return;
  }
  final name = '${pc['thermal_printer'] ?? ''}';
  if (name.isEmpty) throw PrintError('Choose the thermal printer in Settings > Printers.');
  if (method == 'raw') {
    sendRawWindows(name, await escposBytes(r, pc));
    return;
  }
  final pdf = await pdfRoll(r, paperMm: (pc['paper_mm'] as num?)?.toDouble() ?? 80);
  final ok = await Printing.directPrintPdf(printer: Printer(url: name), onLayout: (_) async => pdf, name: r.title);
  if (!ok) throw PrintError('The printer "$name" did not accept the job.');
}

/// A4: straight to the A4 printer from Settings (Windows), otherwise the system print dialog.
Future<void> printA4(Report r, Map<String, dynamic> pc) async {
  final pdf = await pdfA4(r);
  final name = '${pc['a4_printer'] ?? ''}';
  if (isWindows && name.isNotEmpty) {
    final ok = await Printing.directPrintPdf(printer: Printer(url: name), onLayout: (_) async => pdf, name: r.title);
    if (!ok) throw PrintError('The printer "$name" did not accept the job.');
    return;
  }
  await Printing.layoutPdf(onLayout: (_) async => pdf, name: r.title);
}

/// Save as PDF: file dialog on Windows, share sheet on Android.
Future<String?> savePdf(Report r, {required bool a4, Map<String, dynamic>? pc}) async {
  final pdf = a4 ? await pdfA4(r) : await pdfRoll(r, paperMm: (pc?['paper_mm'] as num?)?.toDouble() ?? 80);
  final fname = '${r.title.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}.pdf';
  if (isWindows) {
    final loc = await getSaveLocation(suggestedName: fname, acceptedTypeGroups: [const XTypeGroup(label: 'PDF', extensions: ['pdf'])]);
    if (loc == null) return null;
    await File(loc.path).writeAsBytes(pdf);
    return loc.path;
  }
  await Printing.sharePdf(bytes: pdf, filename: fname);
  return fname;
}

// ---------------------------------------------------------------- Bluetooth
Future<void> sendBluetooth(String address, Uint8List data) async {
  await _btPermissions();
  var connected = await PrintBluetoothThermal.connectionStatus;
  if (!connected) {
    connected = await PrintBluetoothThermal.connect(macPrinterAddress: address);
  }
  if (!connected) throw PrintError('Cannot connect to the Bluetooth printer. Is it on and paired?');
  // small chunks: cheap Bluetooth printers have tiny buffers
  const chunk = 512;
  for (var i = 0; i < data.length; i += chunk) {
    final ok = await PrintBluetoothThermal.writeBytes(data.sublist(i, i + chunk > data.length ? data.length : i + chunk));
    if (!ok) throw PrintError('The Bluetooth printer stopped receiving data.');
    await Future.delayed(const Duration(milliseconds: 20));
  }
}

// --------------------------------------------------------- Windows RAW queue
/// ESC/POS bytes straight to a Windows printer queue (no driver rendering).
void sendRawWindows(String printerName, Uint8List data) {
  if (!isWindows) throw PrintError('RAW printing is only available on Windows.');
  using((Arena arena) {
    final phPrinter = arena<HANDLE>();
    final pName = printerName.toNativeUtf16(allocator: arena);
    if (OpenPrinter(pName, phPrinter, nullptr) == 0) {
      throw PrintError('Cannot open printer "$printerName".');
    }
    final h = phPrinter.value;
    try {
      final doc = arena<DOC_INFO_1>()
        ..ref.pDocName = 'Inventory'.toNativeUtf16(allocator: arena)
        ..ref.pOutputFile = nullptr
        ..ref.pDatatype = 'RAW'.toNativeUtf16(allocator: arena);
      if (StartDocPrinter(h, 1, doc.cast()) == 0) throw PrintError('The printer refused the job.');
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
}
