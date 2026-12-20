// Sends a Report to a printer.
//  Windows : A4 / 80mm through the printer's Windows driver (PDF), or ESC/POS RAW bytes to a
//            Windows printer queue (USB thermal, or a Bluetooth printer added on its COM port).
//  Android : 80mm Bluetooth thermal (ESC/POS text or image), A4 / PDF via Android's print screen.
//  Web     : the browser's print window (A4 and 80mm through the printer's Windows driver), PDF download.
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:printing/printing.dart';

import '../platform/native.dart' if (dart.library.js_interop) '../platform/native_web.dart' as native;
import '../platform/platform.dart' as plat;
import 'render.dart';
import 'reports.dart';

class PrintError implements Exception {
  final String message;
  PrintError(this.message);
  @override
  String toString() => message;
}

bool get isWindows => plat.isWindows;
bool get isAndroid => plat.isAndroid;
bool get isWeb => plat.isWeb;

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

/// Is the network printer reachable? null = yes, else a message.
Future<String?> checkNetworkPrinter(Map<String, dynamic> pc) =>
    native.checkNetwork('${pc['net_ip'] ?? ''}'.trim(), (pc['net_port'] as num?)?.toInt() ?? 9100);

/// Thermal 80mm with the method chosen in Printer settings.
Future<void> printThermal(Report r, Map<String, dynamic> pc) async {
  final method = '${pc['thermal_method'] ?? (isAndroid ? 'bluetooth' : 'windows')}';
  if (isWeb) {
    // Browser: the 80mm PDF goes to the print window; choose the thermal printer there.
    final pdf = await pdfRoll(r, paperMm: (pc['paper_mm'] as num?)?.toDouble() ?? 80);
    await Printing.layoutPdf(onLayout: (_) async => pdf, name: r.title);
    return;
  }
  if (method == 'network') {
    final ip = '${pc['net_ip'] ?? ''}'.trim();
    if (ip.isEmpty) throw PrintError('Enter the network printer\'s IP address in Settings > Printers.');
    final err = await native.sendNetwork(ip, (pc['net_port'] as num?)?.toInt() ?? 9100, await escposBytes(r, pc));
    if (err != null) throw PrintError(err);
    return;
  }
  if (isAndroid && method == 'share_app') {
    // hand the roll PDF to the printer maker's app (e.g. Bixolon mPrint), which prints it
    final mm = (pc['paper_mm'] as num?)?.toDouble() ?? 80;
    await Printing.sharePdf(bytes: await pdfRoll(r, paperMm: mm), filename: '${r.title.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}.pdf');
    return;
  }
  if (isAndroid && method == 'android_print') {
    // the phone's print service (printer maker's plugin): roll PDF at the paper width, full-size text
    final mm = (pc['paper_mm'] as num?)?.toDouble() ?? 80;
    final pdf = await pdfRoll(r, paperMm: mm);
    await Printing.layoutPdf(onLayout: (_) async => pdf, name: r.title);
    return;
  }
  if (isAndroid || method == 'bluetooth') {
    final addr = '${pc['bt_address'] ?? ''}';
    if (addr.isEmpty) throw PrintError('Choose the Bluetooth printer in Printer settings first.');
    await sendBluetooth(addr, await escposBytes(r, pc));
    return;
  }
  final name = '${pc['thermal_printer'] ?? ''}';
  if (name.isEmpty) throw PrintError('Choose the thermal printer in Settings > Printers.');
  if (method == 'raw') {
    final err = native.sendRawWindows(name, await escposBytes(r, pc));
    if (err != null) throw PrintError(err);
    return;
  }
  final pdf = await pdfRoll(r, paperMm: (pc['paper_mm'] as num?)?.toDouble() ?? 80);
  if (pc['thermal_dialog'] == true) {
    await Printing.layoutPdf(onLayout: (_) async => pdf, name: r.title); // Windows print dialog
    return;
  }
  final ok = await Printing.directPrintPdf(printer: Printer(url: name), onLayout: (_) async => pdf, name: r.title);
  if (!ok) throw PrintError('The printer "$name" did not accept the job.');
}

/// A4: the Windows print dialog (choose printer, one / two sided, copies…) unless Settings says
/// "print straight to the A4 printer"; other platforms: the system print dialog.
Future<void> printA4(Report r, Map<String, dynamic> pc) async {
  final pdf = await pdfA4(r);
  final name = '${pc['a4_printer'] ?? ''}';
  if (isWindows && name.isNotEmpty && pc['a4_dialog'] == false) {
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
  if (isWindows && !isWeb) {
    final loc = await getSaveLocation(suggestedName: fname, acceptedTypeGroups: [const XTypeGroup(label: 'PDF', extensions: ['pdf'])]);
    if (loc == null) return null;
    await native.writeFileBytes(loc.path, pdf);
    return loc.path;
  }
  await Printing.sharePdf(bytes: pdf, filename: fname);
  return fname;
}

// ---------------------------------------------------------------- Bluetooth
String? _btConnectedTo; // which printer the open Bluetooth connection belongs to

Future<void> sendBluetooth(String address, Uint8List data) async {
  await _btPermissions();
  Future<bool> connect({bool fresh = false}) async {
    var connected = await PrintBluetoothThermal.connectionStatus;
    if (connected && (fresh || _btConnectedTo != address)) {
      // other printer chosen, or the old link is stale (printer was off / asleep / used by another device)
      try {
        await PrintBluetoothThermal.disconnect;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 600));
      connected = false;
    }
    if (!connected) {
      connected = await PrintBluetoothThermal.connect(macPrinterAddress: address);
      if (connected) {
        _btConnectedTo = address;
        // many printers (Bixolon, Zebra...) drop data sent the moment the link opens
        await Future.delayed(const Duration(milliseconds: 800));
      }
    }
    return connected;
  }

  if (!await connect()) throw PrintError('Cannot connect to the Bluetooth printer. Is it on and paired?');
  // ONE write with a plain List<int>: the plugin (print_bluetooth_thermal, Android) only accepts a
  // List<int> - a Uint8List arrives as byte[] and is refused (write returns false) - and it puts a
  // line feed in front of EVERY write, so sending in pieces broke the ESC/POS data. It splits into
  // 16 KB blocks itself; Bluetooth flow control paces the printer.
  final bytes = List<int>.from(data);
  for (var attempt = 0;; attempt++) {
    if (await PrintBluetoothThermal.writeBytes(bytes)) return;
    if (attempt >= 2) {
      _btConnectedTo = null;
      try {
        await PrintBluetoothThermal.disconnect;
      } catch (_) {}
      throw PrintError('The printer is not responding. Check that it is on, has paper and the cover is closed, '
          'and that no other app or phone is connected to it, then print again. '
          'If it still fails: Settings > Printers > Thermal print method > Send to the printer\'s app.');
    }
    // stale link: reconnect and send again (the failed write printed nothing)
    await Future.delayed(Duration(milliseconds: 700 * (attempt + 1)));
    if (!await connect(fresh: true)) {
      _btConnectedTo = null;
      throw PrintError('Cannot reconnect to the Bluetooth printer. Switch it off and on, then print again.');
    }
  }
}
