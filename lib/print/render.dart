// Turns a Report into: A4 PDF, 80mm roll PDF (one page per slip / cut), ESC/POS text,
// or ESC/POS raster image (prints Arabic and any font exactly as the PDF).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'reports.dart';

pw.Font? _reg, _bold;

Future<pw.ThemeData> _theme() async {
  _reg ??= pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans.ttf'));
  _bold ??= pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans-Bold.ttf'));
  return pw.ThemeData.withFont(base: _reg!, bold: _bold!);
}

bool _rtl(String s) => RegExp(r'[؀-ۿ]').hasMatch(s);

pw.Widget _txt(String s, {double size = 9, bool bold = false, pw.TextAlign? align}) => pw.Text(s,
    style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal),
    textAlign: align,
    textDirection: _rtl(s) ? pw.TextDirection.rtl : pw.TextDirection.ltr);

/// Header + one section, for a page (A4) or a slip (80mm).
List<pw.Widget> _header(Report r, {required bool a4}) => [
      if (r.company.isNotEmpty)
        pw.Center(child: _txt(r.company, size: a4 ? 15 : 12, bold: true)),
      pw.Center(child: _txt(r.title, size: a4 ? 12 : 10, bold: true)),
      pw.SizedBox(height: 4),
      for (final (k, v) in [...r.meta, ('Printed', r.printedAt)])
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          _txt('$k: ', size: a4 ? 9 : 8, bold: true),
          pw.Expanded(child: _txt(v, size: a4 ? 9 : 8)),
        ]),
      pw.SizedBox(height: 4),
    ];

List<pw.Widget> _section(Section s, {required bool a4}) {
  final idx = [for (var i = 0; i < s.columns.length; i++) if (!s.columns[i].hidden && (a4 || !s.columns[i].a4Only)) i];
  final fs = a4 ? 8.5 : 8.0;
  final widths = <int, pw.TableColumnWidth>{
    for (var j = 0; j < idx.length; j++)
      j: s.columns[idx[j]].width == 0 ? const pw.FlexColumnWidth(4) : pw.FlexColumnWidth(s.columns[idx[j]].width / 6 + 0.6)
  };
  pw.Widget cell(String t, int j, {bool bold = false, bool sub = false}) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 1.5),
      child: _txt(t, size: sub ? fs - 1 : fs, bold: bold, align: s.columns[idx[j]].right ? pw.TextAlign.right : pw.TextAlign.left));
  final border = a4 ? pw.TableBorder.all(color: PdfColors.grey500, width: 0.5) : null;
  return [
    if (s.heading.isNotEmpty)
      pw.Container(
          width: double.infinity,
          color: a4 ? PdfColors.grey200 : null,
          padding: const pw.EdgeInsets.symmetric(vertical: 3, horizontal: 2),
          margin: const pw.EdgeInsets.only(top: 6, bottom: 2),
          child: _txt(s.heading, size: a4 ? 11 : 12, bold: true)),
    for (final (k, v) in s.meta)
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        _txt('$k: ', size: fs, bold: true),
        pw.Expanded(child: _txt(v, size: fs)),
      ]),
    pw.SizedBox(height: 2),
    pw.Table(columnWidths: widths, border: border, children: [
      pw.TableRow(
          decoration: pw.BoxDecoration(
              color: a4 ? PdfColors.grey300 : null,
              border: a4 ? null : const pw.Border(bottom: pw.BorderSide(width: 1))),
          children: [for (var j = 0; j < idx.length; j++) cell(s.columns[idx[j]].label, j, bold: true)]),
      if (s.rows.isEmpty)
        pw.TableRow(children: [for (var j = 0; j < idx.length; j++) cell(j == 0 ? 'No items' : '', j)]),
      for (var i = 0; i < s.rows.length; i++)
        if (s.rows[i].head)
          pw.TableRow(decoration: pw.BoxDecoration(color: a4 ? PdfColors.grey200 : null), children: [
            for (var j = 0; j < idx.length; j++) cell(j == 0 ? s.rows[i].cells.first : '', j, bold: true)
          ])
        else
          pw.TableRow(
              decoration: !a4 && s.lineAfter(i)
                  ? const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(width: 0.5, style: pw.BorderStyle.dashed)))
                  : null,
              children: [
                for (var j = 0; j < idx.length; j++)
                  cell(s.rows[i].sub ? (j < s.rows[i].cells.length ? s.rows[i].cells[j] : '') : s.rows[i].cells[idx[j]], j,
                      sub: s.rows[i].sub)
              ]),
      if (s.total != null)
        pw.TableRow(
            decoration: pw.BoxDecoration(
                color: a4 ? PdfColors.grey100 : null,
                border: a4 ? null : const pw.Border(top: pw.BorderSide(width: 1))),
            children: [for (var j = 0; j < idx.length; j++) cell(s.total![idx[j]], j, bold: true)]),
    ]),
    if (s.signatures.isNotEmpty) ...[
      pw.SizedBox(height: a4 ? 24 : 14),
      if (a4)
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
          for (final sig in s.signatures)
            pw.Column(children: [pw.Text('______________________'), _txt(sig, size: 8)])
        ])
      else
        for (final sig in s.signatures) pw.Padding(padding: const pw.EdgeInsets.only(top: 10), child: _txt('$sig: ____________________', size: 8)),
    ],
  ];
}

/// Splits sections into slips: one per cut (each shop / department its own slip).
List<List<Section>> thermalBlocks(Report r) {
  final blocks = <List<Section>>[];
  var cur = <Section>[];
  for (final s in r.sections) {
    cur.add(s);
    if (s.cutAfter) {
      blocks.add(cur);
      cur = [];
    }
  }
  if (cur.isNotEmpty || blocks.isEmpty) blocks.add(cur);
  return blocks;
}

Future<Uint8List> pdfA4(Report r) async {
  final doc = pw.Document(theme: await _theme());
  final groups = <List<Section>>[];
  for (final s in r.sections) {
    if (groups.isEmpty || s.pageBreak) groups.add([]);
    groups.last.add(s);
  }
  if (groups.isEmpty) groups.add([]);
  for (final g in groups) {
    doc.addPage(pw.MultiPage(
        maxPages: 1000, // long reports (default stops at 20 pages)
        pageFormat: PdfPageFormat.a4.copyWith(
            marginLeft: 12 * PdfPageFormat.mm, marginRight: 12 * PdfPageFormat.mm,
            marginTop: 12 * PdfPageFormat.mm, marginBottom: 12 * PdfPageFormat.mm),
        build: (ctx) => [
              ..._header(r, a4: true),
              if (g.isEmpty) _txt('No data for the selected filter.'),
              for (final s in g) ..._section(s, a4: true),
              if (r.footer.isNotEmpty) pw.Padding(padding: const pw.EdgeInsets.only(top: 8), child: _txt(r.footer, size: 7.5)),
            ],
        footer: (ctx) => pw.Align(
            alignment: pw.Alignment.centerRight, child: _txt('Page ${ctx.pageNumber} / ${ctx.pagesCount}', size: 7))));
  }
  return doc.save();
}

/// 80mm roll: one long page per slip (shop / department).
Future<Uint8List> pdfRoll(Report r, {double paperMm = 80, double? widthMm}) async {
  final doc = pw.Document(theme: await _theme());
  final w = (widthMm ?? paperMm) * PdfPageFormat.mm;
  final margin = widthMm != null ? 0.0 : 4 * PdfPageFormat.mm;
  for (final block in thermalBlocks(r)) {
    doc.addPage(pw.Page(
        pageFormat: PdfPageFormat(w, double.infinity, marginLeft: margin, marginRight: margin, marginTop: 2 * PdfPageFormat.mm,
            marginBottom: 6 * PdfPageFormat.mm),
        build: (ctx) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              ..._header(r, a4: false),
              if (block.isEmpty) _txt('No data for the selected filter.', size: 8),
              for (final s in block) ..._section(s, a4: false),
              if (r.footer.isNotEmpty) pw.Padding(padding: const pw.EdgeInsets.only(top: 6), child: _txt(r.footer, size: 7)),
            ])));
  }
  return doc.save();
}

// ------------------------------------------------------------ ESC/POS text
const _init = [0x1b, 0x40];
const _alignL = [0x1b, 0x61, 0], _alignC = [0x1b, 0x61, 1];
const _boldOn = [0x1b, 0x45, 1], _boldOff = [0x1b, 0x45, 0];
const _dblH = [0x1d, 0x21, 0x01], _normal = [0x1d, 0x21, 0x00];
const _feed = [0x1b, 0x64, 5];
const _cut = [0x1d, 0x56, 0x42, 0x00];

List<int> _enc(String s) => latin1.encode(s.runes.map((c) => c < 256 ? String.fromCharCode(c) : '?').join());

List<String> _wrap(String t, int w) {
  if (t.length <= w) return [t];
  final out = <String>[];
  var line = '';
  for (final word in t.split(' ')) {
    if (line.isEmpty) {
      line = word;
    } else if (line.length + 1 + word.length <= w) {
      line = '$line $word';
    } else {
      out.add(line);
      line = word;
    }
    while (line.length > w) {
      out.add(line.substring(0, w));
      line = line.substring(w);
    }
  }
  if (line.isNotEmpty) out.add(line);
  return out.isEmpty ? [''] : out;
}

List<String> _fmtRow(List<String> cells, List<Col> cols, List<int> idx, int chars) {
  // a fixed column (quantities, UoM) is never cut: it grows to fit, the text column gets narrower
  int fw(int i) {
    final t = i < cells.length ? cells[i] : '';
    return t.length > cols[i].width ? t.length : cols[i].width;
  }

  final fixed = idx.fold<int>(0, (a, i) => a + (cols[i].width == 0 ? 0 : fw(i)));
  final flexN = idx.where((i) => cols[i].width == 0).length;
  final flexW = ((chars - fixed - (idx.length - 1)) ~/ (flexN == 0 ? 1 : flexN)).clamp(6, chars);
  final wrapped = <(List<String>, int, bool)>[];
  for (final i in idx) {
    final w = cols[i].width == 0 ? flexW : fw(i);
    final t = i < cells.length ? cells[i] : '';
    wrapped.add((cols[i].width == 0 ? _wrap(t, w) : [t], w, cols[i].right));
  }
  final n = wrapped.fold<int>(1, (a, e) => e.$1.length > a ? e.$1.length : a);
  return [
    for (var k = 0; k < n; k++)
      wrapped.map((e) {
        final t = k < e.$1.length ? e.$1[k] : '';
        return e.$3 ? t.padLeft(e.$2) : t.padRight(e.$2);
      }).join(' ').trimRight()
  ];
}

Uint8List escposText(Report r, {int chars = 48, bool cut = true}) {
  final out = <int>[..._init];
  for (final secs in thermalBlocks(r)) {
    out.addAll(_alignC);
    if (r.company.isNotEmpty) out..addAll(_boldOn)..addAll(_dblH)..addAll(_enc(r.company))..add(10)..addAll(_normal)..addAll(_boldOff);
    out..addAll(_boldOn)..addAll(_enc(r.title))..add(10)..addAll(_boldOff)..addAll(_alignL);
    for (final (k, v) in [...r.meta, ('Printed', r.printedAt)]) {
      for (final l in _wrap('$k: $v', chars)) {
        out..addAll(_enc(l))..add(10);
      }
    }
    if (r.title == 'PRINTER TEST') {
      // width check: choose the largest number whose line prints on ONE line (Settings > Characters per line)
      out.addAll(_enc('\nWidth check - choose the largest number\nthat prints on ONE line:\n'));
      for (final n in [32, 42, 48, 56, 69]) {
        out..addAll(_enc('$n ${'-' * (n - 4)}>|'))..add(10);
      }
    }
    if (secs.isEmpty) out.addAll(_enc('No data for the selected filter.\n'));
    for (final s in secs) {
      final idx = [for (var i = 0; i < s.columns.length; i++) if (!s.columns[i].hidden && !s.columns[i].a4Only) i];
      out.add(10);
      // normal height: double height overprinted the next line on some printers
      if (s.heading.isNotEmpty) out..addAll(_boldOn)..addAll(_enc(s.heading))..add(10)..addAll(_boldOff);
      for (final (k, v) in s.meta) {
        for (final l in _wrap('$k: $v', chars)) {
          out..addAll(_enc(l))..add(10);
        }
      }
      out..addAll(_enc('${'-' * chars}\n'))..addAll(_boldOn);
      for (final l in _fmtRow([for (final c in s.columns) c.label], s.columns, idx, chars)) {
        out..addAll(_enc(l))..add(10);
      }
      out..addAll(_boldOff)..addAll(_enc('${'-' * chars}\n'));
      for (var ri = 0; ri < s.rows.length; ri++) {
        final row = s.rows[ri];
        if (row.head) {
          out..addAll(_boldOn)..addAll(_enc('${row.cells.first}\n'))..addAll(_boldOff);
          continue;
        }
        var cells = row.cells;
        if (row.sub) {
          final full = List<String>.filled(s.columns.length, '');
          for (var j = 0; j < idx.length && j < cells.length; j++) {
            full[idx[j]] = cells[j];
          }
          cells = full;
        }
        for (final l in _fmtRow(cells, s.columns, idx, chars)) {
          out..addAll(_enc(l))..add(10);
        }
        if (s.lineAfter(ri)) out..addAll(_enc('${'-' * chars}'))..add(10);
      }
      if (s.total != null) {
        out..addAll(_enc('${'=' * chars}\n'))..addAll(_boldOn);
        for (final l in _fmtRow(s.total!, s.columns, idx, chars)) {
          out..addAll(_enc(l))..add(10);
        }
        out.addAll(_boldOff);
      }
      for (final sig in s.signatures) {
        out.addAll(_enc('\n\n$sig: ${'_' * (chars - sig.length - 2).clamp(10, chars)}\n'));
      }
    }
    if (r.footer.isNotEmpty) {
      out.add(10);
      for (final l in _wrap(r.footer, chars)) {
        out..addAll(_enc(l))..add(10);
      }
    }
    out.addAll(_feed);
    if (cut) out.addAll(_cut);
  }
  return Uint8List.fromList(out);
}

// ----------------------------------------------------------- ESC/POS image
/// Renders each slip as a 1-bit raster (GS v 0) - Arabic and any font print as on screen.
Future<Uint8List> escposImage(Report r, {int widthDots = 576, bool cut = true}) async {
  final out = <int>[..._init];
  const dpi = 203.0;
  final widthMm = widthDots / dpi * 25.4;
  for (final block in thermalBlocks(r)) {
    final one = Report(r.title, r.meta, block, company: r.company, footer: r.footer);
    final pdf = await pdfRoll(one, widthMm: widthMm);
    await for (final page in Printing.raster(pdf, dpi: dpi)) {
      final png = await page.toPng();
      final im = img.decodePng(png);
      if (im == null) continue;
      final g = img.grayscale(im.width == widthDots ? im : img.copyResize(im, width: widthDots));
      final bpr = (widthDots + 7) ~/ 8;
      for (var y0 = 0; y0 < g.height; y0 += 128) {
        final rows = (g.height - y0) < 128 ? g.height - y0 : 128;
        final data = Uint8List(bpr * rows);
        for (var y = 0; y < rows; y++) {
          for (var x = 0; x < widthDots; x++) {
            if (g.getPixel(x, y0 + y).r < 150) data[y * bpr + (x >> 3)] |= 0x80 >> (x & 7);
          }
        }
        out.addAll([0x1d, 0x76, 0x30, 0x00, bpr & 0xff, bpr >> 8, rows & 0xff, rows >> 8]);
        out.addAll(data);
      }
    }
    out.addAll(_feed);
    if (cut) out.addAll(_cut);
  }
  return Uint8List.fromList(out);
}

/// Plain text version (for sharing on WhatsApp etc.)
String plainText(Report r, {int chars = 42}) {
  final b = StringBuffer();
  for (final secs in thermalBlocks(r)) {
    if (r.company.isNotEmpty) b.writeln(r.company);
    b.writeln(r.title);
    for (final (k, v) in r.meta) {
      b.writeln('$k: $v');
    }
    for (final s in secs) {
      final idx = [for (var i = 0; i < s.columns.length; i++) if (!s.columns[i].hidden && !s.columns[i].a4Only) i];
      b.writeln();
      if (s.heading.isNotEmpty) b.writeln('*${s.heading}*');
      for (final (k, v) in s.meta) {
        b.writeln('$k: $v');
      }
      for (final row in s.rows) {
        if (row.head) {
          b.writeln('_${row.cells.first}_');
          continue;
        }
        b.writeln(row.sub ? row.cells.join(' ') : [for (final i in idx) row.cells[i]].where((c) => c.isNotEmpty).join('  '));
      }
      if (s.total != null) b.writeln([for (final i in idx) s.total![i]].where((c) => c.isNotEmpty).join('  '));
    }
    b.writeln();
  }
  return b.toString();
}
