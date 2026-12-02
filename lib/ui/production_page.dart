// Production sheet: To Do requests by required date -> departments -> products, shop columns + total.
import 'package:flutter/material.dart';

import '../core/services.dart';
import '../core/util.dart';
import '../print/reports.dart' as rp;
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

class ProductionPage extends StatefulWidget {
  final AppState app;
  const ProductionPage(this.app, {super.key});
  @override
  State<ProductionPage> createState() => _ProductionPageState();
}

class _ProductionPageState extends State<ProductionPage> {
  AppState get app => widget.app;
  Service get s => app.service!;
  // From today: requests made directly in Odoo usually carry today's date (Odoo's default).
  DateTime from = DateTime.now();
  DateTime to = DateTime.now().add(const Duration(days: 1));
  late Set<int> shops = {for (final o in s.outlets()) o['location_id'] as int};
  late final Set<int> _known = {...shops};

  /// Shops added later (e.g. company settings loaded from Odoo after this screen opened) are ticked too.
  void _addNewShops() {
    if (!app.isStore) return;
    for (final o in s.outlets()) {
      final id = o['location_id'] as int;
      if (_known.add(id)) shops.add(id);
    }
  }
  bool inclIssued = false;
  List<Picking> data = [], pending = [];
  Set<String> depts = {}, chosen = {};

  Future<void> load() async {
    _addNewShops();
    final states = [...openStates, if (inclIssued) 'done', 'draft'];
    final r = await run(context, () => s.requests(outletIds: shops.toList(), from: from, to: to, states: states), title: 'Load');
    if (r == null || !mounted) return;
    setState(() {
      pending = r.where((p) => p.state == 'draft' && p.sent).toList();
      data = r.where((p) => p.state != 'draft' && !p.awaitingShop).toList();
      depts = {for (final p in data) for (final l in p.lines) l.department};
      chosen = {...depts};
    });
  }

  Future<void> acceptPending() async {
    if (!await confirm(context, 'Mark as To Do', 'Accept ${pending.length} request(s)? The shops can no longer edit them after this.')) return;
    await run(context, () => s.markTodo(pending.map((p) => p.id).toList()), title: 'Mark as To Do');
    await load();
  }

  void printIt() {
    if (data.isEmpty) {
      toast(context, 'Load data first.');
      return;
    }
    final company = str(app.cfg['company_name']);
    printDialog(context,
        (fmt) => rp.build('production', data.map(rp.Src.p).toList(), fmt, from: from, to: to, company: company, departments: chosen),
        app.cfg.print);
  }

  @override
  Widget build(BuildContext context) {
    final shopNames = {for (final p in data) p.outletId: p.outlet};
    final shopIds = shopNames.keys.toList()..sort((a, b) => shopNames[a]!.compareTo(shopNames[b]!));
    // department -> product -> by shop
    final tree = <String, Map<int, (Line, Map<int?, double>)>>{};
    for (final p in data) {
      for (final l in p.lines) {
        final d = tree.putIfAbsent(l.department, () => {});
        final e = d.putIfAbsent(l.productId, () => (l, <int?, double>{}));
        e.$2[p.outletId] = (e.$2[p.outletId] ?? 0) + l.requested;
      }
    }
    final deptKeys = tree.keys.toList()..sort();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('Requests marked To Do, by REQUIRED date. Print one sheet per department for production.',
          style: TextStyle(color: Brand.muted)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(width: 160, child: DateField('From', from, (d) => setState(() => from = d))),
        SizedBox(width: 160, child: DateField('To', to, (d) => setState(() => to = d))),
        FilterChip(label: const Text('Include already issued'), selected: inclIssued, onSelected: (v) => setState(() => inclIssued = v)),
        FilledButton(onPressed: load, child: const Text('Load')),
        OutlinedButton.icon(onPressed: printIt, icon: const Icon(Icons.print), label: const Text('Print production sheets')),
      ]),
      const SizedBox(height: 6),
      ShopChips(s.outlets(), shops, (v) => setState(() => shops = v)),
      if (pending.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            Expanded(
              child: Text('⚠ ${pending.length} sent request(s) not marked To Do yet - NOT included: ${pending.map((p) => p.outlet).toSet().join(', ')}',
                  style: const TextStyle(color: Brand.red, fontWeight: FontWeight.bold)),
            ),
            FilledButton(onPressed: acceptPending, child: const Text('Mark them all as To Do')),
          ]),
        ),
      const SizedBox(height: 6),
      if (depts.isNotEmpty)
        Wrap(spacing: 6, children: [
          const Text('Print departments: '),
          for (final d in deptKeys)
            FilterChip(
                label: Text(d),
                selected: chosen.contains(d),
                onSelected: (v) => setState(() => v ? chosen.add(d) : chosen.remove(d))),
        ]),
      const SizedBox(height: 6),
      Expanded(
        child: Panel(
          padding: EdgeInsets.zero,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SingleChildScrollView(
              child: DataTable(
                headingRowColor: const WidgetStatePropertyAll(Color(0xFFF3F5F9)),
                columns: [
                  const DataColumn(label: Text('Department / Product')),
                  const DataColumn(label: Text('UoM')),
                  for (final sid in shopIds) DataColumn(label: Text(shopNames[sid]!), numeric: true),
                  const DataColumn(label: Text('TOTAL'), numeric: true),
                ],
                rows: [
                  for (final d in deptKeys) ...[
                    DataRow(color: const WidgetStatePropertyAll(Color(0xFFEFF3FA)), cells: [
                      DataCell(Text(d, style: const TextStyle(fontWeight: FontWeight.bold))),
                      const DataCell(Text('')),
                      for (final _ in shopIds) const DataCell(Text('')),
                      const DataCell(Text('')),
                    ]),
                    for (final e in tree[d]!.values)
                      DataRow(cells: [
                        DataCell(Text(e.$1.name)),
                        DataCell(Text(e.$1.uom)),
                        for (final sid in shopIds) DataCell(Text((e.$2[sid] ?? 0) > 0 ? fmtQty(e.$2[sid]) : '-')),
                        DataCell(Text(fmtQty(e.$2.values.fold<double>(0.0, (a, b) => a + b)), style: const TextStyle(fontWeight: FontWeight.bold))),
                      ]),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}
