// Stock section: one table -> Excel (.xlsx) file or the app's normal PDF / print window.
import 'dart:typed_data';

import 'package:excel/excel.dart' as xl;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../platform/native.dart' if (dart.library.js_interop) '../platform/native_web.dart' as native;
import '../platform/platform.dart' as plat;
import '../print/reports.dart';
import 'common.dart';

/// A finished table: title, filters used (printed on top), columns, rows, totals.
class ExportTable {
  final String title;
  final List<(String, String)> filters;
  final List<String> headers;
  final Set<int> numeric;
  final List<List<Object?>> rows;
  final List<Object?>? total;
  ExportTable(this.title, this.filters, this.headers, this.rows, {this.numeric = const {}, this.total});

  String cell(Object? v) {
    if (v == null) return '';
    if (v is double) return v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
    return '$v';
  }

  /// For the PDF / print window (A4).
  Report report(String company) => Report(title.toUpperCase(), filters, [
        Section('', [for (var i = 0; i < headers.length; i++) Col(headers[i], right: numeric.contains(i))],
            [for (final r in rows) RRow([for (final v in r) cell(v)])],
            total: total == null ? null : [for (final v in total!) cell(v)]),
      ], company: company);

  Uint8List excel() {
    final book = xl.Excel.createExcel();
    final sh = book['Sheet1'];
    sh.appendRow([xl.TextCellValue(title)]);
    for (final (k, v) in filters) {
      sh.appendRow([xl.TextCellValue(k), xl.TextCellValue(v)]);
    }
    sh.appendRow([]);
    sh.appendRow([for (final h in headers) xl.TextCellValue(h)]);
    xl.CellValue? val(Object? v) {
      if (v == null) return null;
      if (v is int) return xl.IntCellValue(v);
      if (v is double) return xl.DoubleCellValue(v);
      return xl.TextCellValue('$v');
    }

    for (final r in rows) {
      sh.appendRow([for (final v in r) val(v)]);
    }
    if (total != null) sh.appendRow([for (final v in total!) val(v)]);
    return Uint8List.fromList(book.save() ?? <int>[]);
  }
}

String _fileName(String title, String ext) => '${title.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}.$ext';

/// Save the table as an Excel file: Windows asks where, phones open it, the browser downloads it.
Future<void> exportExcel(BuildContext context, ExportTable t) async {
  final name = _fileName(t.title, 'xlsx');
  const mime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  await run(context, () async {
    final bytes = t.excel();
    if (plat.isWindows) {
      final loc = await getSaveLocation(suggestedName: name, acceptedTypeGroups: [const XTypeGroup(label: 'Excel', extensions: ['xlsx'])]);
      if (loc == null) return;
      await native.writeFileBytes(loc.path, bytes);
      if (context.mounted) toast(context, 'Saved: ${loc.path}');
    } else {
      await native.saveAndOpen(name, bytes, mime);
    }
  }, title: 'Excel');
}

/// Excel / PDF / Print buttons for a report screen. [build] loads the full (all pages) table.
class ExportButtons extends StatelessWidget {
  final Future<ExportTable?> Function() load;
  final Map<String, dynamic> printCfg;
  final String company;
  const ExportButtons(this.load, this.printCfg, this.company, {super.key});

  Future<void> _pdf(BuildContext context) async {
    final t = await run(context, load, title: 'PDF');
    if (t == null || !context.mounted) return;
    final r = t.report(company);
    await printDialog(context, (_) => r, printCfg);
  }

  Future<void> _xl(BuildContext context) async {
    final t = await run(context, load, title: 'Excel');
    if (t == null || !context.mounted) return;
    await exportExcel(context, t);
  }

  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, children: [
        OutlinedButton.icon(onPressed: () => _xl(context), icon: const Icon(Icons.grid_on, size: 18), label: const Text('Excel')),
        OutlinedButton.icon(
            onPressed: () => _pdf(context), icon: const Icon(Icons.picture_as_pdf_outlined, size: 18), label: const Text('PDF / Print')),
      ]);
}
