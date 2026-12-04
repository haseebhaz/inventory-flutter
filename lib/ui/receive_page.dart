// Outlet receiving: deliveries (one per trip) -> check -> Confirm received.
import 'package:flutter/material.dart';

import '../core/services.dart';
import '../core/util.dart';
import '../print/reports.dart' as rp;
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

class ReceivePage extends StatefulWidget {
  final AppState app;
  const ReceivePage(this.app, {super.key});
  @override
  State<ReceivePage> createState() => _ReceivePageState();
}

class _ReceivePageState extends State<ReceivePage> {
  AppState get app => widget.app;
  Service get s => app.service!;
  int? shop;
  bool showDone = false;
  List<Picking> items = [];
  int? sel;

  @override
  void initState() {
    super.initState();
    shop = app.isStore ? (s.outlets().isNotEmpty ? s.outlets().first['location_id'] as int : null) : app.myOutlet;
    WidgetsBinding.instance.addPostFrameCallback((_) => load());
  }

  Future<void> load() async {
    if (shop == null) return;
    final r = await run(context,
        () => s.receipts(
            outletIds: [shop!],
            states: showDone ? null : ['confirmed', 'waiting', 'assigned'],
            from: showDone ? DateTime.now().subtract(const Duration(days: 14)) : null),
        title: 'Receipts');
    if (r == null || !mounted) return;
    setState(() {
      items = r.take(50).toList();
      sel = null;
    });
  }

  Picking? get cur => sel != null && sel! < items.length ? items[sel!] : null;

  Future<void> accept() async {
    final p = cur;
    if (p == null || p.state == 'done') return;
    if (!await confirm(context, 'Confirm received',
        'Confirm you received all ${p.lines.length} items of ${p.name} in the quantities shown?\n\n'
        'If something is missing, do NOT confirm: call the store first.', yes: 'Confirm received')) {
      return;
    }
    final ok = await run(context, () async {
      await s.acceptReceipt(p.id);
      return true;
    }, title: 'Confirm received');
    if (ok == true && mounted) toast(context, '${p.name} received into ${p.outlet}.');
    await load();
  }

  Widget _list() => ListView.separated(
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (c, i) {
          final p = items[i];
          return Card(
            color: i == sel ? const Color(0xFFE3EEFF) : (p.state != 'done' ? Brand.yellow : Colors.white),
            child: ListTile(
              title: Text('${p.name}  ·  from ${p.ref}', style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text('${p.outlet}  ·  issued ${fmtDt(p.issuedAt ?? (p.dateDone.isNotEmpty ? p.dateDone : p.scheduledDate))}${p.run != null ? '  ·  run ${p.run}' : ''}  ·  ${p.lines.length} items'),
              trailing: statusChip(rcvStateLabel[p.state] ?? p.state, p.state == 'done' ? Brand.green : Brand.orange),
              onTap: () => setState(() => sel = i),
            ),
          );
        },
      );

  Widget _details() {
    final p = cur;
    if (p == null) return Center(child: Text('${items.where((x) => x.state != 'done').length} delivery(ies) waiting for Confirm received',
        style: const TextStyle(color: Brand.muted)));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('${p.name} from store (${p.ref}) - ${rcvStateLabel[p.state]}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
      const SizedBox(height: 6),
      Expanded(
          child: SimpleTable(const [TCol('Product', flex: 6), TCol('UoM', flex: 2), TCol('Issued qty', flex: 2, right: true)],
              [for (final l in p.lines) [pname(l.product), l.uom, fmtQty(l.requested)]])),
      const SizedBox(height: 6),
      Row(children: [
        OutlinedButton.icon(
            onPressed: () => viewReport(context, (fmt) => rp.receiptNote(p, str(app.cfg['company_name']))),
            icon: const Icon(Icons.visibility),
            label: const Text('View')),
        const SizedBox(width: 6),
        OutlinedButton.icon(
            onPressed: () => printDialog(context, (fmt) => rp.receiptNote(p, str(app.cfg['company_name'])), app.cfg.print),
            icon: const Icon(Icons.print),
            label: const Text('Print')),
        const Spacer(),
        FilledButton.icon(onPressed: p.state == 'done' ? null : accept, icon: const Icon(Icons.check), label: const Text('Confirm received')),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final top = Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      SizedBox(
        width: 220,
        child: DropdownButtonFormField<int>(
          initialValue: shop,
          decoration: const InputDecoration(labelText: 'Shop'),
          items: [
            for (final o in s.outlets())
              if (app.isStore || o['location_id'] == app.myOutlet) DropdownMenuItem(value: o['location_id'] as int, child: Text(str(o['name']))),
          ],
          onChanged: app.isStore
              ? (v) {
                  shop = v;
                  load();
                }
              : null,
        ),
      ),
      FilterChip(
          label: const Text('Show received (last 50)'),
          selected: showDone,
          onSelected: (v) {
            showDone = v;
            load();
          }),
      FilledButton(onPressed: load, child: const Text('Refresh')),
    ]);
    if (isWide(context)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        top,
        const SizedBox(height: 10),
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(flex: 5, child: _list()),
            const SizedBox(width: 12),
            Expanded(flex: 6, child: Panel(child: _details())),
          ]),
        ),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      top,
      const SizedBox(height: 8),
      Expanded(
          child: sel == null
              ? _list()
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(onPressed: () => setState(() => sel = null), icon: const Icon(Icons.arrow_back), label: const Text('Deliveries'))),
                  Expanded(child: _details()),
                ])),
    ]);
  }
}
