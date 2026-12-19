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
  /// outlets: false = deliveries coming in, true = what this shop sent to other shops (view only)
  bool sentMode = false;
  List<Picking> items = [];

  /// Only the receiving shop's own device may confirm.
  bool canConfirm(Picking p) => !sentMode && !app.isStore && p.state != 'done' && p.outletId == app.myOutlet;
  int? sel;

  @override
  void initState() {
    super.initState();
    shop = app.isStore ? (s.outlets().isNotEmpty ? s.outlets().first['location_id'] as int : null) : app.myOutlet;
    WidgetsBinding.instance.addPostFrameCallback((_) => load());
  }

  Future<void> load() async {
    if (shop == null) return;
    final r = await run(
        context,
        () => sentMode
            ? s.sentToShops(shop!, showDone: showDone)
            : s.receipts(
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
    if (p == null || !canConfirm(p)) return;
    if (!await confirm(context, 'Confirm received',
        'Confirm you received all ${p.lines.length} items of ${p.name} in the quantities shown?\n\n'
        'If something is missing, do NOT confirm: call the store first.', yes: 'Confirm received')) {
      return;
    }
    final ok = await run(context, () async {
      await s.acceptReceipt(p.id, forOutlet: app.myOutlet);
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
              title: Text(sentMode ? '${p.name}  →  ${p.outlet}' : '${p.name}  ·  from ${s.sourceOf(p)}',
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text('${sentMode ? 'sent' : p.outlet}  ·  ${sentMode ? '' : 'issued '} ${fmtDt(p.issuedAt ?? (p.dateDone.isNotEmpty ? p.dateDone : p.scheduledDate))}${p.run != null ? '  ·  run ${p.run}' : ''}  ·  ${p.lines.length} items'),
              trailing: statusChip(
                  p.state == 'done'
                      ? (rcvStateLabel[p.state] ?? p.state)
                      : (sentMode || app.isStore)
                          ? 'Waiting for ${sentMode ? p.outlet : 'shop'}'
                          : (rcvStateLabel[p.state] ?? p.state),
                  p.state == 'done' ? Brand.green : Brand.orange),
              onTap: () => setState(() => sel = i),
            ),
          );
        },
      );

  Widget _details() {
    final p = cur;
    if (p == null) {
      final n = items.where((x) => x.state != 'done').length;
      return Center(
          child: Text(
              sentMode
                  ? '$n delivery(ies) sent to other shops, waiting for them to confirm'
                  : app.isStore
                      ? '$n delivery(ies) waiting for the shop to confirm.\nView only: each shop confirms its own deliveries.'
                      : '$n delivery(ies) waiting for Confirm received',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Brand.muted)));
    }
    // requested vs issued: rows where less was sent are orange
    bool isShort(Line l) => l.asked > l.requested + 1e-9;
    final shortLines = p.lines.where(isShort).toList();
    final shortTotal = shortLines.fold<double>(0, (a, l) => a + l.asked - l.requested);
    final units = {for (final l in shortLines) l.uom};
    // category headings (null entries) before each group, like Issue and Request
    final grouped = <Line?>[];
    final heads = <int, String>{};
    String? lastCat;
    for (final l in rp.byDepartment(p.lines)) {
      final cat = l.department.trim().isEmpty ? 'No category' : l.department.trim();
      if (cat != lastCat) {
        heads[grouped.length] = '▸ ${cat.toUpperCase()}';
        grouped.add(null);
        lastCat = cat;
      }
      grouped.add(l);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(sentMode ? '${p.name} to ${p.outlet} - ${p.state == 'done' ? 'received' : 'waiting for ${p.outlet}'}'
          : '${p.name} from ${s.sourceOf(p)} - ${rcvStateLabel[p.state]}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
      const SizedBox(height: 6),
      if (shortLines.isNotEmpty)
        Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(color: const Color(0xFFFFF1D6), borderRadius: BorderRadius.circular(8)),
          child: Text(
              '⚠ ${shortLines.length} product(s) short'
              '${units.length == 1 ? ': ${fmtQty(shortTotal)} ${units.first} less than requested' : ''}',
              style: const TextStyle(color: Color(0xFF8A5300), fontWeight: FontWeight.w600)),
        ),
      Expanded(
          child: SimpleTable(
              const [TCol('Product', flex: 6), TCol('UoM', flex: 2), TCol('Requested', flex: 3, right: true), TCol('Issued', flex: 3, right: true)],
              [
                for (var i = 0; i < grouped.length; i++)
                  if (grouped[i] == null)
                    [heads[i] ?? '']
                  else
                    [
                      '${pname(grouped[i]!.product)}${closedOf(p.origin).contains(grouped[i]!.productId) && isShort(grouped[i]!) ? '  · closed short' : ''}',
                      grouped[i]!.uom,
                      grouped[i]!.asked > 0 ? fmtQty(grouped[i]!.asked) : '-',
                      fmtQty(grouped[i]!.requested)
                    ]
              ],
              colors: [for (final l in grouped) l == null ? const Color(0xFFE8ECF4) : (isShort(l) ? const Color(0xFFFFF1D6) : null)])),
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
        if (canConfirm(p))
          FilledButton.icon(onPressed: accept, icon: const Icon(Icons.check), label: const Text('Confirm received')),
      ]),
      if (!canConfirm(p) && p.state != 'done')
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
              '🔒 ${sentMode ? 'Only ${p.outlet} can confirm this delivery.' : app.isStore ? 'View only: ${p.outlet} confirms this delivery.' : 'Only ${p.outlet} can confirm this delivery.'}',
              style: const TextStyle(color: Brand.muted)),
        ),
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
      if (!app.isStore && s.direct)
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('To receive'), icon: Icon(Icons.move_to_inbox)),
            ButtonSegment(value: true, label: Text('Sent to other shops'), icon: Icon(Icons.outbox)),
          ],
          selected: {sentMode},
          onSelectionChanged: (v) {
            sentMode = v.first;
            load();
          },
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
