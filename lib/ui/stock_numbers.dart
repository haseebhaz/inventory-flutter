// Stock section, Phase 2 (read-only): Dashboard, Valuation, Aging and Reordering tabs.
// Every user sees only their OWN stock: an outlet its own location, the main store its warehouse(s)
// (warehouses that are not an outlet). Nothing here writes to Odoo.
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/stock_service.dart';
import '../core/util.dart';
import 'app_state.dart';
import 'common.dart';
import 'stock_export.dart';
import 'theme.dart';

final _money = NumberFormat('#,##0.00');
String _q(double v) => NumberFormat('#,##0.###').format(v);
String _qu(double v, String uom) => uom.isEmpty ? _q(v) : '${_q(v)} $uom';

/// Aging buckets in days (0-30, 31-60, 61-90, 90+).
const agingBuckets = [30, 60, 90];

// ------------------------------------------------------------------ data shared by the four tabs
class ProductFig {
  final int id;
  final SRec info;
  double qty = 0;
  double unit = 0; // value per unit (valuation, or product cost)
  final List<double> aging = List.filled(agingBuckets.length + 1, 0);
  ProductFig(this.id, this.info);
  String get name => pname(info);
  String get uom => m2oName(info['uom_id']);
  String get category => m2oName(info['categ_id']).split('/').map((e) => e.trim()).where((e) => e.isNotEmpty).lastOrNull ?? 'No category';
  String get categoryFull => m2oName(info['categ_id']);
  double get value => qty * unit;
}

class StockNumbers extends ChangeNotifier {
  final AppState app;
  StockNumbers(this.app);
  StockService get st => app.stock!;

  List<StockScope> scopes = [];
  StockScope? scope;
  bool loading = false;
  String? error;
  DateTime? at;
  bool fromValuation = false;

  final Map<int, ProductFig> figs = {};
  List<SRec> rules = [];
  Map<int, double> out30 = {};
  Map<int, SRec> info = {};
  int overdue = 0;

  /// This user's own stock: outlet = its location; main store = warehouses that are not an outlet.
  Future<void> init() async {
    if (scopes.isNotEmpty) return;
    final s = app.service!;
    if (!app.isStore && app.myOutlet != null) {
      scopes = [StockScope(locationId: app.myOutlet, label: s.outletName(app.myOutlet))];
    } else {
      final outs = s.outletLocIds;
      final wh = await st.warehouses();
      scopes = [
        for (final w in wh)
          if (!outs.contains(m2oId(w['lot_stock_id']))) StockScope(warehouseId: w['id'] as int, label: str(w['name']))
      ];
      if (scopes.isEmpty) scopes = [for (final w in wh) StockScope(warehouseId: w['id'] as int, label: str(w['name']))];
    }
    scope = scopes.isEmpty ? null : scopes.first;
  }

  Future<void> load({bool force = false}) async {
    if (loading || (!force && at != null)) return;
    loading = true;
    error = null;
    notifyListeners();
    try {
      await init();
      final sc = scope;
      if (sc == null) throw Exception('No warehouse found for you in Odoo.');
      final r = await Future.wait([st.quantsIn(sc), st.orderpoints(sc), st.outQty(sc, 30), st.overdueIncoming(sc)]);
      final quants = r[0] as List<SRec>;
      rules = r[1] as List<SRec>;
      out30 = r[2] as Map<int, double>;
      overdue = r[3] as int;
      final ids = {
        for (final q in quants) m2oId(q['product_id']),
        for (final o in rules) m2oId(o['product_id']),
        ...out30.keys,
      }.whereType<int>();
      info = await st.productInfo(ids);
      final heldIds = {for (final q in quants) m2oId(q['product_id'])}.whereType<int>();
      final val = await st.valuationUnitCost(heldIds);
      fromValuation = val != null;
      figs.clear();
      final now = DateTime.now();
      for (final q in quants) {
        final pid = m2oId(q['product_id']);
        if (pid == null || info[pid] == null) continue;
        final f = figs.putIfAbsent(pid, () => ProductFig(pid, info[pid]!));
        final qty = numOf(q['quantity']);
        f.qty += qty;
        if (qty > 0) {
          final d = utcToLocal(q['in_date']);
          final days = d == null ? 0 : now.difference(d).inDays;
          var b = agingBuckets.indexWhere((x) => days <= x);
          if (b < 0) b = agingBuckets.length;
          f.aging[b] += qty;
        }
      }
      for (final f in figs.values) {
        f.unit = val?[f.id] ?? numOf(f.info['standard_price']);
      }
      at = DateTime.now();
    } catch (e) {
      error = '$e';
    }
    loading = false;
    notifyListeners();
  }

  void setScope(StockScope s) {
    scope = s;
    at = null;
    load(force: true);
  }

  // figures
  Iterable<ProductFig> get held => figs.values.where((f) => f.qty.abs() > 0.00001);
  double get totalValue => held.where((f) => f.qty > 0).fold(0.0, (a, f) => a + f.value);
  int get inStock => figs.values.where((f) => f.qty > 0).length;
  List<ProductFig> get negative => figs.values.where((f) => f.qty < -0.00001).toList();
  double ruleForecast(SRec o) {
    if (o.containsKey('qty_forecast')) return numOf(o['qty_forecast']);
    if (o.containsKey('qty_on_hand')) return numOf(o['qty_on_hand']);
    return figs[m2oId(o['product_id'])]?.qty ?? 0;
  }

  double ruleOnHand(SRec o) => o.containsKey('qty_on_hand') ? numOf(o['qty_on_hand']) : (figs[m2oId(o['product_id'])]?.qty ?? 0);
  double ruleSuggest(SRec o) {
    final t = numOf(o['qty_to_order']);
    if (o.containsKey('qty_to_order') && t > 0) return t;
    final s = numOf(o['product_max_qty']) - ruleForecast(o);
    return s > 0 ? s : 0;
  }

  List<SRec> get belowMin => rules.where((o) => ruleForecast(o) < numOf(o['product_min_qty'])).toList();
  double get olderThan90Value => held.fold(0.0, (a, f) => a + f.aging.last * f.unit);
}

// ------------------------------------------------------------------ shared building blocks
class _ScopeBar extends StatelessWidget {
  final StockNumbers n;
  final List<Widget> extra;
  const _ScopeBar(this.n, {this.extra = const []});
  @override
  Widget build(BuildContext context) => Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (n.scopes.length > 1)
          PopupMenuButton<StockScope>(
            onSelected: n.setScope,
            itemBuilder: (_) => [for (final s in n.scopes) PopupMenuItem(value: s, child: Text(s.label))],
            child: IgnorePointer(child: PillChip('Your stock: ${n.scope?.label ?? ''}', icon: Icons.warehouse_outlined, dropdown: true, selected: true)),
          )
        else
          PillChip('Your stock: ${n.scope?.label ?? '…'}', icon: Icons.warehouse_outlined, selected: true),
        ...extra,
        PillChip(n.at == null ? 'Loading…' : 'Odoo data of ${DateFormat('HH:mm').format(n.at!)}', icon: Icons.refresh, onTap: () => n.load(force: true)),
      ]);
}

Widget _wrapLoad(StockNumbers n, Widget Function() body) {
  if (n.error != null) {
    return Center(
        child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('Could not load from Odoo:\n${n.error}', textAlign: TextAlign.center),
              const SizedBox(height: 8),
              OutlinedButton.icon(onPressed: () => n.load(force: true), icon: const Icon(Icons.refresh), label: const Text('Try again')),
            ])));
  }
  if (n.at == null) return const Center(child: CircularProgressIndicator());
  return body();
}

Widget _tile(String label, String value, {String sub = '', Color? color, VoidCallback? onTap}) => Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Brand.border)),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: subStyle),
            const SizedBox(height: 2),
            Text(value, style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold, color: color ?? Brand.text, fontFeatures: tabular)),
            if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: subStyle),
          ]),
        ),
      ),
    );

Widget _grid(List<Widget> tiles) => LayoutBuilder(builder: (c, k) {
      final cols = k.maxWidth > 900 ? 6 : (k.maxWidth > 560 ? 3 : 2);
      final w = (k.maxWidth - (cols - 1) * 8) / cols;
      return Wrap(spacing: 8, runSpacing: 8, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
    });

Widget _card(String title, Widget child, {List<Widget> actions = const []}) => Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))), ...actions]),
        const SizedBox(height: 8),
        child,
      ]),
    );

/// Simple table: first column flexible, the rest right-aligned numbers.
Widget _table(List<String> heads, List<List<String>> rows, {List<String>? total, Set<int> left = const {0}, void Function(int)? onTap, Color? Function(int)? color}) {
  Widget cell(String t, int i, {bool bold = false, Color? c}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        child: Text(t,
            textAlign: left.contains(i) ? TextAlign.left : TextAlign.right,
            style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.bold : FontWeight.normal, fontFeatures: tabular, color: c)),
      );
  return LayoutBuilder(builder: (ctx, k) {
    final t = Table(
      columnWidths: {for (var i = 0; i < heads.length; i++) i: i == 0 ? const FlexColumnWidth() : const IntrinsicColumnWidth()},
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        TableRow(
            decoration: const BoxDecoration(color: Brand.bg),
            children: [for (var i = 0; i < heads.length; i++) cell(heads[i], i, bold: true)]),
        for (var r = 0; r < rows.length; r++)
          TableRow(
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Brand.border))),
              children: [
                for (var i = 0; i < heads.length; i++)
                  onTap == null
                      ? cell(rows[r][i], i, c: color?.call(r * 100 + i))
                      : InkWell(onTap: () => onTap(r), child: cell(rows[r][i], i, c: color?.call(r * 100 + i))),
              ]),
        if (total != null) TableRow(children: [for (var i = 0; i < heads.length; i++) cell(total[i], i, bold: true)]),
      ],
    );
    // phones: wide tables scroll sideways instead of squeezing the product names
    if (k.maxWidth < 560 && heads.length > 4) {
      return SingleChildScrollView(scrollDirection: Axis.horizontal, child: SizedBox(width: 600, child: t));
    }
    return t;
  });
}

// ================================================================== Dashboard
class StockDashboardPage extends StatelessWidget {
  final StockNumbers n;
  final void Function(int tab) goTab;
  const StockDashboardPage(this.n, this.goTab, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: n,
      builder: (context, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) => n.load());
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _ScopeBar(n),
          const SizedBox(height: 8),
          Expanded(child: _wrapLoad(n, () => _body(context))),
        ]);
      });

  Widget _body(BuildContext context) {
    final below = n.belowMin;
    final neg = n.negative;
    // value by category
    final cat = <String, double>{};
    for (final f in n.held.where((f) => f.qty > 0)) {
      cat[f.category] = (cat[f.category] ?? 0) + f.value;
    }
    final cats = cat.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final topCats = cats.take(7).toList();
    final mx = topCats.isEmpty ? 1.0 : topCats.first.value.abs().clamp(1, double.infinity).toDouble();
    final moving = n.out30.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return RefreshIndicator(
      onRefresh: () => n.load(force: true),
      child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.only(bottom: 16), children: [
        _grid([
          _tile('Stock value', _money.format(n.totalValue), sub: n.fromValuation ? 'Odoo valuation' : 'at product cost', onTap: () => goTab(1)),
          _tile('Products in stock', '${n.inStock}', onTap: () => goTab(1)),
          _tile('Below minimum', '${below.length}', color: below.isEmpty ? null : Brand.cta, sub: n.rules.isEmpty ? 'no reordering rules' : '', onTap: () => goTab(3)),
          _tile('Negative stock', '${neg.length}', color: neg.isEmpty ? null : Brand.cta, onTap: neg.isEmpty ? null : () => _negative(context, neg)),
          _tile('Overdue incoming', '${n.overdue}', color: n.overdue == 0 ? null : const Color(0xFF854F0B), sub: 'receipts / transfers'),
          _tile('Older than 90 days', _money.format(n.olderThan90Value), color: n.olderThan90Value <= 0 ? null : const Color(0xFF854F0B), onTap: () => goTab(2)),
        ]),
        LayoutBuilder(builder: (c, k) {
          final a = _card(
              'Stock value by category',
              topCats.isEmpty
                  ? const Text('No stock.', style: subStyle)
                  : Column(children: [
                      for (final e in topCats)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(children: [
                            SizedBox(width: 110, child: Text(e.key, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
                            Expanded(
                                child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: FractionallySizedBox(
                                        widthFactor: (e.value / mx).clamp(0.02, 1.0),
                                        child: Container(height: 12, decoration: BoxDecoration(color: const Color(0xFF257DE0), borderRadius: BorderRadius.circular(3)))))),
                            SizedBox(width: 90, child: Text(_money.format(e.value), textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, fontFeatures: tabular))),
                          ]),
                        ),
                    ]));
          final b = _card(
              'Top moving (out, last 30 days)',
              moving.isEmpty
                  ? const Text('No stock went out in the last 30 days.', style: subStyle)
                  : _table(['Product', 'Out'], [
                      for (final e in moving.take(8)) [pname(n.info[e.key] ?? {'name': '#${e.key}'}), _qu(e.value, m2oName(n.info[e.key]?['uom_id']))]
                    ]));
          return k.maxWidth > 900
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: a), const SizedBox(width: 10), Expanded(child: b)])
              : Column(children: [a, b]);
        }),
        const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Tap a tile to open the list behind it. Main store stock is not tracked yet (production → shop), so store figures may look low.',
                style: subStyle)),
      ]),
    );
  }

  void _negative(BuildContext context, List<ProductFig> neg) => showDialog(
      context: context,
      builder: (c) => AlertDialog(
            title: Text('Negative stock (${neg.length})'),
            content: SizedBox(
                width: 460,
                child: SingleChildScrollView(child: _table(['Product', 'On hand'], [for (final f in neg..sort((a, b) => a.qty.compareTo(b.qty))) [f.name, _qu(f.qty, f.uom)]]))),
            actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
          ));
}

// ================================================================== Valuation
class StockValuationPage extends StatefulWidget {
  final StockNumbers n;
  const StockValuationPage(this.n, {super.key});
  @override
  State<StockValuationPage> createState() => _StockValuationPageState();
}

class _StockValuationPageState extends State<StockValuationPage> {
  StockNumbers get n => widget.n;
  bool byProduct = false;
  String? category; // drill-down

  ({List<String> heads, List<List<String>> rows, List<String> total, List<List<Object?>> raw}) _data() {
    final items = n.held.where((f) => f.qty > 0 && (category == null || f.category == category)).toList();
    final tv = items.fold<double>(0, (a, f) => a + f.value);
    String share(double v) => tv == 0 ? '-' : '${(v / tv * 100).toStringAsFixed(1)}%';
    if (byProduct || category != null) {
      items.sort((a, b) => b.value.compareTo(a.value));
      return (
        heads: ['Product', 'Category', 'Quantity', 'Unit value', 'Value', 'Share'],
        rows: [for (final f in items) [f.name, f.category, _qu(f.qty, f.uom), _money.format(f.unit), _money.format(f.value), share(f.value)]],
        total: ['Total (${items.length})', '', '', '', _money.format(tv), '100%'],
        raw: [for (final f in items) [f.name, f.category, f.qty, f.uom, f.unit, f.value]],
      );
    }
    final g = <String, List<ProductFig>>{};
    for (final f in items) {
      g.putIfAbsent(f.category, () => []).add(f);
    }
    final keys = g.keys.toList()..sort((a, b) => g[b]!.fold<double>(0, (s, f) => s + f.value).compareTo(g[a]!.fold<double>(0, (s, f) => s + f.value)));
    String qty(List<ProductFig> l) {
      final u = l.map((f) => f.uom).toSet();
      return u.length == 1 ? _qu(l.fold(0.0, (a, f) => a + f.qty), u.first) : 'mixed units';
    }

    return (
      heads: ['Category', 'Products', 'Quantity', 'Value', 'Share'],
      rows: [
        for (final k in keys) [k, '${g[k]!.length}', qty(g[k]!), _money.format(g[k]!.fold<double>(0, (a, f) => a + f.value)), share(g[k]!.fold<double>(0, (a, f) => a + f.value))]
      ],
      total: ['Total', '${items.length}', '', _money.format(tv), '100%'],
      raw: [for (final k in keys) [k, g[k]!.length, qty(g[k]!), g[k]!.fold<double>(0, (a, f) => a + f.value)]],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: n,
      builder: (context, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) => n.load());
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _ScopeBar(n, extra: [
            PillChip('By category', selected: !byProduct && category == null, onTap: () => setState(() {
                  byProduct = false;
                  category = null;
                })),
            PillChip('By product', selected: byProduct && category == null, onTap: () => setState(() {
                  byProduct = true;
                  category = null;
                })),
            if (category != null) PillChip('Category: $category  ✕', selected: true, onTap: () => setState(() => category = null)),
            ExportButtons(_export, n.app.cfg.print, str(n.app.cfg['company_name'])),
          ]),
          const SizedBox(height: 8),
          Expanded(
              child: _wrapLoad(n, () {
            final d = _data();
            final cats = !byProduct && category == null;
            return RefreshIndicator(
              onRefresh: () => n.load(force: true),
              child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.only(bottom: 16), children: [
                _card(
                    'Stock value now',
                    d.rows.isEmpty
                        ? const Text('No stock.', style: subStyle)
                        : _table(d.heads, d.rows, total: d.total, left: {0, 1}, onTap: cats ? (r) => setState(() => category = d.rows[r][0]) : null)),
                Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                        '${n.fromValuation ? 'Unit value from Odoo\'s stock valuation (what accounting sees).' : 'Unit value = product cost (your Odoo user cannot read the stock valuation).'}'
                        '${cats ? ' Tap a category for its products.' : ''}',
                        style: subStyle)),
              ]),
            );
          })),
        ]);
      });

  Future<ExportTable?> _export() async {
    final d = _data();
    return ExportTable('Stock valuation - ${n.scope?.label ?? ''}', [('Stock of', n.scope?.label ?? ''), ('Date', fmtDate(DateTime.now()))], d.heads,
        [for (final r in d.rows) r],
        total: d.total);
  }
}

// ================================================================== Aging
class StockAgingPage extends StatefulWidget {
  final StockNumbers n;
  const StockAgingPage(this.n, {super.key});
  @override
  State<StockAgingPage> createState() => _StockAgingPageState();
}

class _StockAgingPageState extends State<StockAgingPage> {
  StockNumbers get n => widget.n;
  bool only90 = false, value = false;

  List<String> get _heads => ['Product', 'UoM', '0–30 days', '31–60', '61–90', '90+'];

  List<ProductFig> get _items {
    final l = n.held.where((f) => f.qty > 0 && (!only90 || f.aging.last > 0)).toList()
      ..sort((a, b) => (b.aging.last * (value ? b.unit : 1)).compareTo(a.aging.last * (value ? a.unit : 1)));
    return l;
  }

  String _v(ProductFig f, double q) => q <= 0 ? '-' : (value ? _money.format(q * f.unit) : _q(q));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: n,
      builder: (context, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) => n.load());
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _ScopeBar(n, extra: [
            PillChip('Only 90+ days', selected: only90, onTap: () => setState(() => only90 = !only90)),
            PillChip(value ? 'Showing value' : 'Showing quantity', icon: Icons.swap_horiz, selected: value, onTap: () => setState(() => value = !value)),
            ExportButtons(_export, n.app.cfg.print, str(n.app.cfg['company_name'])),
          ]),
          const SizedBox(height: 8),
          Expanded(
              child: _wrapLoad(n, () {
            final items = _items;
            final tot = List<double>.filled(4, 0);
            for (final f in items) {
              for (var i = 0; i < 4; i++) {
                tot[i] += value ? f.aging[i] * f.unit : f.aging[i];
              }
            }
            return RefreshIndicator(
              onRefresh: () => n.load(force: true),
              child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.only(bottom: 16), children: [
                _card(
                    'Stock by age (${items.length} products)',
                    items.isEmpty
                        ? const Text('Nothing to show.', style: subStyle)
                        : _table(_heads, [for (final f in items) [f.name, f.uom, for (var i = 0; i < 4; i++) _v(f, f.aging[i])]],
                            total: value ? ['Total value', '', for (final t in tot) _money.format(t)] : null,
                            left: {0, 1},
                            color: (k) => k % 100 == 5 ? Brand.cta : null)),
                const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Age = days since the stock came into the location (Odoo\'s incoming date of each stock line).', style: subStyle)),
              ]),
            );
          })),
        ]);
      });

  Future<ExportTable?> _export() async {
    final items = _items;
    return ExportTable('Stock aging - ${n.scope?.label ?? ''}', [('Stock of', n.scope?.label ?? ''), ('Showing', value ? 'value' : 'quantity')], _heads,
        [for (final f in items) [f.name, f.uom, for (var i = 0; i < 4; i++) value ? f.aging[i] * f.unit : f.aging[i]]],
        numeric: {2, 3, 4, 5});
  }
}

// ================================================================== Reordering
class StockReorderPage extends StatefulWidget {
  final StockNumbers n;
  const StockReorderPage(this.n, {super.key});
  @override
  State<StockReorderPage> createState() => _StockReorderPageState();
}

class _StockReorderPageState extends State<StockReorderPage> {
  StockNumbers get n => widget.n;
  String show = 'below'; // below | all | norule

  ({List<String> heads, List<List<String>> rows}) _data() {
    if (show == 'norule') {
      final ruled = {for (final o in n.rules) m2oId(o['product_id'])};
      final l = n.out30.entries.where((e) => !ruled.contains(e.key) && e.value > 0).toList()..sort((a, b) => b.value.compareTo(a.value));
      return (
        heads: ['Product', 'UoM', 'Out 30 days', 'On hand'],
        rows: [
          for (final e in l)
            [pname(n.info[e.key] ?? {'name': '#${e.key}'}), m2oName(n.info[e.key]?['uom_id']), _q(e.value), _q(n.figs[e.key]?.qty ?? 0)]
        ],
      );
    }
    final l = (show == 'below' ? n.belowMin : n.rules).toList()..sort((a, b) => n.ruleSuggest(b).compareTo(n.ruleSuggest(a)));
    return (
      heads: ['Product', 'UoM', 'On hand', 'Forecast', 'Min', 'Max', 'Suggest'],
      rows: [
        for (final o in l)
          [
            m2oName(o['product_id']),
            m2oName(o['product_uom']).isNotEmpty ? m2oName(o['product_uom']) : m2oName(n.info[m2oId(o['product_id'])]?['uom_id']),
            _q(n.ruleOnHand(o)),
            _q(n.ruleForecast(o)),
            _q(numOf(o['product_min_qty'])),
            _q(numOf(o['product_max_qty'])),
            _q(n.ruleSuggest(o)),
          ]
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: n,
      builder: (context, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) => n.load());
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _ScopeBar(n, extra: [
            PillChip('Below minimum (${n.belowMin.length})', selected: show == 'below', onTap: () => setState(() => show = 'below')),
            PillChip('All rules (${n.rules.length})', selected: show == 'all', onTap: () => setState(() => show = 'all')),
            PillChip('No rule, used last 30 days', selected: show == 'norule', onTap: () => setState(() => show = 'norule')),
            ExportButtons(_export, n.app.cfg.print, str(n.app.cfg['company_name'])),
          ]),
          const SizedBox(height: 8),
          Expanded(
              child: _wrapLoad(n, () {
            final d = _data();
            return RefreshIndicator(
              onRefresh: () => n.load(force: true),
              child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.only(bottom: 16), children: [
                _card(
                    show == 'norule' ? 'Used in the last 30 days but no reordering rule' : 'Reordering rules',
                    d.rows.isEmpty
                        ? Text(n.rules.isEmpty && show != 'norule' ? 'No reordering rules for your stock in Odoo yet (Inventory → Configuration → Reordering rules).' : 'Nothing to show.',
                            style: subStyle)
                        : _table(d.heads, d.rows, left: {0, 1}, color: (k) => k % 100 == 6 ? Brand.blueDark : null)),
                const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Suggest = Odoo\'s "to order", or Max − Forecast. Read-only: nothing is ordered from the app - hand the list to purchasing.',
                        style: subStyle)),
              ]),
            );
          })),
        ]);
      });

  Future<ExportTable?> _export() async {
    final d = _data();
    return ExportTable('Reordering - ${n.scope?.label ?? ''}', [('Stock of', n.scope?.label ?? ''), ('Showing', show)], d.heads, [for (final r in d.rows) r],
        numeric: {for (var i = 2; i < d.heads.length; i++) i});
  }
}
