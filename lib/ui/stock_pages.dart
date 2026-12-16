// Stock section (read-only, users with Inventory rights): Products, Stock overview, Stock ledger,
// Receipts & transfers, and the product page. All figures come live from Odoo 18.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/stock_service.dart';
import '../core/util.dart';
import '../platform/platform.dart' as plat;
import 'app_state.dart';
import 'common.dart';
import 'stock_export.dart';
import 'stock_adjust.dart';
import 'stock_numbers.dart';
import 'theme.dart';

final _money = NumberFormat('#,##0.00');
String _q(double v) => NumberFormat('#,##0.###').format(v);

/// Quantity with its unit of measure, e.g. "1,944 Pc" / "12.5 Kg".
String _qu(double v, String uom) => uom.isEmpty ? _q(v) : '${_q(v)} $uom';

Color? _statusColor(String s) => switch (s) {
      'Negative' || 'Out' => const Color(0xFFFFE0E0),
      'Low' => Brand.orange,
      'Reserved' => Brand.newBlue,
      _ => null,
    };

// ------------------------------------------------------------------ small building blocks
class _Kpi extends StatelessWidget {
  final String label, value;
  final String sub, unit;
  final Color? color;
  const _Kpi(this.label, this.value, {this.sub = '', this.color, this.unit = ''});
  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: const TextStyle(color: Brand.muted, fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text.rich(TextSpan(children: [
              TextSpan(text: value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color ?? Brand.text, fontFeatures: tabular)),
              if (unit.isNotEmpty) TextSpan(text: ' $unit', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Brand.muted)),
            ])),
            if (sub.isNotEmpty) Text(sub, style: subStyle),
          ]),
        ),
      );
}

Widget _kpiRow(BuildContext context, List<Widget> cards) => isWide(context)
    ? Row(children: [for (final c in cards) Expanded(child: Padding(padding: const EdgeInsets.only(right: 8), child: c))])
    : Wrap(spacing: 6, runSpacing: 6, children: [
        for (final c in cards) SizedBox(width: (MediaQuery.sizeOf(context).width - 34) / 2, child: c),
      ]);

Widget _errorBox(String error, VoidCallback retry) => Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.cloud_off, size: 40, color: Brand.muted),
          const SizedBox(height: 8),
          Text('Could not load from Odoo:\n$error', textAlign: TextAlign.center),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: retry, icon: const Icon(Icons.refresh), label: const Text('Try again')),
        ]),
      ),
    );

Widget _freshness(DateTime? at, VoidCallback refresh) => Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.circle, size: 9, color: at == null ? Brand.muted : const Color(0xFF2E9D46)),
      const SizedBox(width: 4),
      Text(at == null ? 'Loading…' : 'Odoo data of ${DateFormat('HH:mm').format(at)}', style: subStyle),
      IconButton(tooltip: 'Refresh', onPressed: refresh, icon: const Icon(Icons.refresh, size: 20)),
    ]);

Widget _thumb(String b64, {double size = 40}) {
  if (b64.isEmpty) {
    return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: Brand.blueTint, borderRadius: BorderRadius.circular(8)),
        child: Icon(Icons.inventory_2_outlined, color: Brand.blue, size: size * .55));
  }
  try {
    return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.memory(base64Decode(b64), width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true));
  } catch (_) {
    return SizedBox(width: size, height: size);
  }
}

/// Warehouse / location filter: "All warehouses", each warehouse, each internal location.
class _ScopeField extends StatelessWidget {
  final AppState app;
  final String value; // all | w:<id> | l:<id>
  final ValueChanged<String> onChanged;
  const _ScopeField(this.app, this.value, this.onChanged);
  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: Future.wait([app.stock!.warehouses(), app.stock!.internalLocations()]),
        initialData: [app.stock!.cachedWarehouses ?? const <SRec>[], app.stock!.cachedLocations ?? const <SRec>[]],
        builder: (c, snap) {
          final wh = snap.data?[0] ?? const <SRec>[];
          final locs = snap.data?[1] ?? const <SRec>[];
          final items = <(String, String)>[
            ('all', 'All warehouses'),
            for (final w in wh) ('w:${w['id']}', 'Warehouse: ${w['name']}'),
            for (final l in locs) ('l:${l['id']}', '   ${l['complete_name']}'),
          ];
          return DropdownButtonFormField<String>(
            key: ValueKey('scope|$value|${items.length}'),
            initialValue: items.any((e) => e.$1 == value) ? value : 'all',
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Warehouse / location'),
            items: [for (final (v, t) in items) DropdownMenuItem(value: v, child: Text(t, overflow: TextOverflow.ellipsis))],
            onChanged: (v) => onChanged(v ?? 'all'),
          );
        },
      );
}

StockScope _scopeOf(AppState app, String key) {
  if (key.startsWith('w:')) return StockScope(warehouseId: int.tryParse(key.substring(2)), label: 'Warehouse');
  if (key.startsWith('l:')) return StockScope(locationId: int.tryParse(key.substring(2)), label: 'Location');
  return const StockScope();
}

Future<String> _scopeLabel(AppState app, String key) async {
  final id = int.tryParse(key.length > 2 ? key.substring(2) : '');
  if (key.startsWith('w:')) {
    final w = (await app.stock!.warehouses()).where((e) => e['id'] == id);
    return w.isEmpty ? 'Warehouse' : 'Warehouse ${w.first['name']}';
  }
  if (key.startsWith('l:')) {
    final l = (await app.stock!.internalLocations()).where((e) => e['id'] == id);
    return l.isEmpty ? 'Location' : '${l.first['complete_name']}';
  }
  return 'All warehouses';
}

class _CategoryField extends StatelessWidget {
  final AppState app;
  final int? value;
  final ValueChanged<int?> onChanged;
  const _CategoryField(this.app, this.value, this.onChanged);
  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: app.stock!.categories(),
        initialData: app.stock!.cachedCategories,
        builder: (c, snap) {
          final cats = snap.data ?? const <SRec>[];
          return DropdownButtonFormField<int>(
            key: ValueKey('cat|$value|${cats.length}'),
            initialValue: cats.any((e) => e['id'] == value) ? value : -1,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Category'),
            items: [
              const DropdownMenuItem(value: -1, child: Text('All categories')),
              for (final k in cats)
                DropdownMenuItem(value: k['id'] as int, child: Text('${k['complete_name']}', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => onChanged(v == null || v < 0 ? null : v),
          );
        },
      );
}

Future<String> _categoryLabel(AppState app, int? id) async {
  if (id == null) return 'All categories';
  final k = (await app.stock!.categories()).where((e) => e['id'] == id);
  return k.isEmpty ? '' : '${k.first['complete_name']}';
}

const _showChoices = <(String, String)>[
  ('all', 'All products'),
  ('instock', 'In stock'),
  ('zero', 'Zero stock'),
  ('negative', 'Negative stock'),
  ('incoming', 'Incoming'),
  ('outgoing', 'Outgoing'),
];

Widget _showField(String value, ValueChanged<String> on) => DropdownButtonFormField<String>(
      key: ValueKey('show|$value'),
      initialValue: value,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Show'),
      items: [for (final (v, t) in _showChoices) DropdownMenuItem(value: v, child: Text(t))],
      onChanged: (v) => on(v ?? 'all'),
    );

String _showLabel(String v) => _showChoices.firstWhere((e) => e.$1 == v, orElse: () => _showChoices.first).$2;

/// Opens the product page for a typed / scanned barcode, item code or packaging barcode.
/// Returns false when nothing matches exactly.
Future<bool> openByCode(BuildContext context, AppState app, String code) async {
  final res = await run(context, () => app.stock!.findByCode(code), title: 'Find product');
  if (res == null || res.$1 == null || !context.mounted) return false;
  await Navigator.push(context, MaterialPageRoute(builder: (_) => ProductStockPage(app, res.$1!.id, packaging: res.$2)));
  return true;
}

// ================================================================== Stock (one main-menu item)
/// The Stock menu item: every stock screen is a tab here, never in the main menu.
/// Tabs are built when first opened and kept, so switching back keeps filters and results.
class StockHomePage extends StatefulWidget {
  final AppState app;
  const StockHomePage(this.app, {super.key});
  @override
  State<StockHomePage> createState() => _StockHomePageState();
}

class _StockHomePageState extends State<StockHomePage> with SingleTickerProviderStateMixin {
  // Phase 2 tabs (Dashboard, Valuation, Aging, Reordering) show only the user's own stock
  static const titles = ['Dashboard', 'Products', 'Stock overview', 'Stock ledger', 'Receipts & transfers', 'Valuation', 'Aging', 'Reordering', 'Adjustments'];
  late final TabController tabs = TabController(length: titles.length, vsync: this)..addListener(_changed);
  final Set<int> _opened = {0};
  late final StockNumbers numbers = StockNumbers(widget.app);

  void _changed() {
    if (!tabs.indexIsChanging && mounted) setState(() => _opened.add(tabs.index));
  }

  @override
  void dispose() {
    tabs.dispose();
    numbers.dispose();
    super.dispose();
  }

  void _goTab(int k) => tabs.animateTo(const [5, 6, 7][k - 1]);

  Widget _page(int i) => switch (i) {
        0 => StockDashboardPage(numbers, _goTab),
        1 => StockProductsPage(widget.app),
        2 => StockOverviewPage(widget.app),
        3 => StockLedgerPage(widget.app),
        4 => StockTransfersPage(widget.app),
        5 => StockValuationPage(numbers),
        6 => StockAgingPage(numbers),
        7 => StockReorderPage(numbers),
        _ => StockAdjustPage(widget.app),
      };

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Material(
          color: Colors.white,
          child: TabBar(
            controller: tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [for (final t in titles) Tab(text: t)],
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: IndexedStack(index: tabs.index, children: [
            for (var i = 0; i < titles.length; i++) _opened.contains(i) ? _page(i) : const SizedBox.shrink(),
          ]),
        ),
      ]);
}

// ================================================================== Products
class StockProductsPage extends StatefulWidget {
  final AppState app;
  const StockProductsPage(this.app, {super.key});
  @override
  State<StockProductsPage> createState() => _StockProductsPageState();
}

class _StockProductsPageState extends State<StockProductsPage> {
  AppState get app => widget.app;
  final search = TextEditingController();
  String scope = 'all', show = 'all';
  int? categ;
  int offset = 0, count = 0;
  static const pageSize = 50;
  List<StockProduct> items = [];
  bool loading = false;
  String? error;
  DateTime? at;
  int _req = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> _load({bool first = true}) async {
    if (first) offset = 0;
    final my = ++_req;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final (list, n) = await app.stock!.products(_scopeOf(app, scope),
          text: search.text, categId: categ, show: show, offset: offset, limit: pageSize, images: !isWide(context));
      if (!mounted || my != _req) return;
      setState(() {
        items = list;
        count = n;
        at = DateTime.now();
      });
    } catch (e) {
      if (mounted && my == _req) setState(() => error = '$e');
    } finally {
      if (mounted && my == _req) setState(() => loading = false);
    }
  }

  Future<void> _submitted(String v) async {
    if (v.trim().isEmpty) return _load();
    // a scanner types the barcode and presses Enter: open that product straight away
    final (p, _) = await app.stock!.findByCode(v).catchError((_) => (null, null));
    if (!mounted) return;
    if (p != null) {
      await openByCode(context, app, v);
      search.clear();
      return;
    }
    await _load();
  }

  Future<ExportTable> _export() async {
    final all = await app.stock!.allProducts(_scopeOf(app, scope), text: search.text, categId: categ, show: show);
    return ExportTable(
      'Products',
      [
        ('Warehouse', await _scopeLabel(app, scope)),
        ('Category', await _categoryLabel(app, categ)),
        ('Show', _showLabel(show)),
        if (search.text.trim().isNotEmpty) ('Search', search.text.trim()),
      ],
      ['Product', 'UoM', 'Barcode', 'Category', 'On hand', 'Available', 'Reserved', 'Incoming', 'Forecast', 'Cost', 'Sales price', 'Status'],
      [
        for (final p in all)
          [p.name, p.uom, p.barcode, p.category, p.onHand, p.available, p.reserved, p.incoming, p.forecast, p.cost, p.price, p.status]
      ],
      numeric: {4, 5, 6, 7, 8, 9, 10},
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final filters = [
      Row(children: [
        Expanded(
          child: TextField(
            controller: search,
            decoration: const InputDecoration(hintText: 'Search name, item code or barcode (or scan)', prefixIcon: Icon(Icons.search)),
            onSubmitted: _submitted,
          ),
        ),
        if (plat.isAndroid) ...[
          const SizedBox(width: 6),
          FilledButton.icon(
              onPressed: () async {
                final code = await scanWithCamera(context);
                if (code == null || !context.mounted) return;
                if (!await openByCode(context, app, code) && context.mounted) {
                  toast(context, 'No product with barcode $code');
                }
              },
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan')),
        ],
        const SizedBox(width: 6),
        OutlinedButton(onPressed: _load, child: const Text('Search')),
      ]),
      const SizedBox(height: 8),
      if (wide)
        Row(children: [
          Expanded(child: _ScopeField(app, scope, (v) {
            scope = v;
            _load();
          })),
          const SizedBox(width: 8),
          Expanded(child: _CategoryField(app, categ, (v) {
            categ = v;
            _load();
          })),
          const SizedBox(width: 8),
          SizedBox(width: 180, child: _showField(show, (v) {
            show = v;
            _load();
          })),
          const SizedBox(width: 8),
          ExportButtons(_export, app.cfg.print, str(app.cfg['company_name'])),
        ])
      else
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Filters & export'),
          children: [
            _ScopeField(app, scope, (v) {
              scope = v;
              _load();
            }),
            const SizedBox(height: 6),
            _CategoryField(app, categ, (v) {
              categ = v;
              _load();
            }),
            const SizedBox(height: 6),
            _showField(show, (v) {
              show = v;
              _load();
            }),
            const SizedBox(height: 6),
            ExportButtons(_export, app.cfg.print, str(app.cfg['company_name'])),
          ],
        ),
      const SizedBox(height: 6),
    ];
    Widget body;
    if (error != null) {
      body = _errorBox(error!, _load);
    } else if (loading && items.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else if (wide) {
      body = SimpleTable(const [
        TCol('Product', flex: 5),
        TCol('UoM', flex: 2),
        TCol('Barcode', flex: 3),
        TCol('Category', flex: 3),
        TCol('On hand', flex: 2, right: true),
        TCol('Available', flex: 2, right: true),
        TCol('Reserved', flex: 2, right: true),
        TCol('Incoming', flex: 2, right: true),
        TCol('Forecast', flex: 2, right: true),
        TCol('Cost', flex: 2, right: true),
        TCol('Price', flex: 2, right: true),
        TCol('Status', flex: 2),
      ], [
        for (final p in items)
          [p.name, p.uom, p.barcode, p.category, _qu(p.onHand, p.uom), _qu(p.available, p.uom), _qu(p.reserved, p.uom),
            _qu(p.incoming, p.uom), _qu(p.forecast, p.uom), _money.format(p.cost), _money.format(p.price), p.status]
      ], colors: [for (final p in items) _statusColor(p.status)], onTap: (i) => _open(items[i]));
    } else {
      body = items.isEmpty
          ? const Center(child: Text('Nothing found', style: TextStyle(color: Brand.muted)))
          : ListView.separated(
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 6),
              itemBuilder: (c, i) {
                final p = items[i];
                return Card(
                  color: _statusColor(p.status) ?? Colors.white,
                  child: ListTile(
                    leading: _thumb(p.image),
                    title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text('UoM ${p.uom} · ${p.barcode.isEmpty ? p.category : p.barcode} · ${p.status}', style: subStyle),
                    trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Text(_qu(p.onHand, p.uom), style: const TextStyle(fontWeight: FontWeight.bold, fontFeatures: tabular)),
                      Text('free ${_qu(p.available, p.uom)}', style: subStyle),
                    ]),
                    onTap: () => _open(p),
                  ),
                );
              });
    }
    final pager = Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(children: [
        Expanded(
            child: Text(
                count == 0 ? '' : 'Showing ${offset + 1}–${offset + items.length} of $count · tap a product to open it',
                style: subStyle)),
        if (wide) _freshness(at, _load),
        IconButton(
            tooltip: 'Previous',
            onPressed: offset == 0 || loading
                ? null
                : () {
                    offset = (offset - pageSize).clamp(0, count);
                    _load(first: false);
                  },
            icon: const Icon(Icons.chevron_left)),
        IconButton(
            tooltip: 'Next',
            onPressed: offset + pageSize >= count || loading
                ? null
                : () {
                    offset += pageSize;
                    _load(first: false);
                  },
            icon: const Icon(Icons.chevron_right)),
      ]),
    );
    return topAndBody(context, filters, Column(children: [Expanded(child: body), pager]));
  }

  Future<void> _open(StockProduct p) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ProductStockPage(app, p.id)));
  }
}

// ================================================================== Product page
class ProductStockPage extends StatefulWidget {
  final AppState app;
  final int productId;
  final SRec? packaging; // scanned bag / outer / carton barcode
  const ProductStockPage(this.app, this.productId, {this.packaging, super.key});
  @override
  State<ProductStockPage> createState() => _ProductStockPageState();
}

class _ProductStockPageState extends State<ProductStockPage> {
  AppState get app => widget.app;
  StockProduct? p;
  List<Quant> quants = [];
  List<SRec> packs = [];
  List<LedgerLine> moves = [];
  String? error;
  bool loading = true;
  DateTime? at;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final s = app.stock!;
      final r = await Future.wait([s.product(widget.productId), s.quants(widget.productId), s.packagings(widget.productId),
        s.recentMoves(widget.productId)]);
      if (!mounted) return;
      setState(() {
        p = r[0] as StockProduct?;
        quants = r[1] as List<Quant>;
        packs = r[2] as List<SRec>;
        moves = r[3] as List<LedgerLine>;
        at = DateTime.now();
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget _header(StockProduct p) {
    final scanned = widget.packaging;
    final info = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(p.name, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
      Text([if (p.barcode.isNotEmpty) 'Barcode ${p.barcode}', p.category].where((e) => e.isNotEmpty).join(' · '), style: subStyle),
      const SizedBox(height: 4),
      statusChip('Unit of measure: ${p.uom.isEmpty ? '—' : p.uom}', Brand.blueTint),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 4, children: [
        statusChip(p.status, _statusColor(p.status) ?? Brand.green),
        if (scanned != null) statusChip('Scanned: ${scanned['name']} = ${_qu(numOf(scanned['qty']), p.uom)}', Brand.newBlue),
        for (final k in packs)
          statusChip('${k['name']}: ${_qu(numOf(k['qty']), p.uom)}${str(k['barcode']).isEmpty ? '' : ' · ${k['barcode']}'}', Brand.grey),
      ]),
    ]);
    final kpis = [
      _Kpi('On hand', _q(p.onHand), unit: p.uom),
      _Kpi('Available', _q(p.available), unit: p.uom),
      _Kpi('Reserved', _q(p.reserved), unit: p.uom),
      _Kpi('Incoming', _q(p.incoming), unit: p.uom),
      _Kpi('Forecast', _q(p.forecast), unit: p.uom, color: p.forecast < 0 ? Brand.red : null),
      _Kpi('Value at cost', _money.format(p.value), sub: 'cost ${_money.format(p.cost)} per ${p.uom}'),
    ];
    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [_thumb(p.image, size: 64), const SizedBox(width: 12), Expanded(child: info)]),
        const SizedBox(height: 10),
        _kpiRow(context, kpis),
      ]),
    );
  }

  Widget _locations(String u) {
    final tq = quants.fold<double>(0, (a, q) => a + q.qty), tr = quants.fold<double>(0, (a, q) => a + q.reserved);
    return SimpleTable(const [
      TCol('Warehouse', flex: 3),
      TCol('Location', flex: 4),
      TCol('On hand', flex: 2, right: true),
      TCol('Reserved', flex: 2, right: true),
      TCol('Available', flex: 2, right: true),
    ], [
      for (final q in quants) [q.warehouse, q.location, _qu(q.qty, u), _qu(q.reserved, u), _qu(q.available, u)],
      if (quants.isNotEmpty) ['', 'Total', _qu(tq, u), _qu(tr, u), _qu(tq - tr, u)],
    ], colors: [
      for (final q in quants) q.qty < 0 ? const Color(0xFFFFE0E0) : null,
      if (quants.isNotEmpty) const Color(0xFFF3F5F9),
    ]);
  }

  Widget _timeline(String u) => moves.isEmpty
      ? const Center(child: Text('No done movements yet', style: TextStyle(color: Brand.muted)))
      : ListView.separated(
          itemCount: moves.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (c, i) {
            final m = moves[i];
            final inQ = m.qtyIn > 0, outQ = m.qtyOut > 0;
            final label = inQ ? '+${_qu(m.qtyIn, u)}' : (outQ ? '−${_qu(m.qtyOut, u)}' : '⇄');
            final col = inQ ? Brand.green : (outQ ? const Color(0xFFFFE0E0) : Brand.newBlue);
            return ListTile(
              dense: true,
              leading: Container(
                width: 96,
                padding: const EdgeInsets.symmetric(vertical: 6),
                decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(8)),
                child: Text(label, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, fontFeatures: tabular)),
              ),
              title: Text('${m.type}  ${m.reference}', style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('${fmtDt(m.date)} · ${m.from} → ${m.to}${m.user.isEmpty ? '' : ' · ${m.user}'}${m.lot.isEmpty ? '' : ' · Lot ${m.lot}'}',
                  style: subStyle),
            );
          });

  @override
  Widget build(BuildContext context) {
    final prod = p;
    Widget body;
    if (error != null) {
      body = _errorBox(error!, _load);
    } else if (prod == null) {
      body = loading ? const Center(child: CircularProgressIndicator()) : const Center(child: Text('Product not found'));
    } else {
      final tabs = DefaultTabController(
        length: 2,
        child: Column(children: [
          const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [Tab(text: 'Stock by location'), Tab(text: 'Movements')]),
          const SizedBox(height: 8),
          Expanded(child: TabBarView(children: [_locations(prod.uom), Card(child: _timeline(prod.uom))])),
        ]),
      );
      body = Padding(
        padding: const EdgeInsets.all(12),
        child: topAndBody(context, [_header(prod), const SizedBox(height: 8)], tabs),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(prod?.name ?? 'Product'),
        actions: [
          if (prod != null)
            TextButton.icon(
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => Scaffold(
                            appBar: AppBar(title: const Text('Stock ledger')),
                            body: Padding(padding: const EdgeInsets.all(12), child: StockLedgerPage(app, product: prod))))),
                icon: const Icon(Icons.receipt_long),
                label: const Text('Stock ledger')),
          if (isWide(context)) _freshness(at, _load) else IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: body,
    );
  }
}

// ================================================================== Stock overview (report)
class StockOverviewPage extends StatefulWidget {
  final AppState app;
  const StockOverviewPage(this.app, {super.key});
  @override
  State<StockOverviewPage> createState() => _StockOverviewPageState();
}

class _StockOverviewPageState extends State<StockOverviewPage> {
  AppState get app => widget.app;
  final search = TextEditingController();
  String scope = 'all', show = 'instock';
  int? categ;
  List<StockProduct> all = [];
  bool loading = false;
  String? error;
  DateTime? at;
  int sortCol = 1;
  bool asc = true;
  int page = 0;
  static const pageSize = 100;
  int _req = 0;

  static const cols = ['Category', 'Product', 'UoM', 'On hand', 'Reserved', 'Available', 'Incoming', 'Outgoing', 'Forecast', 'Value at cost'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final my = ++_req;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final r = await app.stock!.allProducts(_scopeOf(app, scope), text: search.text, categId: categ, show: show, order: 'categ_id, name');
      if (!mounted || my != _req) return;
      setState(() {
        all = r;
        page = 0;
        at = DateTime.now();
        _sort();
      });
    } catch (e) {
      if (mounted && my == _req) setState(() => error = '$e');
    } finally {
      if (mounted && my == _req) setState(() => loading = false);
    }
  }

  List<Object> _row(StockProduct p) =>
      [p.category, p.name, p.uom, p.onHand, p.reserved, p.available, p.incoming, p.outgoing, p.forecast, p.value];

  void _sort() {
    int cmp(StockProduct a, StockProduct b) {
      final x = _row(a)[sortCol], y = _row(b)[sortCol];
      final r = (x is double && y is double) ? x.compareTo(y) : '$x'.toLowerCase().compareTo('$y'.toLowerCase());
      return asc ? r : -r;
    }

    all.sort(cmp);
  }

  double _sum(double Function(StockProduct) f) => all.fold(0.0, (a, p) => a + f(p));

  /// Totals add different units together (Kg + Pc + Bag): say so, or name the one unit.
  String _unitsNote() {
    final u = all.map((p) => p.uom).toSet();
    return u.length == 1 ? u.first : (u.isEmpty ? '' : 'mixed units (${u.length})');
  }

  Future<ExportTable> _export() async => ExportTable(
        'Stock overview',
        [
          ('Warehouse', await _scopeLabel(app, scope)),
          ('Category', await _categoryLabel(app, categ)),
          ('Show', _showLabel(show)),
          if (search.text.trim().isNotEmpty) ('Search', search.text.trim()),
          ('Sorted by', '${cols[sortCol]} ${asc ? '↑' : '↓'}'),
        ],
        cols,
        [for (final p in all) _row(p)],
        numeric: {3, 4, 5, 6, 7, 8, 9},
        total: ['Total', '${all.length} products', '', _sum((p) => p.onHand), _sum((p) => p.reserved), _sum((p) => p.available),
          _sum((p) => p.incoming), _sum((p) => p.outgoing), _sum((p) => p.forecast), _sum((p) => p.value)],
      );

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final filterWidgets = [
      _ScopeField(app, scope, (v) {
        scope = v;
        _load();
      }),
      _CategoryField(app, categ, (v) {
        categ = v;
        _load();
      }),
      _showField(show, (v) {
        show = v;
        _load();
      }),
      TextField(
          controller: search,
          decoration: const InputDecoration(labelText: 'Search', prefixIcon: Icon(Icons.search)),
          onSubmitted: (_) => _load()),
    ];
    final top = <Widget>[
      if (wide)
        Row(children: [for (final w in filterWidgets) Expanded(child: Padding(padding: const EdgeInsets.only(right: 8), child: w))])
      else
        ExpansionTile(tilePadding: EdgeInsets.zero, title: const Text('Filters'), children: [
          for (final w in filterWidgets) Padding(padding: const EdgeInsets.only(bottom: 6), child: w),
        ]),
      const SizedBox(height: 8),
      if (!loading && error == null)
        _kpiRow(context, [
          _Kpi('Products', '${all.length}'),
          _Kpi('On hand', _q(_sum((p) => p.onHand)), sub: _unitsNote()),
          _Kpi('Reserved', _q(_sum((p) => p.reserved)), sub: _unitsNote()),
          _Kpi('Incoming', _q(_sum((p) => p.incoming)), sub: _unitsNote()),
          _Kpi('Value at cost', _money.format(_sum((p) => p.value))),
        ]),
      const SizedBox(height: 8),
      Row(children: [
        ExportButtons(_export, app.cfg.print, str(app.cfg['company_name'])),
        const Spacer(),
        if (wide) _freshness(at, _load),
      ]),
      const SizedBox(height: 6),
    ];
    Widget body;
    if (error != null) {
      body = _errorBox(error!, _load);
    } else if (loading) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final pages = (all.length / pageSize).ceil();
      final slice = all.skip(page * pageSize).take(pageSize).toList();
      final shown = wide ? [0, 1, 2, 3, 4, 5, 6, 7, 8, 9] : [1, 2, 3, 5];
      body = Column(children: [
        // sort: tap a column name
        SizedBox(
          height: 36,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            const Center(child: Text('Sort by: ', style: subStyle)),
            for (final i in shown)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: ChoiceChip(
                  label: Text('${cols[i]}${sortCol == i ? (asc ? ' ↑' : ' ↓') : ''}'),
                  selected: sortCol == i,
                  onSelected: (_) => setState(() {
                    asc = sortCol == i ? !asc : i < 3;
                    sortCol = i;
                    page = 0;
                    _sort();
                  }),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: SimpleTable(
            [for (final i in shown) TCol(cols[i], flex: i == 1 ? 5 : (i == 0 ? 3 : 2), right: i >= 3)],
            [
              for (final p in slice)
                [for (final i in shown) i == 9 ? _money.format(p.value) : (i >= 3 ? _qu(_row(p)[i] as double, p.uom) : '${_row(p)[i]}')]
            ],
            colors: [for (final p in slice) _statusColor(p.status)],
            onTap: (i) => Navigator.push(context, MaterialPageRoute(builder: (_) => ProductStockPage(app, slice[i].id))),
          ),
        ),
        Row(children: [
          Expanded(child: Text(all.isEmpty ? '' : 'Page ${page + 1} of $pages · ${all.length} products', style: subStyle)),
          IconButton(onPressed: page == 0 ? null : () => setState(() => page--), icon: const Icon(Icons.chevron_left)),
          IconButton(onPressed: page + 1 >= pages ? null : () => setState(() => page++), icon: const Icon(Icons.chevron_right)),
        ]),
      ]);
    }
    return topAndBody(context, top, body);
  }
}

// ================================================================== Stock ledger
class StockLedgerPage extends StatefulWidget {
  final AppState app;
  final StockProduct? product;
  const StockLedgerPage(this.app, {this.product, super.key});
  @override
  State<StockLedgerPage> createState() => _StockLedgerPageState();
}

class _StockLedgerPageState extends State<StockLedgerPage> {
  AppState get app => widget.app;
  StockProduct? product;
  String scope = 'all';
  DateTime from = DateTime(DateTime.now().year, DateTime.now().month, 1), to = DateTime.now();
  double opening = 0;
  List<LedgerLine> lines = [];
  bool loading = false, loaded = false;
  String? error;

  @override
  void initState() {
    super.initState();
    product = widget.product;
    if (product != null) WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _pick() async {
    final p = await showDialog<StockProduct>(context: context, builder: (_) => _StockProductPicker(app));
    if (p == null) return;
    setState(() => product = p);
    await _load();
  }

  Future<void> _load() async {
    final p = product;
    if (p == null) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final (o, l) = await app.stock!.ledger(p.id, _scopeOf(app, scope), from, to);
      if (!mounted) return;
      setState(() {
        opening = o;
        lines = l;
        loaded = true;
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  double get _in => lines.fold(0.0, (a, l) => a + l.qtyIn);
  double get _out => lines.fold(0.0, (a, l) => a + l.qtyOut);

  Future<ExportTable?> _export() async {
    final p = product;
    if (p == null) return null;
    return ExportTable(
      'Stock ledger',
      [
        ('Product', p.name),
        ('Warehouse / location', await _scopeLabel(app, scope)),
        ('Period', '${fmtDate(from)} to ${fmtDate(to)}'),
        ('Opening', '${_q(opening)} ${p.uom}'),
        ('Closing', '${_q(opening + _in - _out)} ${p.uom}'),
      ],
      ['Date', 'Reference', 'Type', 'From', 'To', 'In (${p.uom})', 'Out (${p.uom})', 'Balance (${p.uom})', 'Lot', 'User'],
      [
        ['', 'Opening balance', '', '', '', null, null, opening, '', ''],
        for (final l in lines) [fmtDt(l.date), l.reference, l.type, l.from, l.to, l.qtyIn, l.qtyOut, l.balance, l.lot, l.user],
      ],
      numeric: {5, 6, 7},
      total: ['', 'Total', '', '', '', _in, _out, opening + _in - _out, '', ''],
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final p = product;
    final pickBtn = OutlinedButton.icon(
        onPressed: _pick, icon: const Icon(Icons.search), label: Text(p == null ? 'Choose product…' : '${p.name} (${p.uom})', overflow: TextOverflow.ellipsis));
    final scopeF = _ScopeField(app, scope, (v) {
      scope = v;
      _load();
    });
    final fromF = DateField('From', from, (d) {
      setState(() => from = d);
      _load();
    });
    final toF = DateField('To', to, (d) {
      setState(() => to = d);
      _load();
    });
    final top = <Widget>[
      if (wide)
        Row(children: [
          Expanded(flex: 3, child: pickBtn),
          const SizedBox(width: 8),
          Expanded(flex: 3, child: scopeF),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: fromF),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: toF),
          const SizedBox(width: 8),
          ExportButtons(_export, app.cfg.print, str(app.cfg['company_name'])),
        ])
      else ...[
        pickBtn,
        const SizedBox(height: 6),
        scopeF,
        const SizedBox(height: 6),
        Row(children: [Expanded(child: fromF), const SizedBox(width: 6), Expanded(child: toF)]),
        const SizedBox(height: 6),
        ExportButtons(_export, app.cfg.print, str(app.cfg['company_name'])),
      ],
      const SizedBox(height: 8),
    ];
    Widget body;
    if (p == null) {
      body = const Center(child: Text('Choose a product to see every stock movement with its running balance.', style: TextStyle(color: Brand.muted)));
    } else if (error != null) {
      body = _errorBox(error!, _load);
    } else if (loading || !loaded) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final closing = opening + _in - _out;
      final u = p.uom;
      final colsW = [
        TCol('Date', flex: 3),
        TCol('Reference', flex: 3),
        TCol('Type', flex: 2),
        TCol('From', flex: 3),
        TCol('To', flex: 3),
        TCol('In ($u)', flex: 2, right: true),
        TCol('Out ($u)', flex: 2, right: true),
        TCol('Balance ($u)', flex: 2, right: true),
        TCol('User', flex: 2),
      ];
      final colsN = [TCol('Date / reference', flex: 5), TCol('In ($u)', flex: 2, right: true), TCol('Out ($u)', flex: 2, right: true), TCol('Bal. ($u)', flex: 2, right: true)];
      String z(double v) => v == 0 ? '' : _q(v);
      body = Column(children: [
        Expanded(
          child: SimpleTable(
            wide ? colsW : colsN,
            [
              if (wide) ['${fmtDate(from)} 00:00', 'Opening balance', '', '', '', '', '', _q(opening), ''] else ['Opening balance', '', '', _q(opening)],
              for (final l in lines)
                if (wide)
                  [fmtDt(l.date), l.reference, l.type, l.from, l.to, z(l.qtyIn), z(l.qtyOut), _q(l.balance), l.user]
                else
                  ['${fmtDt(l.date)}\n${l.type} ${l.reference}', z(l.qtyIn), z(l.qtyOut), _q(l.balance)],
            ],
            colors: [const Color(0xFFF3F5F9), for (final l in lines) l.balance < 0 ? const Color(0xFFFFE0E0) : null],
          ),
        ),
        const SizedBox(height: 6),
        Panel(
          child: Row(children: [
            Expanded(
                child: Text('Opening ${_qu(opening, u)} · In ${_qu(_in, u)} · Out ${_qu(_out, u)}', style: const TextStyle(fontWeight: FontWeight.w600))),
            Text('Closing ${_qu(closing, u)}', style: const TextStyle(fontWeight: FontWeight.bold)),
          ]),
        ),
        if (wide)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('Only done movements are counted, so the closing balance on today\'s date matches Odoo\'s on-hand for the same location. '
                'Moves between two locations inside the chosen warehouse are left out.', style: subStyle),
          ),
      ]);
    }
    return topAndBody(context, top, body);
  }
}

class _StockProductPicker extends StatefulWidget {
  final AppState app;
  const _StockProductPicker(this.app);
  @override
  State<_StockProductPicker> createState() => _StockProductPickerState();
}

class _StockProductPickerState extends State<_StockProductPicker> {
  final ctrl = TextEditingController();
  List<StockProduct> items = [];
  int _req = 0;

  @override
  void initState() {
    super.initState();
    _filter();
  }

  @override
  void dispose() {
    ctrl.dispose();
    super.dispose();
  }

  Future<void> _filter() async {
    final my = ++_req;
    try {
      final (r, _) = await widget.app.stock!.products(const StockScope(), text: ctrl.text, limit: 40);
      if (mounted && my == _req) setState(() => items = r);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Choose product'),
        content: SizedBox(
          width: 620,
          height: 460,
          child: Column(children: [
            Row(children: [
              Expanded(
                child: TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: const InputDecoration(hintText: 'Name, item code or barcode', prefixIcon: Icon(Icons.search)),
                  onChanged: (_) => _filter(),
                  onSubmitted: (_) {
                    if (items.isNotEmpty) Navigator.pop(context, items.first);
                  },
                ),
              ),
              if (plat.isAndroid)
                IconButton(
                    icon: const Icon(Icons.qr_code_scanner),
                    onPressed: () async {
                      final code = await scanWithCamera(context);
                      if (code != null) {
                        ctrl.text = code;
                        await _filter();
                      }
                    }),
            ]),
            const SizedBox(height: 8),
            Expanded(
              child: SimpleTable(const [TCol('Product', flex: 6), TCol('On hand', flex: 2, right: true), TCol('UoM', flex: 2)],
                  [for (final p in items) [p.name, _qu(p.onHand, p.uom), p.uom]], onTap: (i) => Navigator.pop(context, items[i])),
            ),
          ]),
        ),
        actions: [OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
      );
}

// ================================================================== Receipts & transfers
class StockTransfersPage extends StatefulWidget {
  final AppState app;
  const StockTransfersPage(this.app, {super.key});
  @override
  State<StockTransfersPage> createState() => _StockTransfersPageState();
}

class _StockTransfersPageState extends State<StockTransfersPage> {
  AppState get app => widget.app;
  String type = 'all', when = 'week';
  int? warehouse;
  List<OpenTransfer> all = [];
  bool loading = false;
  String? error;
  DateTime? at;

  static const types = <(String, String)>[('all', 'All types'), ('incoming', 'Receipts'), ('internal', 'Transfers'), ('outgoing', 'Deliveries')];
  static const whens = <(String, String)>[('overdue', 'Overdue'), ('today', 'Up to today'), ('week', 'Next 7 days'), ('open', 'All open')];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final r = await app.stock!.openTransfers(warehouseId: warehouse);
      if (!mounted) return;
      setState(() {
        all = r;
        at = DateTime.now();
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  List<OpenTransfer> get shown {
    final today = DateTime.now();
    final endToday = DateTime(today.year, today.month, today.day, 23, 59, 59);
    return all.where((t) {
      if (type != 'all' && t.code != type) return false;
      final s = t.scheduled;
      return switch (when) {
        'overdue' => t.overdue,
        'today' => s == null || !s.isAfter(endToday),
        'week' => s == null || !s.isAfter(endToday.add(const Duration(days: 7))),
        _ => true,
      };
    }).toList();
  }

  String _due(OpenTransfer t) {
    final s = t.scheduled;
    if (s == null) return '';
    final d = dateOnly(s).difference(dateOnly(DateTime.now())).inDays;
    if (d < 0) return '${-d} day${d == -1 ? '' : 's'} late';
    if (d == 0) return t.overdue ? 'Late today' : 'Today';
    if (d == 1) return 'Tomorrow';
    return 'in $d days';
  }

  Color? _color(OpenTransfer t) {
    if (t.overdue) return const Color(0xFFFFE0E0);
    final s = t.scheduled;
    if (s != null && dateOnly(s) == dateOnly(DateTime.now())) return Brand.yellow;
    return null;
  }

  String _route(OpenTransfer t) => t.code == 'incoming' && t.partner.isNotEmpty ? t.partner : '${t.from} → ${t.to}';

  Future<ExportTable> _export() async => ExportTable(
        'Receipts and transfers',
        [
          ('Type', types.firstWhere((e) => e.$1 == type).$2),
          ('When', whens.firstWhere((e) => e.$1 == when).$2),
          ('Warehouse', warehouse == null ? 'All warehouses' : await _scopeLabel(app, 'w:$warehouse')),
        ],
        ['Reference', 'Type', 'Partner / route', 'Scheduled', 'Due', 'Lines', 'Status', 'Source document'],
        [
          for (final t in shown)
            [t.name, t.typeLabel, _route(t), fmtDt(t.r['scheduled_date']), _due(t), t.lines, pickingStateLabel[t.state] ?? t.state, str(t.r['origin'])]
        ],
        numeric: {5},
      );

  Future<void> _openLines(OpenTransfer t) async {
    final lines = await run(context, () => app.stock!.transferLines(t.id), title: t.name);
    if (lines == null || !mounted) return;
    await showDialog(
        context: context,
        builder: (c) => AlertDialog(
              title: Text('${t.typeLabel} ${t.name}'),
              content: SizedBox(
                width: 600,
                height: 420,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${_route(t)}\nScheduled ${fmtDt(t.r['scheduled_date'])} · ${pickingStateLabel[t.state] ?? t.state}', style: subStyle),
                  const SizedBox(height: 8),
                  Expanded(
                    child: SimpleTable(const [
                      TCol('Product', flex: 5),
                      TCol('Demand', flex: 2, right: true),
                      TCol('Reserved / done', flex: 2, right: true),
                      TCol('UoM', flex: 2),
                    ], [
                      for (final l in lines)
                        [m2oName(l['product_id']), _qu(numOf(l['product_uom_qty']), m2oName(l['product_uom'])),
                          _qu(numOf(l['quantity']), m2oName(l['product_uom'])), m2oName(l['product_uom'])]
                    ]),
                  ),
                ]),
              ),
              actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
            ));
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    int n(String code, {bool late = false}) => all.where((t) => t.code == code && (!late || t.overdue)).length;
    final list = shown;
    final whF = FutureBuilder(
      future: app.stock!.warehouses(),
      initialData: app.stock!.cachedWarehouses,
      builder: (c, snap) {
        final wh = snap.data ?? const <SRec>[];
        return DropdownButtonFormField<int>(
          key: ValueKey('wh|$warehouse|${wh.length}'),
          initialValue: warehouse ?? -1,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Warehouse'),
          items: [
            const DropdownMenuItem(value: -1, child: Text('All warehouses')),
            for (final w in wh) DropdownMenuItem(value: w['id'] as int, child: Text('${w['name']}')),
          ],
          onChanged: (v) {
            warehouse = v == null || v < 0 ? null : v;
            _load();
          },
        );
      },
    );
    DropdownButtonFormField<String> dd(String label, String value, List<(String, String)> items, ValueChanged<String> on) =>
        DropdownButtonFormField<String>(
          key: ValueKey('$label|$value'),
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          items: [for (final (v, t) in items) DropdownMenuItem(value: v, child: Text(t))],
          onChanged: (v) => on(v ?? value),
        );
    final typeF = dd('Type', type, types, (v) => setState(() => type = v));
    final whenF = dd('When', when, whens, (v) => setState(() => when = v));
    final top = <Widget>[
      if (!loading && error == null)
        _kpiRow(context, [
          _Kpi('Receipts open', '${n('incoming')}'),
          _Kpi('Receipts overdue', '${n('incoming', late: true)}', color: n('incoming', late: true) > 0 ? Brand.red : null),
          _Kpi('Transfers open', '${n('internal')}'),
          _Kpi('Transfers overdue', '${n('internal', late: true)}', color: n('internal', late: true) > 0 ? Brand.red : null),
        ]),
      const SizedBox(height: 8),
      if (wide)
        Row(children: [
          Expanded(child: typeF),
          const SizedBox(width: 8),
          Expanded(child: whenF),
          const SizedBox(width: 8),
          Expanded(child: whF),
          const SizedBox(width: 8),
          ExportButtons(_export, app.cfg.print, str(app.cfg['company_name'])),
          _freshness(at, _load),
        ])
      else ...[
        Row(children: [Expanded(child: typeF), const SizedBox(width: 6), Expanded(child: whenF)]),
        const SizedBox(height: 6),
        whF,
        const SizedBox(height: 6),
        ExportButtons(_export, app.cfg.print, str(app.cfg['company_name'])),
      ],
      const SizedBox(height: 8),
    ];
    Widget body;
    if (error != null) {
      body = _errorBox(error!, _load);
    } else if (loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (wide) {
      body = SimpleTable(const [
        TCol('Reference', flex: 3),
        TCol('Type', flex: 2),
        TCol('Partner / route', flex: 5),
        TCol('Scheduled', flex: 3),
        TCol('Due', flex: 2),
        TCol('Lines', right: true),
        TCol('Status', flex: 2),
      ], [
        for (final t in list) [t.name, t.typeLabel, _route(t), fmtDt(t.r['scheduled_date']), _due(t), '${t.lines}', pickingStateLabel[t.state] ?? t.state]
      ], colors: [for (final t in list) _color(t)], onTap: (i) => _openLines(list[i]));
    } else {
      body = SimpleTable(const [TCol('Transfer', flex: 5), TCol('Due', flex: 3)], [
        for (final t in list) ['${t.name}\n${_route(t)}', '${_due(t)}\n${pickingStateLabel[t.state] ?? t.state}']
      ], colors: [for (final t in list) _color(t)], onTap: (i) => _openLines(list[i]));
    }
    return topAndBody(context, top, body);
  }
}
