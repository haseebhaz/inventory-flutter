// Expired: reports of expired / scrapped stock. The scrap itself is entered by another app
// (transfers from an outlet / van / store into the scrap location); this page only reports it.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/services.dart';
import '../core/util.dart';
import '../print/reports.dart' as rp;
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

class ExpiredPage extends StatefulWidget {
  final AppState app;
  const ExpiredPage(this.app, {super.key});
  @override
  State<ExpiredPage> createState() => _ExpiredPageState();
}

class _ExpiredPageState extends State<ExpiredPage> {
  AppState get app => widget.app;
  Service get s => app.service!;
  String kind = 'exp_total';
  DateTime from = DateTime.now().subtract(const Duration(days: 30)), to = DateTime.now();
  bool cost = false;
  late List<(int, String)> sources = app.isStore ? s.scrapSources() : [(app.myOutlet!, s.outletName(app.myOutlet))];
  late Set<int> locs = {for (final x in sources) x.$1};
  /// optional product filter (product ids); empty = all products
  final Set<int> prods = {};
  List<ScrapLine> all = [];
  bool loaded = false;

  List<ScrapLine> get lines => [for (final l in all) if (locs.contains(l.locationId) && (prods.isEmpty || prods.contains(l.productId))) l];

  Future<void> load() async {
    final r = await run(context, () => s.scrapData(from, to, [for (final x in sources) x.$1]), title: 'Expired');
    if (r != null && mounted) {
      setState(() {
        all = r;
        loaded = true;
        prods.removeWhere((id) => !all.any((l) => l.productId == id));
      });
    }
  }

  rp.Report _build(String fmt) {
    final chosen = [for (final x in sources) if (locs.contains(x.$1)) x.$2];
    return rp.expiredReport(kind, lines, rp.period(from, to), str(app.cfg['company_name']),
        cost: cost, locations: chosen.length == sources.length ? 'All' : chosen.join(', '));
  }

  Future<void> _chooseProducts() async {
    final m = <int, String>{};
    for (final l in all) {
      m[l.productId] = pname(l.product);
    }
    final list = m.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
    if (list.isEmpty) {
      toast(context, 'Press Show first - the list has the products expired in these dates.');
      return;
    }
    final pick = {...prods};
    final q = TextEditingController();
    final r = await showDialog<Set<int>>(
        context: context,
        builder: (c) => StatefulBuilder(
            builder: (c, set) => AlertDialog(
                  title: const Text('Products'),
                  content: SizedBox(
                    width: 440,
                    height: 460,
                    child: Column(children: [
                      TextField(controller: q, decoration: const InputDecoration(hintText: 'Search', prefixIcon: Icon(Icons.search)), onChanged: (_) => set(() {})),
                      Expanded(
                        child: ListView(children: [
                          for (final e in list)
                            if (q.text.isEmpty || e.value.toLowerCase().contains(q.text.toLowerCase()))
                              CheckboxListTile(
                                  dense: true,
                                  value: pick.contains(e.key),
                                  title: Text(e.value),
                                  onChanged: (v) => set(() => v == true ? pick.add(e.key) : pick.remove(e.key))),
                        ]),
                      ),
                    ]),
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, <int>{}), child: const Text('All products')),
                    FilledButton(onPressed: () => Navigator.pop(c, pick), child: const Text('OK')),
                  ],
                )));
    if (r != null) {
      setState(() => prods
        ..clear()
        ..addAll(r));
    }
  }

  @override
  Widget build(BuildContext context) {
    final noScrap = s.scrapLocationIds.isEmpty;
    final ls = lines;
    final filters = Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      SizedBox(
        width: 300,
        child: DropdownButtonFormField<String>(
          initialValue: kind,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Report'),
          items: [for (final e in rp.expiredTypes.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
          onChanged: (v) => setState(() => kind = v ?? kind),
        ),
      ),
      SizedBox(width: 150, child: DateField('From', from, (d) => setState(() => from = d))),
      SizedBox(width: 150, child: DateField('To', to, (d) => setState(() => to = d))),
      PillChip(prods.isEmpty ? 'All products' : '${prods.length} product${prods.length == 1 ? '' : 's'}',
          icon: Icons.inventory_2_outlined, dropdown: true, selected: prods.isNotEmpty, onTap: _chooseProducts),
      FilterChip(label: const Text('Show cost value'), selected: cost, onSelected: (v) => setState(() => cost = v)),
      FilledButton(onPressed: noScrap ? null : load, child: const Text('Show')),
      FilledButton.icon(
          style: ctaStyle(),
          onPressed: !loaded ? null : () => printDialog(context, _build, app.cfg.print),
          icon: const Icon(Icons.print),
          label: const Text('Print…')),
    ]);
    final locChips = sources.length < 2
        ? const SizedBox.shrink()
        : Wrap(spacing: 6, runSpacing: 6, children: [
            PillChip('All locations',
                selected: locs.length == sources.length,
                onTap: () => setState(() => locs = locs.length == sources.length ? {} : {for (final x in sources) x.$1})),
            for (final x in sources)
              PillChip(x.$2, selected: locs.contains(x.$1), onTap: () => setState(() => locs.contains(x.$1) ? locs.remove(x.$1) : locs.add(x.$1))),
          ]);
    Widget body;
    if (noScrap) {
      body = const Center(
          child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('The scrap location is not set yet.\nAn admin sets it in Settings > Odoo & workflow > Expired report (scrap).',
                  textAlign: TextAlign.center, style: TextStyle(color: Brand.muted))));
    } else if (!loaded) {
      body = const Center(child: Text('Choose dates and press Show', style: TextStyle(color: Brand.muted)));
    } else if (ls.isEmpty) {
      body = const Center(child: Text('No expired / scrapped stock for this filter.', style: TextStyle(color: Brand.muted)));
    } else {
      final r = _build('a4');
      body = ListView(padding: const EdgeInsets.only(bottom: 16), children: [
        _summary(ls),
        const SizedBox(height: 8),
        _PieCard(ls, byValue: cost),
        const SizedBox(height: 8),
        ReportView(r),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        color: Colors.white,
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          filters,
          const SizedBox(height: 8),
          locChips,
          const SizedBox(height: 4),
          const Text('Expired stock = done transfers from these locations into the scrap location (entered by the expiry app).',
              style: subStyle),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(child: body),
    ]);
  }

  Widget _summary(List<ScrapLine> ls) {
    Widget tile(String label, String value) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: subStyle),
              const SizedBox(height: 2),
              Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, fontFeatures: tabular)),
            ]),
          ),
        );
    final pcount = ls.map((l) => l.productId).toSet().length;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        tile('Expired lines', '${ls.length}'),
        const SizedBox(width: 8),
        tile('Products', '$pcount'),
        const SizedBox(width: 8),
        cost
            ? tile('Cost value', fmtQty(double.parse(ls.fold<double>(0.0, (a, l) => a + l.value).toStringAsFixed(2))))
            : tile('Total qty', fmtQty(ls.fold<double>(0.0, (a, l) => a + l.qty))),
      ]),
    );
  }
}

/// Product-wise pie chart: top 8 products + "Others", by qty (or by cost value).
class _PieCard extends StatelessWidget {
  final List<ScrapLine> ls;
  final bool byValue;
  const _PieCard(this.ls, {required this.byValue});

  static const colors = [
    Color(0xFF1E5BD8), Color(0xFFE11D3F), Color(0xFF1D9E75), Color(0xFFEF9F27),
    Color(0xFF7F77DD), Color(0xFFD4537E), Color(0xFF378ADD), Color(0xFF639922), Color(0xFF888780),
  ];

  @override
  Widget build(BuildContext context) {
    final m = <int, (String, double)>{};
    for (final l in ls) {
      final o = m[l.productId];
      m[l.productId] = (pname(l.product), (o?.$2 ?? 0) + (byValue ? l.value : l.qty));
    }
    final all = m.values.where((e) => e.$2 > 0).toList()..sort((a, b) => b.$2.compareTo(a.$2));
    final top = all.take(8).toList();
    final rest = all.skip(8).fold<double>(0.0, (a, e) => a + e.$2);
    if (rest > 0) top.add(('Others (${all.length - 8})', rest));
    final total = top.fold<double>(0.0, (a, e) => a + e.$2);
    if (total <= 0) return const SizedBox.shrink();
    final legend = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(byValue ? 'By cost value' : 'By quantity', style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      for (var i = 0; i < top.length; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: colors[i % colors.length], borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 6),
            Expanded(child: Text(top[i].$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
            Text('${fmtQty(double.parse(top[i].$2.toStringAsFixed(2)))}  ${(top[i].$2 / total * 100).toStringAsFixed(0)}%',
                style: const TextStyle(fontSize: 13, fontFeatures: tabular)),
          ]),
        ),
    ]);
    final pie = SizedBox(width: 170, height: 170, child: CustomPaint(painter: _PiePainter([for (final e in top) e.$2], colors)));
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.border)),
      child: LayoutBuilder(
          builder: (c, k) => k.maxWidth > 560
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [pie, const SizedBox(width: 20), Expanded(child: legend)])
              : Column(children: [pie, const SizedBox(height: 10), legend])),
    );
  }
}

class _PiePainter extends CustomPainter {
  final List<double> v;
  final List<Color> colors;
  _PiePainter(this.v, this.colors);
  @override
  void paint(Canvas canvas, Size size) {
    final total = v.fold<double>(0.0, (a, b) => a + b);
    final rect = Offset.zero & size;
    var start = -math.pi / 2;
    for (var i = 0; i < v.length; i++) {
      final sweep = v[i] / total * 2 * math.pi;
      canvas.drawArc(rect, start, sweep, true, Paint()..color = colors[i % colors.length]);
      // thin white gap between slices
      canvas.drawArc(rect, start, sweep, true, Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5);
      start += sweep;
    }
    // donut hole
    canvas.drawCircle(rect.center, size.width * 0.28, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _PiePainter o) => o.v != v;
}

/// A report shown as a table on screen (same content as the print).
class ReportView extends StatelessWidget {
  final rp.Report r;
  const ReportView(this.r, {super.key});
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final s in r.sections)
          Container(
            margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                child: Text(s.heading.isEmpty ? r.title : s.heading, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
              ),
              _table(s),
            ]),
          ),
      ]);

  Widget _table(rp.Section s) => LayoutBuilder(builder: (c, k) => _tableW(s, k.maxWidth < 600));

  Widget _tableW(rp.Section s, bool narrow) {
    // phones: the A4-only columns (UoM, value, reference...) are left out, like on the 80mm print
    final idx = [for (var i = 0; i < s.columns.length; i++) if (!s.columns[i].hidden && !(narrow && s.columns[i].a4Only)) i];
    TextStyle st({bool bold = false}) => TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.bold : FontWeight.normal, fontFeatures: tabular);
    Widget cell(String t, int col, {bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Text(t, textAlign: s.columns[col].right ? TextAlign.right : TextAlign.left, style: st(bold: bold)),
        );
    final prodCol = s.columns.indexWhere((c) => c.label == 'Product');
    return Table(
      columnWidths: {for (var j = 0; j < idx.length; j++) j: idx[j] == prodCol ? const FlexColumnWidth() : const IntrinsicColumnWidth()},
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        TableRow(
            decoration: const BoxDecoration(color: Brand.bg),
            children: [for (final i in idx) cell(s.columns[i].label, i, bold: true)]),
        for (final row in s.rows)
          if (row.head)
            TableRow(
                decoration: const BoxDecoration(color: Brand.blueTint),
                children: [for (var j = 0; j < idx.length; j++) j == 0 ? cell(row.cells.first, idx[j], bold: true) : const SizedBox.shrink()])
          else
            TableRow(
                decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Brand.border))),
                children: [for (final i in idx) cell(i < row.cells.length ? row.cells[i] : '', i)]),
        if (s.total != null)
          TableRow(children: [for (final i in idx) cell(i < s.total!.length ? s.total![i] : '', i, bold: true)]),
      ],
    );
  }
}
