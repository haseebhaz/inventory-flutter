// Report builders: each returns a format-neutral Report that print/render.dart turns into
// an A4 PDF, an 80mm PDF / image, or ESC/POS text. Same reports as the Windows Python app.
import 'package:intl/intl.dart';

import '../core/services.dart';
import '../core/util.dart';

class Col {
  final String label;
  final bool right;
  final int width; // fixed chars on thermal (0 = flexible product column)
  final bool a4Only;
  const Col(this.label, {this.right = false, this.width = 0, this.a4Only = false});
  /// product codes are not printed (kept in data for sorting/scan only)
  bool get hidden => label == 'Code';
}

class RRow {
  final List<String> cells;
  final bool sub; // indented shop line under a product (thermal production sheet)
  final bool head; // group heading inside a table (e.g. a department): first cell, bold, full width
  const RRow(this.cells, {this.sub = false, this.head = false});
}

class Section {
  final String heading;
  final List<Col> columns;
  final List<RRow> rows;
  final List<String>? total;
  final List<(String, String)> meta;
  final bool pageBreak;
  bool cutAfter;
  final List<String> signatures;
  /// thermal: a thin dashed line after each product (with its shop lines) - easier to follow a row
  final bool rowLines;
  Section(this.heading, this.columns, this.rows,
      {this.total, this.meta = const [], this.pageBreak = false, this.cutAfter = false, this.signatures = const [],
      this.rowLines = false});

  /// Draw a row line after row [i]: it ends a product block and more products follow.
  bool lineAfter(int i) =>
      rowLines && !rows[i].head && i + 1 < rows.length && !rows[i + 1].sub && !rows[i + 1].head;
}

class Report {
  String title;
  final List<(String, String)> meta;
  final List<Section> sections;
  final String company;
  String footer;
  final String printedAt = DateFormat('dd-MM-yyyy HH:mm').format(DateTime.now());
  Report(this.title, this.meta, this.sections, {this.company = '', this.footer = ''});
}

/// Common view of a single transfer or a whole request (chain) for reports.
class Src {
  final int? outletId;
  final String outlet, name, state, scheduledDate, dateDone, receiptName, rootName, requestedBy;
  final int tripNo;
  final int? run;
  final List<Line> lines;
  /// supplying outlet (outlet to outlet), '' = main store
  final String from;
  /// the shop's special message on the request
  final String note;
  /// outlet's urgent same-day request
  final bool urgent;
  /// products closed short on this trip (no balance kept for them)
  final Set<int> closed;
  Src(this.outletId, this.outlet, this.name, this.state, this.scheduledDate, this.lines,
      {this.dateDone = '', this.receiptName = '', this.rootName = '', this.tripNo = 1, this.run, this.requestedBy = '', this.from = '', this.note = '', this.urgent = false, this.closed = const {}});
  factory Src.p(Picking p, {String from = ''}) => Src(p.outletId, p.outlet, p.name, stateLabel[p.state] ?? p.state, p.scheduledDate, p.lines,
      dateDone: p.dateDone, receiptName: p.receiptName, rootName: p.rootName, tripNo: p.tripNo, run: p.run, requestedBy: p.requestedBy, from: from, note: p.note, urgent: p.urgent, closed: closedOf(p.origin));
  factory Src.c(Chain c, {String from = ''}) =>
      Src(c.outletId, c.outlet, c.name, c.state, c.scheduledDate, c.lines, dateDone: c.dateDone ?? '', requestedBy: c.requestedBy, from: from, note: c.note, urgent: c.urgent);
}

const reportTypes = {
  'production': 'Production sheet - by department (shop-wise + total)',
  'picking': 'Picking list - shop wise, by department (accepted requests)',
  'req_total': 'Requests - total wise (all shops)',
  'req_shop': 'Requests - shop wise',
  'req_matrix': 'Requests - product x shop matrix',
  'iss_shop': 'Issue - shop wise (requested vs issued)',
  'iss_total': 'Issue - total wise (requested vs issued)',
  'dispatch': 'Driver dispatch note - shop wise (per vehicle run)',
  'shortage': 'Shortage report - requested vs delivered vs received (date-wise)',
};

String period(DateTime? from, DateTime? to) {
  if (from == null) return 'All dates';
  final a = fmtDate(from), b = fmtDate(to ?? from);
  return a == b ? a : '$a to $b';
}

Map<int?, String> _shops(List<Src> ps) {
  final s = [...ps]..sort((a, b) => a.outlet.compareTo(b.outlet));
  return {for (final p in s) p.outletId: p.outlet};
}

class _Tot {
  final Line line;
  final Map<int?, double> byShop = {};
  double requested = 0, issued = 0;
  _Tot(this.line);
}

List<_Tot> _productTotals(List<Src> ps, {bool byIssued = false}) {
  final out = <int, _Tot>{};
  for (final p in ps) {
    for (final l in p.lines) {
      final d = out.putIfAbsent(l.productId, () => _Tot(l));
      d.byShop[p.outletId] = (d.byShop[p.outletId] ?? 0) + (byIssued ? l.issued : l.requested);
      d.requested += l.requested;
      d.issued += l.issued;
    }
  }
  final v = out.values.toList()
    ..sort((a, b) {
      final x = a.line.department.compareTo(b.line.department);
      if (x != 0) return x;
      return a.line.name.compareTo(b.line.name);
    });
  return v;
}

String _item(Line l) => pname(l.product);

/// Lines sorted by category (department), keeping their own order inside each category.
List<Line> byDepartment(List<Line> lines) {
  final order = <String>[];
  for (final l in lines) {
    if (!order.contains(l.department)) order.add(l.department);
  }
  order.sort((a, b) => a.isEmpty ? 1 : b.isEmpty ? -1 : a.toLowerCase().compareTo(b.toLowerCase()));
  return [for (final d in order) ...lines.where((l) => l.department == d)];
}

/// Category-wise: a bold category heading before each group of products (items already sorted by category).
List<RRow> _byCat<T>(Iterable<T> items, String Function(T) cat, RRow Function(T) row) {
  final out = <RRow>[];
  String? last;
  for (final it in items) {
    final c = cat(it).trim().isEmpty ? 'No category' : cat(it).trim();
    if (c != last) {
      out.add(RRow([c], head: true));
      last = c;
    }
    out.add(row(it));
  }
  return out;
}

/// Filter by order (request) numbers: [filter] is one or more numbers, comma separated; part of a
/// number is enough ("00298" finds CBQ/INT/00298). Empty = all orders.
List<String> orderTokens(String filter) =>
    filter.split(RegExp(r'[,;\s]+')).map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty).toList();
bool orderMatches(List<String> tokens, Iterable<String> names) =>
    tokens.isEmpty || names.any((n) => tokens.any((t) => n.toLowerCase().contains(t)));
String _q(double v) => fmtQty(v);
double _sum(Iterable<double> it) => it.fold(0.0, (a, b) => a + b);

/// The required dates of the requests themselves (not the From / To used to search).
String requiredPeriod(List<Src> ps, {DateTime? from, DateTime? to}) {
  final ds = ps.map((p) => utcToLocal(p.scheduledDate)).whereType<DateTime>().map(dateOnly).toList()..sort();
  return ds.isEmpty ? period(from, to) : period(ds.first, ds.last);
}

Report build(String kind, List<Src> ps, String fmt,
    {DateTime? from, DateTime? to, String company = '', Set<String>? departments}) {
  // Dispatch is by issue date (the search range); everything else shows the requests' own required dates.
  final per = kind == 'dispatch' ? period(from, to) : requiredPeriod(ps, from: from, to: to);
  switch (kind) {
    case 'production':
      return productionSheet(ps, fmt, per, company, departments);
    case 'picking':
      return pickingList(ps, fmt, per, company, departments);
    case 'req_total':
      return totals(ps, per, company, issue: false);
    case 'req_shop':
      return shopWise(ps, per, company, issue: false);
    case 'req_matrix':
      return matrix(ps, fmt, per, company);
    case 'iss_shop':
      return shopWise(ps, per, company, issue: true);
    case 'iss_total':
      return totals(ps, per, company, issue: true);
    case 'dispatch':
      return dispatch(ps, per, company);
  }
  throw ArgumentError(kind);
}

Report productionSheet(List<Src> ps, String fmt, String per, String company, [Set<String>? departments]) {
  final shops = _shops(ps);
  final byDept = <String, List<_Tot>>{};
  for (final d in _productTotals(ps)) {
    byDept.putIfAbsent(d.line.department, () => []).add(d);
  }
  final sections = <Section>[];
  for (final dept in byDept.keys.toList()..sort()) {
    if (departments != null && departments.isNotEmpty && !departments.contains(dept)) continue;
    final items = byDept[dept]!;
    List<Col> cols;
    List<RRow> rows;
    List<String> total;
    if (fmt == 'a4') {
      cols = [const Col('Code', width: 6), const Col('Product'), const Col('UoM', width: 5),
        for (final n in shops.values) Col(n, right: true, width: 6), const Col('TOTAL', right: true, width: 7)];
      rows = [
        for (final d in items)
          RRow([d.line.code, _item(d.line), d.line.uom,
            for (final s in shops.keys) (d.byShop[s] ?? 0) > 0 ? _q(d.byShop[s]!) : '-', _q(d.requested)])
      ];
      total = ['', 'Total', '', for (final s in shops.keys) _q(_sum(items.map((d) => d.byShop[s] ?? 0))),
        _q(_sum(items.map((d) => d.requested)))];
    } else if (fmt == 'thermal_wide' && shops.length <= 7) {
      // 4 inch roll (64+ characters): the A4 layout - one column per shop - with short shop names;
      // up to 5 shops 6 characters a column, 6-7 shops 5 characters (numbers up to 99999 still fit)
      final short = shortShopNames(shops.values.toList());
      final w = shops.length <= 5 ? 6 : 5;
      cols = [const Col('Product'), Col('UoM', width: shops.length <= 5 ? 4 : 3),
        for (final n in shops.values) Col(short[n]!, right: true, width: w), Col('TOTAL', right: true, width: w)];
      rows = [
        for (final d in items)
          RRow([_item(d.line), d.line.uom,
            for (final s in shops.keys) (d.byShop[s] ?? 0) > 0 ? _q(d.byShop[s]!) : '-', _q(d.requested)])
      ];
      total = ['Total', '', for (final s in shops.keys) _q(_sum(items.map((d) => d.byShop[s] ?? 0))),
        _q(_sum(items.map((d) => d.requested)))];
    } else {
      cols = [const Col('Item'), const Col('UoM', width: 5), const Col('Total', right: true, width: 7)];
      rows = [];
      for (final d in items) {
        rows.add(RRow([_item(d.line), d.line.uom, _q(d.requested)]));
        shops.forEach((s, n) {
          if ((d.byShop[s] ?? 0) > 0) rows.add(RRow(['  $n', '', _q(d.byShop[s]!)], sub: true));
        });
      }
      total = ['Total qty', '', _q(_sum(items.map((d) => d.requested)))];
    }
    final wide = fmt == 'thermal_wide' && shops.length <= 7;
    final short = wide ? shortShopNames(shops.values.toList()) : const <String, String>{};
    sections.add(Section('DEPARTMENT: $dept', cols, rows,
        total: total,
        meta: [('Items', '${items.length}'), if (wide) ('Shops', [for (final e in short.entries) '${e.value} = ${e.key}'].join('   '))],
        pageBreak: sections.isNotEmpty, cutAfter: true,
        signatures: ['Prepared by', 'Production'],
        rowLines: fmt != 'a4'));
  }
  return Report('PRODUCTION REQUEST SHEET',
      [('Required date', per), ('Shops', shops.values.isEmpty ? '-' : shops.values.join(', '))], sections,
      company: company);
}

/// After production: one page per shop, products under department headings; Picked and Tick
/// are left blank for the staff who arrange each shop's delivery.
Report pickingList(List<Src> ps, String fmt, String per, String company, [Set<String>? departments]) {
  final byShop = <int?, List<Src>>{};
  for (final p in ps) {
    byShop.putIfAbsent(p.outletId, () => []).add(p);
  }
  final shopIds = byShop.keys.toList()..sort((a, b) => byShop[a]!.first.outlet.compareTo(byShop[b]!.first.outlet));
  final box = fmt == 'a4' ? '\u2610' : '[ ]';
  // Variant only when some product has one; order: Product, UoM, Demand, Picked, Tick
  final withVariant = ps.any((p) => p.lines.any((l) => l.requested > 0 && l.variant.trim().isNotEmpty));
  final cols = [
    const Col('Product'),
    if (withVariant) const Col('Variant', width: 10),
    const Col('UoM', width: 5),
    const Col('Demand', right: true, width: 7),
    const Col('Picked', right: true, width: 7),
    const Col('Tick', width: 4),
  ];
  final sections = <Section>[];
  for (final sid in shopIds) {
    final reqs = byShop[sid]!;
    final agg = <int, (Line, double)>{};
    for (final p in reqs) {
      for (final l in p.lines) {
        if (l.requested <= 0) continue;
        if (departments != null && departments.isNotEmpty && !departments.contains(l.department)) continue;
        final e = agg[l.productId];
        agg[l.productId] = (l, (e?.$2 ?? 0) + l.requested);
      }
    }
    if (agg.isEmpty) continue;
    final byDept = <String, List<(Line, double)>>{};
    for (final e in agg.values) {
      byDept.putIfAbsent(e.$1.department, () => []).add(e);
    }
    final rows = <RRow>[];
    for (final d in byDept.keys.toList()..sort()) {
      rows.add(RRow([d, for (var i = 1; i < cols.length; i++) ''], head: true));
      final items = byDept[d]!..sort((a, b) => a.$1.name.toLowerCase().compareTo(b.$1.name.toLowerCase()));
      for (final (l, q) in items) {
        rows.add(RRow([l.name, if (withVariant) l.variant, l.uom, _q(q), '', box]));
      }
    }
    sections.add(Section('SHOP: ${reqs.first.outlet}', cols, rows,
        meta: [if (reqs.any((p) => p.urgent)) ('URGENT', 'for today: ${reqs.where((p) => p.urgent).map((p) => p.name).join(', ')}'),
          ('Requests', reqs.map((p) => p.name).join(', ')), ('Required', requiredPeriod(reqs)), ('Items', '${agg.length}'),
          if (reqs.any((p) => p.note.isNotEmpty)) ('NOTE', reqs.map((p) => p.note).where((n) => n.isNotEmpty).toSet().join(' / '))],
        pageBreak: sections.isNotEmpty, cutAfter: true, signatures: ['Picked by', 'Checked by']));
  }
  return Report('PICKING LIST', [('Required date', per)], sections, company: company);
}

Report totals(List<Src> ps, String per, String company, {required bool issue}) {
  final items = _productTotals(ps);
  List<Col> cols;
  List<RRow> rows;
  List<String> total;
  String title;
  if (issue) {
    cols = [const Col('Code', width: 6, a4Only: true), const Col('Product'), const Col('UoM', width: 5),
      const Col('Req', right: true, width: 6), const Col('Issued', right: true, width: 7), const Col('Diff', right: true, width: 6)];
    rows = _byCat(items, (d) => d.line.department,
        (d) => RRow([d.line.code, _item(d.line), d.line.uom, _q(d.requested), _q(d.issued), _q(d.issued - d.requested)]));
    final tr = _sum(items.map((d) => d.requested)), ti = _sum(items.map((d) => d.issued));
    total = ['', 'TOTAL', '', _q(tr), _q(ti), _q(ti - tr)];
    title = 'ISSUE SUMMARY - TOTAL WISE';
  } else {
    cols = [const Col('Code', width: 6, a4Only: true), const Col('Product'), const Col('UoM', width: 5),
      const Col('Qty', right: true, width: 8)];
    rows = _byCat(items, (d) => d.line.department, (d) => RRow([d.line.code, _item(d.line), d.line.uom, _q(d.requested)]));
    total = ['', 'TOTAL', '', _q(_sum(items.map((d) => d.requested)))];
    title = 'REQUEST SUMMARY - TOTAL WISE';
  }
  final shops = _shops(ps);
  return Report(title, [('Date', per), ('Shops', shops.values.isEmpty ? '-' : shops.values.join(', ')), ('Requests', '${ps.length}')],
      [Section('All shops', cols, rows, total: total)], company: company);
}

Map<int?, List<Src>> _byShop(List<Src> ps, int Function(Src, Src) order) {
  final s = [...ps]..sort(order);
  final m = <int?, List<Src>>{};
  for (final p in s) {
    m.putIfAbsent(p.outletId, () => []).add(p);
  }
  return m;
}

Report shopWise(List<Src> ps, String per, String company, {required bool issue}) {
  final byShop = _byShop(ps, (a, b) => a.outlet != b.outlet ? a.outlet.compareTo(b.outlet) : a.scheduledDate.compareTo(b.scheduledDate));
  final sections = <Section>[];
  for (final picks in byShop.values) {
    final items = _productTotals(picks);
    List<Col> cols;
    List<RRow> rows;
    List<String> total;
    final tr = _sum(items.map((d) => d.requested)), ti = _sum(items.map((d) => d.issued));
    if (issue) {
      cols = [const Col('Code', width: 6, a4Only: true), const Col('Product'), const Col('UoM', width: 5),
        const Col('Req', right: true, width: 6), const Col('Issued', right: true, width: 7), const Col('Diff', right: true, width: 6)];
      rows = _byCat(items, (d) => d.line.department,
          (d) => RRow([d.line.code, _item(d.line), d.line.uom, _q(d.requested), _q(d.issued), _q(d.issued - d.requested)]));
      total = ['', 'TOTAL', '', _q(tr), _q(ti), _q(ti - tr)];
    } else {
      cols = [const Col('Code', width: 6, a4Only: true), const Col('Product'), const Col('UoM', width: 5),
        const Col('Req', right: true, width: 6), const Col('Issued', right: true, width: 7)];
      rows = _byCat(items, (d) => d.line.department,
          (d) => RRow([d.line.code, _item(d.line), d.line.uom, _q(d.requested), d.issued > 0 ? _q(d.issued) : '-']));
      total = ['', 'TOTAL', '', _q(tr), _q(ti)];
    }
    final refs = picks.map((p) => '${p.name} (${p.state}${p.from.isNotEmpty ? ', from ${p.from}' : ''})').join(', ');
    final by = picks.map((p) => p.requestedBy).where((n) => n.isNotEmpty).toSet().join(', ');
    sections.add(Section('SHOP: ${picks.first.outlet}', cols, rows,
        total: total,
        meta: [('Ref', refs), if (by.isNotEmpty) ('Requested by', by),
          if (picks.any((p) => p.note.isNotEmpty)) ('NOTE', picks.map((p) => p.note).where((n) => n.isNotEmpty).toSet().join(' / '))],
        pageBreak: sections.isNotEmpty, cutAfter: true));
  }
  return Report(issue ? 'ISSUE REPORT - SHOP WISE' : 'REQUEST REPORT - SHOP WISE', [('Date', per)], sections, company: company);
}

Report matrix(List<Src> ps, String fmt, String per, String company) {
  if (fmt != 'a4') {
    return productionSheet(ps, fmt, per, company)..title = 'REQUESTS - PRODUCT x SHOP';
  }
  final shops = _shops(ps);
  final items = _productTotals(ps);
  final cols = [const Col('Code', width: 6), const Col('Product'), const Col('UoM', width: 5),
    for (final n in shops.values) Col(n, right: true, width: 6), const Col('TOTAL', right: true, width: 7)];
  final rows = _byCat(items, (d) => d.line.department, (d) => RRow([d.line.code, _item(d.line), d.line.uom,
        for (final s in shops.keys) (d.byShop[s] ?? 0) > 0 ? _q(d.byShop[s]!) : '-', _q(d.requested)]));
  final total = ['', 'TOTAL', '', for (final s in shops.keys) _q(_sum(items.map((d) => d.byShop[s] ?? 0))),
    _q(_sum(items.map((d) => d.requested)))];
  return Report('REQUESTS - PRODUCT x SHOP', [('Date', per)], [Section('All departments', cols, rows, total: total)], company: company);
}

Report dispatch(List<Src> ps, String per, String company, {String driver = '', String vehicle = '', int? run}) {
  final byShop = _byShop(ps, (a, b) => a.outlet != b.outlet ? a.outlet.compareTo(b.outlet) : a.dateDone.compareTo(b.dateDone));
  final sections = <Section>[];
  for (final picks in byShop.values) {
    final items = _productTotals(picks, byIssued: true);
    const cols = [Col('Code', width: 6, a4Only: true), Col('Product'), Col('UoM', width: 5), Col('Qty', right: true, width: 8)];
    final rows = _byCat(items.where((d) => d.issued > 0), (d) => d.line.department, (d) => RRow([d.line.code, _item(d.line), d.line.uom, _q(d.issued)]));
    final total = ['', 'TOTAL (${items.where((d) => d.issued > 0).length} items)', '', _q(_sum(items.map((d) => d.issued)))];
    final reqs = (picks.map((p) => p.rootName.isNotEmpty ? p.rootName : p.name).toSet().toList()..sort()).join(', ');
    final meta = [
      ('Request', reqs),
      ('Delivery', picks.map((p) => 'trip ${p.tripNo}${p.run != null ? ' (run ${p.run})' : ''}').join(', ')),
      ('Issue ref', picks.map((p) => p.name).join(', ')),
      ('Receipt ref', picks.map((p) => p.receiptName.isEmpty ? '-' : p.receiptName).join(', ')),
      ('Issued', picks.map((p) => fmtDt(p.dateDone)).join(', ')),
    ];
    final closedNames = {
      for (final p in picks)
        for (final l in p.lines)
          if (p.closed.contains(l.productId)) '${_item(l)} ${_q((l.requested - l.issued).clamp(0, double.infinity))} ${l.uom}'
    };
    if (closedNames.isNotEmpty) meta.add(('Closed short', closedNames.join(', ')));
    sections.add(Section('DELIVER TO: ${picks.first.outlet}', cols, rows,
        total: total, meta: meta, pageBreak: sections.isNotEmpty, cutAfter: true,
        signatures: ['Store keeper', 'Driver', 'Shop received by']));
  }
  final meta = [('Date', per), ('Shops', '${byShop.length}')];
  if (run != null) meta.add(('Vehicle run', '$run'));
  if (driver.isNotEmpty) meta.add(('Driver', driver));
  if (vehicle.isNotEmpty) meta.add(('Vehicle', vehicle));
  return Report('DELIVERY NOTE - DRIVER', meta, sections, company: company);
}

Report shortage(List<Chain> chains, String per, String company, {bool onlyIssues = true}) {
  const cols = [Col('Code', width: 5, a4Only: true), Col('Product'), Col('UoM', width: 5), Col('Req', right: true, width: 5),
    Col('Deliv', right: true, width: 5), Col('Recv', right: true, width: 5), Col('Transit', right: true, width: 5, a4Only: true),
    Col('ToDel', right: true, width: 5), Col('Short', right: true, width: 5)];
  final sections = <Section>[];
  final grand = List<double>.filled(6, 0);
  final sorted = [...chains]
    ..sort((a, b) {
      final x = a.scheduledDate.compareTo(b.scheduledDate);
      if (x != 0) return x;
      final y = a.outlet.compareTo(b.outlet);
      return y != 0 ? y : a.id.compareTo(b.id);
    });
  for (final ch in sorted) {
    final tot = List<double>.filled(6, 0);
    final keep = <Line>[];
    for (final l in ch.lines) {
      final vals = [l.requested, l.issued, l.received, l.inTransit, l.pending, l.short];
      for (var i = 0; i < 6; i++) {
        tot[i] += vals[i];
      }
      if (onlyIssues && l.short == 0 && l.pending == 0 && l.inTransit == 0) continue;
      keep.add(l);
    }
    keep.sort((a, b) => a.department != b.department ? a.department.compareTo(b.department) : a.name.compareTo(b.name));
    final rows = _byCat(keep, (l) => l.department, (l) => RRow([l.code, l.name, l.uom,
          for (final v in [l.requested, l.issued, l.received, l.inTransit, l.pending, l.short]) v != 0 ? _q(v) : '-']));
    for (var i = 0; i < 6; i++) {
      grand[i] += tot[i];
    }
    if (onlyIssues && rows.isEmpty) continue;
    var trips = [for (var i = 0; i < ch.deliveries.length; i++) 'trip ${i + 1} ${fmtDt(ch.deliveries[i].dateDone)}'].join('; ');
    if (trips.isEmpty) trips = 'none yet';
    final status = ch.state + (tot[3] != 0 ? '  - awaiting shop acceptance' : '');
    sections.add(Section('${fmtDt(ch.scheduledDate, time: false)}  ${ch.outlet}', cols, rows,
        total: ['', 'TOTAL', '', for (final v in tot) _q(v)],
        meta: [('Request', ch.name + (ch.late ? '   LATE ORDER' : '')), ('Status', status), ('Deliveries', trips)]));
  }
  if (sections.isNotEmpty) sections.last.cutAfter = true;
  return Report('SHORTAGE REPORT', [
    ('Required date', per),
    ('Shown', onlyIssues ? 'only lines with shortage / pending' : 'all lines'),
    ('All requests', 'req ${_q(grand[0])}  deliv ${_q(grand[1])}  recv ${_q(grand[2])}  short ${_q(grand[5])}'),
  ], sections, company: company)
    ..footer = 'Deliv = loaded on vehicle (all trips). Recv = accepted by shop. Transit = delivered, not yet '
        'accepted. ToDel = still to deliver. Short = request closed without that qty.';
}

/// Checking sheet from the Issue screen: requested vs issued as typed now.
class IssueRow {
  final Map<String, dynamic> product;
  final String code, barcode, name, dept, uom;
  final double req;
  double iss;
  final bool extra;
  IssueRow(this.product, this.code, this.barcode, this.name, this.dept, this.uom, this.req, this.iss, this.extra);
}

Report issueSheet(String outlet, String request, int tripNo, String scheduled, bool late, List<IssueRow> rows,
    String company, {int? run, String requestedBy = '', String note = ''}) {
  const cols = [Col('Code', width: 6, a4Only: true), Col('Product'), Col('UoM', width: 5),
    Col('Req', right: true, width: 6), Col('Issued', right: true, width: 7)];
  // grouped under category (department) headings; inside a category the request's own order is kept
  final order = <String>[];
  for (final r in rows) {
    final c = r.dept.trim();
    if (!order.contains(c)) order.add(c);
  }
  final sorted = [for (final c in order) ...rows.where((r) => r.dept.trim() == c)];
  final lines = _byCat(sorted, (r) => r.dept,
      (r) => RRow([r.code, pname(r.product) + (r.extra ? ' (extra)' : ''), r.uom, _q(r.req), r.iss > 0 ? _q(r.iss) : '-']));
  final total = ['', 'TOTAL (${rows.length} items)', '', _q(_sum(rows.map((r) => r.req))), _q(_sum(rows.map((r) => r.iss)))];
  final meta = [('Request', request), ('Trip', '$tripNo'), ('Required', fmtDt(scheduled, time: false) + (late ? '  LATE' : ''))];
  if (run != null) meta.add(('Vehicle run', '$run'));
  if (requestedBy.isNotEmpty) meta.add(('Requested by', requestedBy));
  if (note.isNotEmpty) meta.add(('NOTE', note));
  return Report('ISSUE SHEET', meta,
      [Section('SHOP: $outlet', cols, lines, total: total, cutAfter: true, signatures: ['Store keeper'])], company: company);
}

Report requestReview(String outlet, String required, String note, List<(Map<String, dynamic>, double)> lines, String company,
    {bool late = false, String status = 'NOT YET SENT', String ref = '', String requestedBy = ''}) {
  const cols = [Col('Code', width: 6, a4Only: true), Col('Product'), Col('UoM', width: 5), Col('Qty', right: true, width: 8)];
  final rows = [for (final (p, q) in lines) RRow([str(p['default_code']), pname(p), m2oName(p['uom_id']), _q(q)])];
  final total = ['', 'TOTAL (${rows.length} items)', '', _q(_sum(lines.map((l) => l.$2)))];
  final meta = [('Shop', outlet), ('Required', required + (late ? '   LATE ORDER' : '')), ('Status', status)];
  if (ref.isNotEmpty) meta.insert(0, ('Request', ref));
  if (requestedBy.isNotEmpty) meta.add(('Requested by', requestedBy));
  if (note.isNotEmpty) meta.add(('Note', note));
  return Report('STOCK REQUEST', meta,
      [Section('', cols, rows, total: total, cutAfter: true, signatures: ['Requested by'])], company: company);
}

Report receiptNote(Picking rc, String company) {
  const cols = [Col('Code', width: 6, a4Only: true), Col('Product'), Col('UoM', width: 5),
    Col('Req', right: true, width: 6), Col('Issued', right: true, width: 7)];
  final closed = closedOf(rc.origin);
  // grouped under category headings; the delivery's own order is kept inside each category
  final ls = byDepartment(rc.lines);
  final rows = _byCat(ls, (l) => l.department, (l) => RRow([
        l.code,
        '${_item(l)}${closed.contains(l.productId) && l.asked > l.requested ? ' (closed short)' : ''}',
        l.uom,
        l.asked > 0 ? _q(l.asked) : '-',
        _q(l.requested)
      ]));
  final total = ['', 'TOTAL (${rc.lines.length} items)', '', _q(_sum(rc.lines.map((l) => l.asked))), _q(_sum(rc.lines.map((l) => l.requested)))];
  return Report('GOODS RECEIVED NOTE', [
    ('Shop', rc.outlet), ('Receipt', rc.name), ('Issue ref', rc.ref), ('Status', rc.state == 'done' ? 'Received' : 'Pending'),
  ], [Section('', cols, rows, total: total, signatures: ['Received by'])], company: company);
}

Report printerTest(String company, int chars) => Report('PRINTER TEST', [('Width', '$chars chars')], [
      Section('TEST SHOP', const [Col('Product'), Col('Qty', right: true, width: 8)],
          const [RRow(['Croissant Butter', '20']), RRow(['كبة لحم Kibbeh', '5']), RRow(['BlueBerry Filling kg', '2.5'])],
          total: const ['TOTAL', '27.5'], cutAfter: true, signatures: const ['Driver'])
    ], company: company.isEmpty ? 'Company' : company);


// ------------------------------------------------------------------ expired (scrap) reports
const expiredTypes = {
  'exp_detail': 'Detail list - every expired line',
  'exp_total': 'Product total - by category',
  'exp_location': 'Location wise - one section per outlet / van',
};

String _money(double v) => NumberFormat('#,##0.00').format(v);

Report expiredReport(String kind, List<ScrapLine> ls, String per, String company, {bool cost = false, String locations = ''}) {
  final meta = [('Date', per), if (locations.isNotEmpty) ('Locations', locations), ('Lines', '${ls.length}')];
  final tq = _sum(ls.map((l) => l.qty)), tv = _sum(ls.map((l) => l.value));
  if (kind == 'exp_detail') {
    final s = [...ls]..sort((a, b) => a.date != b.date ? a.date.compareTo(b.date) : a.location.compareTo(b.location));
    final cols = [const Col('Date', width: 5), const Col('Location', width: 8), const Col('Product'), const Col('UoM', width: 4, a4Only: true),
      const Col('Qty', right: true, width: 6), if (cost) const Col('Value', right: true, width: 8, a4Only: true), const Col('Ref', width: 12, a4Only: true)];
    final rows = [
      for (final l in s)
        RRow([DateFormat('dd-MM').format(l.date), l.location, pname(l.product), l.uom, _q(l.qty), if (cost) _money(l.value), l.ref])
    ];
    return Report('EXPIRED / SCRAP - DETAIL', meta, [
      Section('', cols, rows, total: ['', '', 'TOTAL', '', _q(tq), if (cost) _money(tv), ''])
    ], company: company);
  }
  List<RRow> totalsRows(List<ScrapLine> part, List<String> Function(String name, String uom, double q, double v) cells) {
    final m = <int, (ScrapLine, double, double)>{};
    for (final l in part) {
      final o = m[l.productId];
      m[l.productId] = (l, (o?.$2 ?? 0) + l.qty, (o?.$3 ?? 0) + l.value);
    }
    final items = m.values.toList()
      ..sort((a, b) => a.$1.category != b.$1.category ? a.$1.category.compareTo(b.$1.category) : pname(a.$1.product).compareTo(pname(b.$1.product)));
    return _byCat(items, (e) => e.$1.category, (e) => RRow(cells(pname(e.$1.product), e.$1.uom, e.$2, e.$3)));
  }

  final cols = [const Col('Product'), const Col('UoM', width: 5), const Col('Qty', right: true, width: 8), if (cost) const Col('Value', right: true, width: 10)];
  List<String> cells(String n, String u, double q, double v) => [n, u, _q(q), if (cost) _money(v)];
  if (kind == 'exp_total') {
    return Report('EXPIRED / SCRAP - PRODUCT TOTAL', meta,
        [Section('All locations', cols, totalsRows(ls, cells), total: ['TOTAL', '', _q(tq), if (cost) _money(tv)])], company: company);
  }
  final byLoc = <String, List<ScrapLine>>{};
  for (final l in ls) {
    byLoc.putIfAbsent(l.location, () => []).add(l);
  }
  final keys = byLoc.keys.toList()..sort();
  return Report('EXPIRED / SCRAP - LOCATION WISE', meta, [
    for (var i = 0; i < keys.length; i++)
      Section('LOCATION: ${keys[i]}', cols, totalsRows(byLoc[keys[i]]!, cells),
          total: ['TOTAL', '', _q(_sum(byLoc[keys[i]]!.map((l) => l.qty))), if (cost) _money(_sum(byLoc[keys[i]]!.map((l) => l.value)))],
          pageBreak: i > 0, cutAfter: true)
  ], company: company);
}


/// Short column names for shops on a 4 inch roll (max 5 characters): "CB Quisais" -> "CB Qu",
/// "Manazir Store" -> "Manaz", "Town Store" -> "Town". Unique: a number is added when two clash.
Map<String, String> shortShopNames(List<String> names) {
  final out = <String, String>{};
  final set = shopShortNameMap(); // codes chosen in Settings win
  for (final n in names) {
    final fixed = set[n.trim().toLowerCase()] ?? set[n.trim().toLowerCase().replaceAll(RegExp(r'\s*store$'), '')];
    if (fixed != null && !out.containsValue(fixed)) {
      out[n] = fixed;
      continue;
    }
    final w = n.split(RegExp(r'\s+')).where((x) => x.isNotEmpty && x.toLowerCase() != 'store').toList();
    String s;
    if (w.isEmpty) {
      s = n.length > 5 ? n.substring(0, 5) : n;
    } else if (w.length == 1 || w.first.length >= 4) {
      s = w.first.length > 5 ? w.first.substring(0, 5) : w.first;
    } else {
      final rest = 5 - w.first.length - 1;
      s = '${w.first} ${w[1].length > rest ? w[1].substring(0, rest) : w[1]}';
    }
    var u = s;
    for (var i = 2; out.containsValue(u); i++) {
      u = '${s.length > 4 ? s.substring(0, 4) : s}$i';
    }
    out[n] = u;
  }
  return out;
}
