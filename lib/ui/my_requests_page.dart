// My requests: filters, request list with status, lines (requested / delivered / pending / short).
import 'package:flutter/material.dart';

import '../core/services.dart';
import '../core/util.dart';
import '../print/reports.dart' as rp;
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

class MyRequestsPage extends StatefulWidget {
  final AppState app;
  const MyRequestsPage(this.app, {super.key});
  @override
  State<MyRequestsPage> createState() => _MyRequestsPageState();
}

const _states = ['All', stDraft, stSent, stToDo, 'Partly delivered', 'Delivered', 'Closed short', 'Cancelled'];

class _MyRequestsPageState extends State<MyRequestsPage> {
  AppState get app => widget.app;
  Service get s => app.service!;
  int? shop;
  DateTime from = DateTime.now().subtract(const Duration(days: 14));
  DateTime to = DateTime.now().add(const Duration(days: 30));
  String state = 'All';
  List<Chain> items = [];
  int? sel;

  @override
  void initState() {
    super.initState();
    shop = app.isStore ? null : app.myOutlet;
    WidgetsBinding.instance.addPostFrameCallback((_) => refresh());
  }

  Future<void> refresh() async {
    final outs = shop != null ? [shop!] : [for (final o in s.outlets()) o['location_id'] as int];
    final r = await run(context, () => s.chains(outletIds: outs, from: from, to: to), title: 'Requests');
    if (r == null || !mounted) return;
    var list = state == 'All' ? r : r.where((c) => c.state == state).toList();
    list.sort((a, b) {
      final x = b.scheduledDate.compareTo(a.scheduledDate);
      return x != 0 ? x : b.id.compareTo(a.id);
    });
    setState(() {
      items = list;
      sel = null;
    });
  }

  Chain? get cur => sel != null && sel! < items.length ? items[sel!] : null;

  Future<void> _cancel() async {
    final c = cur;
    if (c == null || !await confirm(context, 'Cancel', 'Cancel request ${c.name}?')) return;
    await run(context, () => s.cancelRequest(c, store: app.isStore), title: 'Cancel');
    await refresh();
  }

  void _print() {
    final c = cur;
    if (c == null) return;
    final company = str(app.cfg['company_name']);
    printDialog(context, (fmt) => rp.build('req_shop', [rp.Src.c(c)], fmt, company: company), app.cfg.print);
  }

  Future<void> _shortage() async {
    final c = cur;
    if (c == null) return;
    final day = dateOnly(utcToLocal(c.scheduledDate) ?? DateTime.now());
    final data = await run(context, () => s.shortageData(day, day, outletIds: [c.outletId!]));
    if (data == null || !mounted) return;
    final mine = data.where((x) => x.id == c.id).toList();
    final company = str(app.cfg['company_name']);
    printDialog(context, (fmt) => rp.shortage(mine, fmtDt(c.scheduledDate, time: false), company, onlyIssues: false), app.cfg.print);
  }

  Widget _filters() => Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.end, children: [
        SizedBox(
          width: 200,
          child: DropdownButtonFormField<int?>(
            initialValue: shop,
            decoration: const InputDecoration(labelText: 'Shop'),
            items: [
              if (app.isStore) const DropdownMenuItem<int?>(value: null, child: Text('All shops')),
              for (final o in s.outlets())
                if (app.isStore || o['location_id'] == app.myOutlet)
                  DropdownMenuItem<int?>(value: o['location_id'] as int, child: Text(str(o['name']))),
            ],
            onChanged: app.isStore
                ? (v) {
                    shop = v;
                    refresh();
                  }
                : null,
          ),
        ),
        SizedBox(width: 160, child: DateField('Required from', from, (d) => setState(() => from = d))),
        SizedBox(width: 160, child: DateField('to', to, (d) => setState(() => to = d))),
        SizedBox(
          width: 220,
          child: DropdownButtonFormField<String>(
            initialValue: state,
            decoration: const InputDecoration(labelText: 'Status'),
            items: [for (final st in _states) DropdownMenuItem(value: st, child: Text(st))],
            onChanged: (v) {
              state = v ?? 'All';
              refresh();
            },
          ),
        ),
        FilledButton(onPressed: refresh, child: const Text('Refresh')),
      ]);

  Widget _list() => ListView.separated(
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (c, i) {
          final ch = items[i];
          final short = ch.lines.fold<double>(0.0, (a, l) => a + l.short);
          final deliv = ch.lines.fold<double>(0.0, (a, l) => a + l.issued);
          return Card(
            color: i == sel ? const Color(0xFFE3EEFF) : Colors.white,
            child: InkWell(
              onTap: () => setState(() => sel = i),
              onDoubleTap: () => app.openInRequest?.call(ch),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${ch.name}  ·  ${ch.outlet}', style: const TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 2),
                      Text('Required ${fmtDt(ch.scheduledDate, time: false)}'
                          '${ch.sentAt != null ? '  ·  sent ${fmtDt(ch.sentAt)}' : ''}'
                          '  ·  ${ch.lines.length} products'
                          '${ch.requestedBy.isNotEmpty ? '  ·  by ${ch.requestedBy}' : ''}'
                          '${ch.deliveries.isNotEmpty ? '  ·  delivered ${fmtQty(deliv)}' : ''}'
                          '${short > 0 ? '  ·  short ${fmtQty(short)}' : ''}',
                          style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
                    ]),
                  ),
                  if (ch.late) Padding(padding: const EdgeInsets.only(right: 6), child: statusChip('LATE', Brand.orange)),
                  statusChip(_label(ch), chainColor(ch.state)),
                ]),
              ),
            ),
          );
        },
      );

  Widget _details() {
    final c = cur;
    if (c == null) return const Center(child: Text('Select a request to see its lines', style: TextStyle(color: Brand.muted)));
    final trips = [for (var i = 0; i < c.deliveries.length; i++) 'trip ${i + 1}: ${fmtDt(c.deliveries[i].dateDone)}'].join('; ');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('${c.name}  -  ${c.outlet}  -  ${c.state}${trips.isNotEmpty ? '   ($trips)' : ''}', style: const TextStyle(fontWeight: FontWeight.bold)),
      noteBanner(c.note, who: 'Note'),
      const SizedBox(height: 6),
      Expanded(
        child: SimpleTable(const [
          TCol('Product', flex: 5), TCol('UoM', flex: 2), TCol('Req', flex: 2, right: true), TCol('Deliv', flex: 2, right: true),
          TCol('Pend', flex: 2, right: true), TCol('Short', flex: 2, right: true),
        ], [
          for (final l in c.lines)
            [pname(l.product), l.uom, fmtQty(l.requested), l.issued > 0 ? fmtQty(l.issued) : '-', l.pending > 0 ? fmtQty(l.pending) : '-', l.short > 0 ? fmtQty(l.short) : '-']
        ], colors: [for (final l in c.lines) l.short > 0 ? Brand.yellow : null]),
      ),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        // accepted requests open read-only: "View"; outlets can cancel only before the store accepts
        FilledButton(
            onPressed: () => app.openInRequest?.call(c),
            child: Text(c.state == stDraft || c.state == stSent ? 'Open / edit' : 'View')),
        if (app.isStore || c.state == stDraft || c.state == stSent) OutlinedButton(onPressed: _cancel, child: const Text('Cancel request')),
        OutlinedButton(onPressed: _print, child: const Text('Print')),
        OutlinedButton(onPressed: _shortage, child: const Text('Shortage report')),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (isWide(context)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _filters(),
        const SizedBox(height: 10),
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(flex: 5, child: _list()),
            const SizedBox(width: 12),
            Expanded(flex: 6, child: Panel(child: _details())),
          ]),
        ),
        const Text('Double-click a request to open it. Draft and Sent requests can still be changed until the store accepts them.',
            style: TextStyle(color: Brand.muted, fontSize: 12)),
      ]);
    }
    return Column(children: [
      ExpansionTile(title: const Text('Filters'), children: [_filters()]),
      Expanded(child: sel == null ? RefreshIndicator(onRefresh: refresh, child: _list()) : Column(children: [
        Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => setState(() => sel = null), icon: const Icon(Icons.arrow_back), label: const Text('All requests'))),
        Expanded(child: _details()),
      ])),
    ]);
  }

  /// Outlet-to-outlet: "Sent - waiting Town Store" / "from Town Store".
  String _label(Chain ch) {
    final sup = app.service!.supplierOf(ch.root);
    var st = ch.state;
    if (sup != null) {
      final n = app.service!.outletName(sup);
      st = st == stSent ? 'Sent - waiting $n' : '$st (from $n)';
    }
    return ch.deliveries.length > 1 ? '$st (${ch.deliveries.length} trips)' : st;
  }
}
