// Reports: production, requests total / shop-wise / matrix, issue, driver dispatch per run, shortage.
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';

import '../core/services.dart';
import '../core/util.dart';
import '../print/render.dart';
import '../print/reports.dart' as rp;
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

class ReportsPage extends StatefulWidget {
  final AppState app;
  const ReportsPage(this.app, {super.key});
  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  AppState get app => widget.app;
  Service get s => app.service!;
  String kind = 'req_shop';
  DateTime from = DateTime.now(), to = DateTime.now();
  bool _datesSet = false; // until someone picks dates, a report means today (PCs stay on for days)
  late Set<int> shops = app.isStore ? {for (final o in s.outlets()) o['location_id'] as int} : {app.myOutlet!};
  late final Set<int> _known = {...shops};

  /// Shops added later (e.g. company settings loaded from Odoo after this screen opened) are ticked too.
  void _addNewShops() {
    if (!app.isStore) return;
    for (final o in s.outlets()) {
      final id = o['location_id'] as int;
      if (_known.add(id)) shops.add(id);
    }
  }
  int? vRun;
  bool onlyShort = true;
  final driver = TextEditingController(), vehicle = TextEditingController();
  /// optional: only these order (request) numbers, comma separated; empty = all
  final orderNo = TextEditingController();
  List<rp.Src> data = [];
  List<Chain> chains = [];
  rp.Report? shown;

  String get hint => switch (kind) {
        'dispatch' => 'Dates = issue date. One slip / page per shop for the chosen vehicle run.',
        'production' => 'Dates = required date. Only what is still to deliver (accepted requests and balances).',
        'picking' => 'Dates = required date. Accepted requests only. One page per shop; Picked and Tick are left blank to fill in.',
        'shortage' => 'Dates = required date. Requested vs delivered (all trips) vs received by the shop.',
        _ => 'Dates = required date. One line per request; delivered = all trips together.',
      };

  Future<void> _load() async {
    _addNewShops();
    if (!_datesSet) setState(() => from = to = DateTime.now());
    final outs = shops.toList();
    switch (kind) {
      case 'dispatch':
        data = [for (final p in await s.dispatchData(from, to, outletIds: outs, run: vRun)) rp.Src.p(p, from: _from(s.supplierOf(p)))];
      case 'production':
      case 'picking':
        data = s.forProduction(await s.requests(outletIds: outs, from: from, to: to, states: openStates)).map(rp.Src.p).toList();
      case 'shortage':
        chains = await s.shortageData(from, to, outletIds: outs);
      default:
        data = (await s.chains(outletIds: outs, from: from, to: to, includeCancelled: false))
            .where((c) => c.state != stDraft)
            .map((c) => rp.Src.c(c, from: _from(s.supplierOf(c.root))))
            .toList();
    }
    // optional order-number filter
    final t = rp.orderTokens(orderNo.text);
    if (t.isNotEmpty) {
      data = data.where((p) => rp.orderMatches(t, [p.name, p.rootName])).toList();
      chains = chains.where((c) => rp.orderMatches(t, [c.name])).toList();
    }
  }

  String _from(int? sup) => sup == null ? '' : s.outletName(sup);

  /// Pick order numbers from the requests found for the chosen dates and shops.
  Future<void> _chooseOrders() async {
    final keep = orderNo.text;
    orderNo.clear();
    final ok = await run(context, () async {
      await _load();
      return true;
    }, title: 'Orders');
    orderNo.text = keep;
    if (ok == null || !mounted) return;
    final names = <String, String>{}; // order -> shop
    for (final p in data) {
      names[p.rootName.isNotEmpty ? p.rootName : p.name] = p.outlet;
    }
    for (final c in chains) {
      names[c.name] = c.outlet;
    }
    final list = names.keys.toList()..sort();
    if (list.isEmpty) {
      toast(context, 'No orders for these dates and shops.');
      return;
    }
    final chosen = {...rp.orderTokens(orderNo.text)};
    final picked = await showDialog<Set<String>>(
        context: context,
        builder: (c) => StatefulBuilder(
            builder: (c, set) => AlertDialog(
                  title: const Text('Choose orders'),
                  content: SizedBox(
                    width: 420,
                    height: 420,
                    child: ListView(children: [
                      for (final n in list)
                        CheckboxListTile(
                            dense: true,
                            value: chosen.contains(n.toLowerCase()),
                            title: Text(n),
                            subtitle: Text(names[n] ?? ''),
                            onChanged: (v) => set(() => v == true ? chosen.add(n.toLowerCase()) : chosen.remove(n.toLowerCase()))),
                    ]),
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, <String>{}), child: const Text('All orders')),
                    FilledButton(onPressed: () => Navigator.pop(c, chosen), child: const Text('OK')),
                  ],
                )));
    if (picked == null) return;
    setState(() {
      orderNo.text = [for (final n in list) if (picked.contains(n.toLowerCase())) n].join(', ');
      shown = null;
    });
  }

  rp.Report _build(String fmt) {
    final company = str(app.cfg['company_name']);
    final per = rp.period(from, to);
    if (kind == 'dispatch') return rp.dispatch(data, per, company, driver: driver.text, vehicle: vehicle.text, run: vRun);
    if (kind == 'shortage') return rp.shortage(chains, per, company, onlyIssues: onlyShort);
    return rp.build(kind, data, fmt, from: from, to: to, company: company);
  }

  Future<void> show() async {
    final ok = await run(context, () async {
      await _load();
      return true;
    }, title: 'Report');
    if (ok != null && mounted) setState(() => shown = _build('a4'));
  }

  Future<void> printIt() async {
    final ok = await run(context, () async {
      await _load();
      return true;
    }, title: 'Report');
    if (ok != null && mounted) printDialog(context, _build, app.cfg.print);
  }

  @override
  Widget build(BuildContext context) {
    final runs = (app.cfg['vehicle_runs'] as num?)?.toInt() ?? 3;
    final kinds = app.isStore ? rp.reportTypes : {
      for (final e in rp.reportTypes.entries)
        if (['req_shop', 'iss_shop', 'shortage'].contains(e.key)) e.key: e.value
    };
    return topAndBody(context, [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(
          width: 420,
          child: DropdownButtonFormField<String>(
            initialValue: kinds.containsKey(kind) ? kind : kinds.keys.first,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Report'),
            items: [for (final e in kinds.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
            onChanged: (v) => setState(() {
              kind = v ?? kind;
              shown = null;
            }),
          ),
        ),
        SizedBox(width: 160, child: DateField('From', from, (d) => setState(() {
              from = d;
              _datesSet = true;
            }))),
        SizedBox(width: 160, child: DateField('To', to, (d) => setState(() {
              to = d;
              _datesSet = true;
            }))),
        if (kind == 'dispatch') ...[
          SizedBox(
            width: 150,
            child: DropdownButtonFormField<int?>(
              initialValue: vRun,
              decoration: const InputDecoration(labelText: 'Vehicle run'),
              items: [const DropdownMenuItem<int?>(value: null, child: Text('All runs')), for (var i = 1; i <= runs; i++) DropdownMenuItem<int?>(value: i, child: Text('Run $i'))],
              onChanged: (v) => setState(() => vRun = v),
            ),
          ),
          SizedBox(width: 160, child: TextField(controller: driver, decoration: const InputDecoration(labelText: 'Driver'))),
          SizedBox(width: 160, child: TextField(controller: vehicle, decoration: const InputDecoration(labelText: 'Vehicle'))),
        ],
        SizedBox(
          width: 260,
          child: TextField(
            controller: orderNo,
            decoration: InputDecoration(
                labelText: 'Order no. (optional)',
                hintText: 'all orders',
                suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (orderNo.text.isNotEmpty)
                    IconButton(
                        tooltip: 'All orders',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() {
                              orderNo.clear();
                              shown = null;
                            })),
                  IconButton(tooltip: 'Choose from list', icon: const Icon(Icons.list_alt), onPressed: _chooseOrders),
                ])),
            onChanged: (_) => setState(() => shown = null),
          ),
        ),
        if (kind == 'shortage')
          FilterChip(label: const Text('Only lines with shortage / pending'), selected: onlyShort, onSelected: (v) => setState(() => onlyShort = v)),
        FilledButton(onPressed: show, child: const Text('Show')),
        OutlinedButton.icon(onPressed: printIt, icon: const Icon(Icons.print), label: const Text('Print…')),
      ]),
      const SizedBox(height: 6),
      if (app.isStore) ShopChips(s.outlets(), shops, (v) => setState(() => shops = v)),
      Text('$hint Products are grouped by category.${orderNo.text.trim().isNotEmpty ? ' Only order(s): ${orderNo.text.trim()} (within these dates).' : ''}',
          style: const TextStyle(color: Brand.muted)),
      const SizedBox(height: 6),
    ],
        shown == null
            ? const Center(child: Text('Choose a report and press Show', style: TextStyle(color: Brand.muted)))
            : PdfPreview(
                key: ValueKey(shown!.printedAt + kind),
                build: (_) => pdfA4(shown!),
                canChangePageFormat: false,
                canChangeOrientation: false,
                canDebug: false,
                allowSharing: true,
                allowPrinting: true,
                pdfFileName: '${shown!.title}.pdf',
              ),
    );
  }
}
