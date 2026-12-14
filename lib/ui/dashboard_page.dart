// Dashboard: the requests / transfers work waiting for this user.
// Main store: what to accept, issue, what is late or on the way, shop by shop for a required date.
// Outlet: its own pending request, deliveries to receive, outlets asking it, shortages, cut-off.
import 'package:flutter/material.dart';

import '../core/services.dart';
import '../core/util.dart';
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

class DashboardPage extends StatefulWidget {
  final AppState app;
  const DashboardPage(this.app, {super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  AppState get app => widget.app;
  Service get s => app.service!;
  late DateTime day = cutoffInfo(app.cfg).$1; // the required date being prepared now
  bool loading = false;
  String? error;
  // store
  List<Chain> chs = [], week = [], urgent = [];
  // outlet
  List<Chain> mine = [];
  int asking = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => load());
  }

  DateTime _d(String s) {
    final d = utcToLocal(s) ?? DateTime.now();
    return DateTime(d.year, d.month, d.day);
  }

  Future<void> load() async {
    if (loading) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (app.isStore) {
        final outs = [for (final o in s.outlets()) o['location_id'] as int];
        final r = await Future.wait([
          s.chains(outletIds: outs, from: day, to: day, includeCancelled: false),
          s.chains(outletIds: outs, from: day.subtract(const Duration(days: 6)), to: day, includeCancelled: false),
          // urgent same-day requests (required today or earlier, still to accept / issue)
          s.chains(outletIds: outs, from: DateTime.now().subtract(const Duration(days: 3)), to: DateTime.now(), includeCancelled: false),
        ]);
        urgent = r[2]
            .where((c) => s.supplierOf(c.root) == null && c.urgent && (c.state == stSent || c.state == stToDo || c.state == 'Partly delivered'))
            .toList();
        chs = r[0].where((c) => s.supplierOf(c.root) == null).toList();
        week = r[1].where((c) => s.supplierOf(c.root) == null).toList();
      } else {
        final me = app.myOutlet!;
        mine = await s.chains(outletIds: [me], from: DateTime.now().subtract(const Duration(days: 30)), includeCancelled: false);
        mine.sort((a, b) => b.scheduledDate.compareTo(a.scheduledDate));
        asking = 0;
        if (app.cfg['flow'] == 'direct') {
          final others = [for (final o in s.outlets()) if (o['location_id'] != me) o['location_id'] as int];
          if (others.isNotEmpty) {
            final r = await Future.wait([
              s.requests(outletIds: others, states: openStates, withLines: false, supplier: me),
              s.requests(outletIds: others, states: ['draft'], withLines: false, supplier: me),
            ]);
            asking = [...r[0], ...r[1]].where((p) => (p.state != 'draft' || p.sent) && !p.awaitingShop).length;
          }
        }
      }
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  void _go(String page) => app.goTo?.call(page);

  Future<void> _openIssue(int pickingId) async {
    _go('Issue');
    await WidgetsBinding.instance.endOfFrame;
    await app.openInIssue?.call(pickingId);
  }

  // ------------------------------------------------------------------ UI parts
  Widget _tile(String label, String value, String sub, Color bg, Color fg, VoidCallback? onTap) => Material(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(label, style: TextStyle(fontSize: 12.5, color: fg)),
              const SizedBox(height: 2),
              Text(value, style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: fg, fontFeatures: tabular)),
              if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: fg)),
            ]),
          ),
        ),
      );

  Widget _grid(List<Widget> tiles) => LayoutBuilder(builder: (c, k) {
        final cols = k.maxWidth > 900 ? 6 : (k.maxWidth > 600 ? 3 : 2);
        final w = (k.maxWidth - (cols - 1) * 8) / cols;
        return Wrap(spacing: 8, runSpacing: 8, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
      });

  static const _blue = (Color(0xFFE6F1FB), Color(0xFF0C447C));
  static const _amber = (Color(0xFFFAEEDA), Color(0xFF633806));
  static const _red = (Color(0xFFFCEBEB), Color(0xFF791F1F));
  static const _green = (Color(0xFFEAF3DE), Color(0xFF27500A));
  static const _grey = (Color(0xFFEFF1F5), Brand.text);

  String _names(Iterable<Chain> l) {
    final n = l.map((c) => c.outlet).toSet().toList();
    return n.isEmpty ? '' : (n.length > 3 ? '${n.take(3).join(', ')}…' : n.join(', '));
  }

  Widget _section(String title, Widget child) => Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          child,
        ]),
      );

  // ------------------------------------------------------------------ store
  Widget _store() {
    bool open(Chain c) => c.state == stToDo || c.state == 'Partly delivered';
    final newR = chs.where((c) => c.state == stSent).toList();
    final toIssue = chs.where(open).toList();
    final late = chs.where((c) => c.late && (c.state == stSent || open(c))).toList();
    final way = chs.where((c) => c.state == 'On the way').toList();
    final entering = chs.where((c) => c.state == stDraft && c.root.entering).toList();
    final done = chs.where((c) => c.state == 'Delivered' || c.state == 'Closed short').toList();
    final short = done.where((c) => c.state == 'Closed short').length;
    final saved = toIssue.where((c) => c.lines.any((l) => l.saved > 0)).length;
    final qty = toIssue.fold<double>(0, (a, c) => a + c.lines.fold<double>(0, (b, l) => b + (l.requested - l.issued).clamp(0, double.infinity)));
    final tiles = [
      if (urgent.isNotEmpty) _tile('URGENT - today', '${urgent.length}', _names(urgent), _red.$1, _red.$2, () => _go('Issue')),
      _tile('NEW - to accept', '${newR.length}', _names(newR), _blue.$1, _blue.$2, () => _go('Issue')),
      _tile('Accepted - to issue', '${toIssue.length}', '${fmtQty(qty)} qty${saved > 0 ? ' · $saved saved' : ''}', _amber.$1, _amber.$2, () => _go('Issue')),
      _tile('LATE', '${late.length}', _names(late), _red.$1, _red.$2, () => _go('Issue')),
      _tile('On the way', '${way.length}', 'waiting shop confirm', _grey.$1, _grey.$2, () => _go('Reports')),
      _tile('Being entered in Odoo', '${entering.length}', _names(entering), _grey.$1, _grey.$2, () => _go('Issue')),
      _tile('Delivered', '${done.length}', short > 0 ? '$short short' : '', _green.$1, _green.$2, () => _go('Reports')),
    ];
    // shops for the day
    final byShop = <int?, List<Chain>>{};
    for (final c in chs) {
      byShop.putIfAbsent(c.outletId, () => []).add(c);
    }
    final shopRows = <Widget>[];
    for (final o in s.outlets()) {
      final id = o['location_id'] as int;
      final l = byShop[id] ?? [];
      final c = l.isEmpty ? null : l.first;
      final (label, col) = c == null
          ? ('No request yet', _red)
          : c.state == stSent
              ? ('NEW', _blue)
              : open(c)
                  ? ('Accepted', _amber)
                  : c.state == 'On the way'
                      ? ('On the way', _grey)
                      : c.state == stDraft
                          ? (c.root.entering ? 'Being entered' : 'Draft at shop', _grey)
                          : (c.state, _green);
      shopRows.add(InkWell(
        onTap: c == null ? null : () => (c.state == stSent || open(c)) ? _openIssue(c.open?.id ?? c.id) : _go('My requests'),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Brand.border))),
          child: Row(children: [
            Expanded(child: Text(str(o['name']), style: const TextStyle(fontSize: 14))),
            Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
                decoration: BoxDecoration(color: col.$1, borderRadius: BorderRadius.circular(20)),
                child: Text(label, style: TextStyle(fontSize: 12, color: col.$2, fontWeight: FontWeight.w600))),
            SizedBox(
                width: 96,
                child: Text(c == null ? '-' : '${c.lines.length} products', textAlign: TextAlign.right, style: subStyle.copyWith(fontFeatures: tabular))),
            if (c != null && c.late && label != 'Delivered')
              const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.schedule, size: 16, color: Brand.cta)),
          ]),
        ),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('Requests for ${fmtDate(day)}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
        DateChip(day, (d) {
          setState(() => day = d);
          load();
        }, prefix: 'Required: '),
        PillChip('', icon: Icons.refresh, onTap: load),
      ]),
      const SizedBox(height: 10),
      for (final u in urgent)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: const Color(0xFFFCEBEB),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: const BorderSide(color: Color(0xFFF09595))),
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.bolt, color: Color(0xFFA32D2D)),
              title: Text('URGENT for today: ${u.outlet} · ${u.name} · ${u.lines.length} products',
                  style: const TextStyle(color: Color(0xFFA32D2D), fontWeight: FontWeight.w600)),
              subtitle: u.note.isEmpty ? null : Text(u.note, style: const TextStyle(color: Color(0xFF791F1F))),
              trailing: const Text('Open', style: TextStyle(color: Color(0xFFA32D2D), decoration: TextDecoration.underline)),
              onTap: () => _openIssue(u.root.id),
            ),
          ),
        ),
      _grid(tiles),
      LayoutBuilder(builder: (c, k) {
        final shops = _section('Shops for ${fmtDate(day)}', Column(children: shopRows));
        final chart = _section('Last 7 days - requested vs delivered quantity', _weekChart());
        return k.maxWidth > 900
            ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: shops), const SizedBox(width: 12), Expanded(child: chart)])
            : Column(children: [shops, chart]);
      }),
      const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('Tap a tile or a shop to open it. Outlet-to-outlet requests are not counted here.', style: subStyle)),
    ]);
  }

  Widget _weekChart() {
    final days = [for (var i = 6; i >= 0; i--) day.subtract(Duration(days: i))];
    final req = {for (final d in days) d: 0.0}, del = {for (final d in days) d: 0.0};
    for (final c in week) {
      final d = _d(c.scheduledDate);
      if (!req.containsKey(d)) continue;
      for (final l in c.lines) {
        req[d] = req[d]! + l.requested;
        del[d] = del[d]! + l.issued;
      }
    }
    final mx = [...req.values, ...del.values, 1.0].reduce((a, b) => a > b ? a : b);
    const h = 120.0;
    return Column(children: [
      SizedBox(
        height: h + 34,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (final d in days)
            Expanded(
              child: Tooltip(
                message: '${fmtDate(d)}\nRequested ${fmtQty(req[d]!)}\nDelivered ${fmtQty(del[d]!)}',
                child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                  Text(fmtQty(del[d]!), style: const TextStyle(fontSize: 10.5, color: Brand.muted, fontFeatures: tabular)),
                  const SizedBox(height: 2),
                  Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Container(width: 10, height: req[d]! / mx * h, decoration: const BoxDecoration(color: Color(0xFFB5D4F4), borderRadius: BorderRadius.vertical(top: Radius.circular(3)))),
                    const SizedBox(width: 2),
                    Container(width: 10, height: del[d]! / mx * h, decoration: const BoxDecoration(color: Color(0xFF257DE0), borderRadius: BorderRadius.vertical(top: Radius.circular(3)))),
                  ]),
                  const SizedBox(height: 4),
                  Text('${d.day}/${d.month}', style: const TextStyle(fontSize: 11, color: Brand.muted)),
                ]),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 6),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Container(width: 10, height: 10, color: const Color(0xFFB5D4F4)),
        const Text('  Requested     ', style: subStyle),
        Container(width: 10, height: 10, color: const Color(0xFF257DE0)),
        const Text('  Delivered (issued)', style: subStyle),
      ]),
    ]);
  }

  // ------------------------------------------------------------------ outlet
  Widget _outlet() {
    final pend = mine.where((c) => c.state == stDraft || c.state == stSent).toList();
    final way = mine.where((c) => c.state == 'On the way').toList();
    final weekAgo = DateTime.now().subtract(const Duration(days: 7));
    final shortLines = mine
        .where((c) => (utcToLocal(c.scheduledDate) ?? DateTime(2000)).isAfter(weekAgo))
        .fold<int>(0, (a, c) => a + c.lines.where((l) => l.short > 0).length);
    final (next, after) = cutoffInfo(app.cfg);
    final hasNext = mine.any((c) => _d(c.scheduledDate) == next && c.state != stDraft);
    String left = '';
    final cut = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(str(app.cfg['cutoff_time']));
    if (cut != null && !after) {
      final now = DateTime.now();
      final t = DateTime(now.year, now.month, now.day, int.parse(cut.group(1)!), int.parse(cut.group(2)!));
      final m = t.difference(now).inMinutes;
      if (m > 0) left = 'Cut-off ${cut.group(0)} - ${m ~/ 60} h ${m % 60} min left';
    }
    final tiles = [
      _tile('Draft / Sent', '${pend.length}', pend.isEmpty ? '' : 'waiting store', _blue.$1, _blue.$2, () => _go('My requests')),
      _tile('To receive', '${way.length}', way.isEmpty ? '' : 'on the way', _amber.$1, _amber.$2, () => _go('Receiving')),
      if (app.cfg['flow'] == 'direct') _tile('Outlets asking you', '$asking', '', _grey.$1, _grey.$2, () => _go('Issue')),
      _tile('Short products (7 days)', '$shortLines', '', _red.$1, _red.$2, () => _go('My requests')),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text(s.outletName(app.myOutlet), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
        PillChip('', icon: Icons.refresh, onTap: load),
      ]),
      const SizedBox(height: 10),
      _grid(tiles),
      if (!hasNext)
        Container(
          margin: const EdgeInsets.only(top: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: const Color(0xFFFFF4D6), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFF0C24B))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Order for ${fmtDate(next)} not sent yet.', style: const TextStyle(fontWeight: FontWeight.w600, color: Color(0xFF4A3000))),
            if (left.isNotEmpty) Text(left, style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B4500))),
          ]),
        ),
      _section(
          'Latest requests',
          Column(children: [
            if (mine.isEmpty) const Text('No requests in the last 30 days.', style: subStyle),
            for (final c in mine.take(6))
              InkWell(
                onTap: () => _go('My requests'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(children: [
                    Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(c.name, style: const TextStyle(fontSize: 14)),
                      Text('Required ${fmtDt(c.scheduledDate, time: false)} · ${c.lines.length} products', style: subStyle),
                    ])),
                    statusChip(c.state, chainColor(c.state)),
                  ]),
                ),
              ),
          ])),
      const SizedBox(height: 12),
      FilledButton.icon(style: ctaStyle(), onPressed: () => _go('Request'), icon: const Icon(Icons.add), label: const Text('New request')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (error != null) {
      body = Column(children: [
        const SizedBox(height: 40),
        Text(error!, textAlign: TextAlign.center, style: const TextStyle(color: Brand.red)),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: load, child: const Text('Try again')),
      ]);
    } else {
      body = app.isStore ? _store() : _outlet();
    }
    return RefreshIndicator(
      onRefresh: load,
      child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(12), children: [
        if (loading) const LinearProgressIndicator(minHeight: 2),
        body,
      ]),
    );
  }
}
