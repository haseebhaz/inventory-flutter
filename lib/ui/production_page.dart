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
  bool _datesSet = false; // until someone picks dates, Load always means today + tomorrow (PCs stay on for days)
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
  final Set<String> _offDepts = {}; // departments the user switched off (kept when loading again)

  final Set<String> _collapsed = {};

  // ---------------------------------------------------------------- optional filters
  /// all accepted requests for the dates and shops; [data] is this after the order / sent-time filters
  List<Picking> _all = [];
  final Map<String, DateTime?> _rootSent = {};
  /// optional: only these order numbers, comma separated (part of a number is enough); empty = all
  final orderNo = TextEditingController();
  /// optional: only orders SENT by the shop between these times
  DateTime? sentFrom, sentTo;

  bool get _filtered => orderNo.text.trim().isNotEmpty || sentFrom != null || sentTo != null;

  /// When the shop sent the request: the app's SENT mark, else (made in Odoo) its creation time.
  /// Later trips of a request use the first trip's time.
  DateTime? _sentOf(Picking p) =>
      _rootSent[p.rootName.isNotEmpty ? p.rootName : p.name] ?? utcToLocal(p.sentAt ?? splitSent(p.origin).$2) ?? utcToLocal(p.raw['create_date']);

  static String _dt(DateTime d) => '${fmtDate(d)} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  static String _short(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  String get _sentText => sentFrom == null && sentTo == null
      ? ''
      : sentTo == null
          ? 'from ${_short(sentFrom!)}'
          : sentFrom == null
              ? 'until ${_short(sentTo!)}'
              : '${_short(sentFrom!)} → ${_short(sentTo!)}';

  /// Line printed on the sheets so production knows it is only part of the orders.
  String get _filterText => [
        if (orderNo.text.trim().isNotEmpty) 'Orders ${orderNo.text.trim()}',
        if (sentFrom != null || sentTo != null)
          'Sent ${sentFrom == null ? '' : _dt(sentFrom!)}${sentTo == null ? ' onwards' : '${sentFrom == null ? 'until ' : ' - '}${_dt(sentTo!)}'}',
      ].join(' · ');

  void _applyFilters() {
    final t = rp.orderTokens(orderNo.text);
    data = _all.where((p) {
      if (!rp.orderMatches(t, [p.name, p.rootName])) return false;
      if (sentFrom == null && sentTo == null) return true;
      final w = _sentOf(p);
      if (w == null) return false;
      if (sentFrom != null && w.isBefore(sentFrom!)) return false;
      if (sentTo != null && w.isAfter(sentTo!)) return false;
      return true;
    }).toList();
    depts = {for (final p in data) for (final l in p.lines) l.department};
    chosen = {for (final d in depts) if (!_offDepts.contains(d)) d};
  }

  void _clearFilters() => setState(() {
        orderNo.clear();
        sentFrom = sentTo = null;
        _applyFilters();
      });

  @override
  void dispose() {
    orderNo.dispose();
    super.dispose();
  }

  /// Pick order numbers from the accepted requests found for the dates and shops.
  Future<void> _chooseOrders() async {
    if (_all.isEmpty) await load();
    if (!mounted) return;
    final names = <String, String>{}; // order -> shop
    for (final p in _all) {
      names[p.rootName.isNotEmpty ? p.rootName : p.name] = p.outlet;
    }
    final list = names.keys.toList()..sort();
    if (list.isEmpty) {
      toast(context, 'No accepted orders for these dates and shops.');
      return;
    }
    final chosenOrders = {...rp.orderTokens(orderNo.text)};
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
                            value: chosenOrders.contains(n.toLowerCase()),
                            title: Text(n),
                            subtitle: Text(names[n] ?? ''),
                            onChanged: (v) => set(() => v == true ? chosenOrders.add(n.toLowerCase()) : chosenOrders.remove(n.toLowerCase()))),
                    ]),
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, <String>{}), child: const Text('All orders')),
                    FilledButton(onPressed: () => Navigator.pop(c, chosenOrders), child: const Text('OK')),
                  ],
                )));
    if (picked == null || !mounted) return;
    setState(() {
      orderNo.text = [for (final n in list) if (picked.contains(n.toLowerCase())) n].join(', ');
      _applyFilters();
    });
  }

  /// Sent between: quick choices plus date and time for From and To.
  Future<void> _chooseSent() async {
    DateTime? f = sentFrom, t = sentTo;
    final now = DateTime.now();
    final today = dateOnly(now);
    final cut = str(app.cfg['cutoff_time']).isEmpty ? '21:00' : str(app.cfg['cutoff_time']);
    final cp = cut.split(':');
    final cutY = today.subtract(const Duration(days: 1)).add(Duration(hours: int.tryParse(cp[0]) ?? 21, minutes: int.tryParse(cp.length > 1 ? cp[1] : '0') ?? 0));
    Future<DateTime?> pick(BuildContext c, DateTime? v, bool end) async {
      final base = v ?? (end ? now : today);
      final d = await showDatePicker(context: c, initialDate: base, firstDate: DateTime(2024), lastDate: now.add(const Duration(days: 365)));
      if (d == null || !c.mounted) return v;
      final tm = await showTimePicker(context: c, initialTime: TimeOfDay.fromDateTime(base));
      final h = tm ?? (end ? const TimeOfDay(hour: 23, minute: 59) : const TimeOfDay(hour: 0, minute: 0));
      return DateTime(d.year, d.month, d.day, h.hour, h.minute);
    }

    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => StatefulBuilder(
            builder: (c, set) => AlertDialog(
                  title: const Text('Order sent between'),
                  content: SizedBox(
                    width: 340,
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Time the shop sent the request. Requests typed in Odoo use the time they were made.',
                          style: TextStyle(fontSize: 12, color: Brand.muted)),
                      const SizedBox(height: 8),
                      Wrap(spacing: 6, runSpacing: 6, children: [
                        ActionChip(label: const Text('Today'), onPressed: () => set(() {
                              f = today;
                              t = null;
                            })),
                        ActionChip(label: const Text('Yesterday'), onPressed: () => set(() {
                              f = today.subtract(const Duration(days: 1));
                              t = today.subtract(const Duration(minutes: 1));
                            })),
                        ActionChip(label: Text('Since cut-off yesterday ($cut)'), onPressed: () => set(() {
                              f = cutY;
                              t = null;
                            })),
                      ]),
                      const SizedBox(height: 12),
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.schedule),
                          title: const Text('From'),
                          subtitle: Text(f == null ? 'any time' : _dt(f!)),
                          trailing: f == null ? null : IconButton(icon: const Icon(Icons.close), onPressed: () => set(() => f = null)),
                          onTap: () async {
                            final v = await pick(c, f, false);
                            set(() => f = v);
                          }),
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.schedule),
                          title: const Text('To'),
                          subtitle: Text(t == null ? 'now' : _dt(t!)),
                          trailing: t == null ? null : IconButton(icon: const Icon(Icons.close), onPressed: () => set(() => t = null)),
                          onTap: () async {
                            final v = await pick(c, t, true);
                            set(() => t = v);
                          }),
                    ]),
                  ),
                  actions: [
                    TextButton(
                        onPressed: () {
                          f = t = null;
                          Navigator.pop(c, true);
                        },
                        child: const Text('Any time')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Apply')),
                  ],
                )));
    if (ok != true || !mounted) return;
    if (f != null && t != null && t!.isBefore(f!)) {
      toast(context, 'The To time is before the From time.');
      return;
    }
    setState(() {
      sentFrom = f;
      sentTo = t;
      _applyFilters();
    });
  }

  Widget _orderField({double? width, VoidCallback? refresh}) => SizedBox(
        width: width,
        child: TextField(
          controller: orderNo,
          decoration: InputDecoration(
              labelText: 'Order no. (optional)',
              hintText: 'all orders',
              isDense: true,
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                if (orderNo.text.isNotEmpty)
                  IconButton(
                      tooltip: 'All orders',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () {
                        setState(() {
                          orderNo.clear();
                          _applyFilters();
                        });
                        refresh?.call();
                      }),
                IconButton(
                    tooltip: 'Choose from list',
                    icon: const Icon(Icons.list_alt),
                    onPressed: () async {
                      await _chooseOrders();
                      refresh?.call();
                    }),
              ])),
          onChanged: (_) {
            setState(_applyFilters);
            refresh?.call();
          },
        ),
      );

  Widget _sentField({double? width, VoidCallback? refresh}) => SizedBox(
        width: width,
        child: InkWell(
          onTap: () async {
            await _chooseSent();
            refresh?.call();
          },
          child: InputDecorator(
            decoration: InputDecoration(
                labelText: 'Order sent (optional)',
                isDense: true,
                prefixIcon: const Icon(Icons.schedule, size: 20),
                suffixIcon: _sentText.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Any time',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          setState(() {
                            sentFrom = sentTo = null;
                            _applyFilters();
                          });
                          refresh?.call();
                        })),
            child: Text(_sentText.isEmpty ? 'any time' : _sentText,
                style: TextStyle(color: _sentText.isEmpty ? Brand.muted : null), overflow: TextOverflow.ellipsis),
          ),
        ),
      );

  /// "Showing 9 of 23 orders · ... · Clear filters"
  Widget _filterBanner() {
    int orders(List<Picking> l) => {for (final p in l) p.rootName.isNotEmpty ? p.rootName : p.name}.length;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
      decoration: BoxDecoration(color: Brand.blueTint, borderRadius: BorderRadius.circular(8)),
      child: Row(children: [
        const Icon(Icons.filter_alt_outlined, size: 18, color: Brand.blueDark),
        const SizedBox(width: 6),
        Expanded(
            child: Text('Showing ${orders(data)} of ${orders(_all)} orders · $_filterText',
                style: const TextStyle(fontSize: 12.5, color: Brand.blueDark))),
        TextButton(onPressed: _clearFilters, child: const Text('Clear filters')),
      ]),
    );
  }

  @override
  void initState() {
    super.initState();
    // phone: load at once (no Load button there)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !isWide(context) && data.isEmpty) load();
    });
  }

  Future<void> load() async {
    _addNewShops();
    if (!_datesSet) {
      from = DateTime.now();
      to = DateTime.now().add(const Duration(days: 1));
    }
    final states = [...openStates, if (inclIssued) 'done', 'draft'];
    final r = await run(context, () => s.requests(outletIds: shops.toList(), from: from, to: to, states: states), title: 'Load');
    if (r == null || !mounted) return;
    setState(() {
      pending = r.where((p) => p.state == 'draft' && p.sent).toList();
      _rootSent
        ..clear()
        ..addAll({
          for (final p in r)
            if (p.tripNo == 1) (p.rootName.isNotEmpty ? p.rootName : p.name): utcToLocal(p.sentAt) ?? utcToLocal(p.raw['create_date'])
        });
      // trips on the way still owe their balance (counted), or in full with "Include already issued"
      _all = s.forProduction(r, includeIssued: inclIssued);
      _applyFilters();
    });
  }

  Future<void> acceptPending() async {
    if (!await confirm(context, 'Accept', 'Accept ${pending.length} request(s)? The shops can no longer edit them after this.')) return;
    await run(context, () => s.markTodo(pending.map((p) => p.id).toList()), title: 'Accept');
    await load();
  }

  rp.Report Function(String)? _builder(String kind) {
    if (data.isEmpty) {
      toast(context, 'Load data first.');
      return null;
    }
    if (chosen.isEmpty) {
      toast(context, 'Choose at least one department.');
      return null;
    }
    final company = str(app.cfg['company_name']);
    // picking list: accepted requests that are still to deliver
    final src = (kind == 'picking' ? data.where((p) => openStates.contains(p.state)) : data).map(rp.Src.p).toList();
    final note = _filterText;
    return (fmt) {
      final r = rp.build(kind, src, fmt, from: from, to: to, company: company, departments: chosen);
      if (note.isNotEmpty) r.meta.add(('Filter', note));
      return r;
    };
  }

  void printIt([String kind = 'production']) {
    final b = _builder(kind);
    if (b != null) printDialog(context, b, app.cfg.print);
  }

  void viewIt([String kind = 'production']) {
    final b = _builder(kind);
    if (b != null) viewReport(context, b);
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
    if (!isWide(context)) return _phone(tree, deptKeys, shopNames);
    return topAndBody(context, [
      const Text('Accepted requests, by REQUIRED date. Print one sheet per department for production.',
          style: TextStyle(color: Brand.muted)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(width: 160, child: DateField('From', from, (d) => setState(() {
              from = d;
              _datesSet = true;
            }))),
        SizedBox(width: 160, child: DateField('To', to, (d) => setState(() {
              to = d;
              _datesSet = true;
            }))),
        _orderField(width: 240),
        _sentField(width: 250),
        FilterChip(label: const Text('Include already issued'), selected: inclIssued, onSelected: (v) => setState(() => inclIssued = v)),
        FilledButton(onPressed: load, child: const Text('Load')),
        OutlinedButton.icon(onPressed: () => viewIt(), icon: const Icon(Icons.visibility), label: const Text('View')),
        FilledButton.icon(style: ctaStyle(), onPressed: () => printIt(), icon: const Icon(Icons.print), label: const Text('Print production sheets')),
        OutlinedButton.icon(onPressed: () => viewIt('picking'), icon: const Icon(Icons.visibility), label: const Text('View picking list')),
        OutlinedButton.icon(onPressed: () => printIt('picking'), icon: const Icon(Icons.checklist), label: const Text('Print picking list')),
      ]),
      const SizedBox(height: 6),
      ShopChips(s.outlets(), shops, (v) => setState(() => shops = v)),
      if (_filtered && _all.isNotEmpty) _filterBanner(),
      if (pending.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            Expanded(
              child: Text('⚠ ${pending.length} sent request(s) not accepted yet - NOT included: ${pending.map((p) => p.outlet).toSet().join(', ')}',
                  style: const TextStyle(color: Brand.red, fontWeight: FontWeight.bold)),
            ),
            FilledButton(onPressed: acceptPending, child: const Text('Accept them all')),
          ]),
        ),
      const SizedBox(height: 6),
      if (depts.isNotEmpty)
        Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          const Text('Departments: '),
          TextButton(
              onPressed: () => setState(() {
                    chosen = {...depts};
                    _offDepts.clear();
                  }),
              child: const Text('All')),
          TextButton(
              onPressed: () => setState(() {
                    chosen = {};
                    _offDepts.addAll(depts);
                  }),
              child: const Text('None')),
          for (final d in deptKeys)
            FilterChip(
                label: Text(d),
                selected: chosen.contains(d),
                onSelected: (v) => setState(() {
                      if (v) {
                        chosen.add(d);
                        _offDepts.remove(d);
                      } else {
                        chosen.remove(d);
                        _offDepts.add(d);
                      }
                    })),
        ]),
      const SizedBox(height: 6),
    ],
        Panel(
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
                  for (final d in deptKeys.where(chosen.contains)) ...[
                    DataRow(color: const WidgetStatePropertyAll(Color(0xFFEFF3FA)), cells: [
                      DataCell(Text(d, style: const TextStyle(fontWeight: FontWeight.bold))),
                      const DataCell(Text('')),
                      for (final _ in shopIds) const DataCell(Text('')),
                      const DataCell(Text('')),
                    ]),
                    for (final e in tree[d]!.values)
                      DataRow(cells: [
                        DataCell(Text(pname(e.$1.product))),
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
    );
  }

  // ------------------------------------------------------------ phone layout
  Future<void> _filterSheet() async {
    await showModalBottomSheet(
        context: context,
        showDragHandle: true,
        builder: (c) => StatefulBuilder(
            builder: (c, set) => Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Shops', style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    ShopChips(s.outlets(), shops, (v) => set(() => shops = v)),
                    const SizedBox(height: 12),
                    _orderField(refresh: () => set(() {})),
                    const SizedBox(height: 10),
                    _sentField(refresh: () => set(() {})),
                    SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Include already issued'),
                        value: inclIssued,
                        onChanged: (v) => set(() => inclIssued = v)),
                    Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton(
                            onPressed: () {
                              Navigator.pop(c);
                              load();
                            },
                            child: const Text('Apply'))),
                  ]),
                )));
  }

  Widget _phone(Map<String, Map<int, (Line, Map<int?, double>)>> tree, List<String> deptKeys, Map<int?, String> shopNames) {
    final all = chosen.length == depts.length && depts.isNotEmpty;
    Widget kindMenu(String label, IconData icon, bool cta, void Function(String) go) => PopupMenuButton<String>(
          onSelected: go,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'production', child: Text('Production sheets (one per department)')),
            PopupMenuItem(value: 'picking', child: Text('Picking list (one per shop)')),
          ],
          child: IgnorePointer(
              child: cta
                  ? FilledButton.icon(style: ctaStyle(), onPressed: () {}, icon: Icon(icon), label: Text(label))
                  : OutlinedButton.icon(onPressed: () {}, icon: Icon(icon), label: Text(label))),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        color: Colors.white,
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: Wrap(spacing: 6, runSpacing: 6, children: [
          DateChip(from, (d) {
            setState(() {
              from = d;
              if (to.isBefore(d)) to = d;
              _datesSet = true;
            });
            load();
          }, prefix: 'From '),
          DateChip(to, (d) {
            setState(() {
              to = d;
              _datesSet = true;
            });
            load();
          }, prefix: 'To '),
          PillChip('${shops.length} shop${shops.length == 1 ? '' : 's'}${inclIssued ? ' · +issued' : ''}', icon: Icons.tune, onTap: _filterSheet),
          if (orderNo.text.trim().isNotEmpty)
            PillChip('${rp.orderTokens(orderNo.text).length} order${rp.orderTokens(orderNo.text).length == 1 ? '' : 's'}  ✕',
                icon: Icons.receipt_long, onTap: () => setState(() {
                      orderNo.clear();
                      _applyFilters();
                    })),
          if (_sentText.isNotEmpty)
            PillChip('$_sentText  ✕', icon: Icons.schedule, onTap: () => setState(() {
                  sentFrom = sentTo = null;
                  _applyFilters();
                })),
          PillChip('', icon: Icons.refresh, onTap: load),
        ]),
      ),
      if (_filtered && _all.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: _filterBanner()),
      if (pending.isNotEmpty)
        Container(
          margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
          padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
          decoration: BoxDecoration(color: Brand.yellow, borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xFF8A5A00)),
            const SizedBox(width: 8),
            Expanded(
                child: Text('${pending.length} sent request(s) not accepted yet - not included (${pending.map((p) => p.outlet).toSet().join(', ')})',
                    style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B4500)))),
            TextButton(onPressed: acceptPending, child: const Text('Accept all')),
          ]),
        ),
      if (depts.isNotEmpty)
        SizedBox(
          height: 46,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(10, 6, 10, 4), children: [
            PillChip('All (${tree.values.fold<int>(0, (a, m) => a + m.length)})',
                selected: all,
                onTap: () => setState(() {
                      if (all) {
                        chosen = {};
                        _offDepts.addAll(depts);
                      } else {
                        chosen = {...depts};
                        _offDepts.clear();
                      }
                    })),
            for (final d in deptKeys) ...[
              const SizedBox(width: 6),
              PillChip('$d (${tree[d]!.length})',
                  selected: chosen.contains(d),
                  onTap: () => setState(() {
                        if (chosen.contains(d)) {
                          chosen.remove(d);
                          _offDepts.add(d);
                        } else {
                          chosen.add(d);
                          _offDepts.remove(d);
                        }
                      })),
            ],
          ]),
        ),
      const SizedBox(height: 4),
      Expanded(
        child: Container(
          color: Colors.white,
          child: data.isEmpty
              ? const Center(child: Text('No accepted requests for these dates.', style: TextStyle(color: Brand.muted)))
              : RefreshIndicator(
                  onRefresh: load,
                  child: CustomScrollView(physics: const AlwaysScrollableScrollPhysics(), slivers: [
                  for (final d in deptKeys.where(chosen.contains))
                    SliverMainAxisGroup(slivers: [
                    // department header stays on top while its products scroll
                    PinnedHeaderSliver(child: InkWell(
                      onTap: () => setState(() => _collapsed.contains(d) ? _collapsed.remove(d) : _collapsed.add(d)),
                      child: Container(
                        color: Brand.blueTint,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Row(children: [
                          Expanded(child: Text(d, style: const TextStyle(fontWeight: FontWeight.w600, color: Brand.blueDark))),
                          Text('${tree[d]!.length} items', style: const TextStyle(fontSize: 12, color: Brand.muted)),
                          Icon(_collapsed.contains(d) ? Icons.expand_more : Icons.expand_less, color: Brand.muted),
                        ]),
                      ),
                    )),
                    if (!_collapsed.contains(d))
                      SliverList.list(children: [
                      for (final e in tree[d]!.values)
                        Container(
                          padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
                          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Brand.border))),
                          child: Row(children: [
                            Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text.rich(TextSpan(children: [
                                TextSpan(text: pname(e.$1.product), style: const TextStyle(fontSize: 14)),
                                TextSpan(text: '  ${e.$1.uom}', style: subStyle),
                              ])),
                              const SizedBox(height: 3),
                              Wrap(spacing: 4, runSpacing: 4, children: [
                                for (final sid in (e.$2.keys.toList()..sort((a, b) => (shopNames[a] ?? '').compareTo(shopNames[b] ?? ''))))
                                  if ((e.$2[sid] ?? 0) > 0)
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(color: Brand.bg, borderRadius: BorderRadius.circular(6)),
                                      child: Text('${shopNames[sid] ?? '?'} ${fmtQty(e.$2[sid])}', style: const TextStyle(fontSize: 12.5, color: Brand.muted, fontFeatures: tabular)),
                                    ),
                              ]),
                            ])),
                            const SizedBox(width: 8),
                            Text(fmtQty(e.$2.values.fold<double>(0.0, (a, b) => a + b)),
                                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Brand.text, fontFeatures: tabular)),
                          ]),
                        ),
                      ]),
                    ]),
                ])),
        ),
      ),
      bottomBar([
        Expanded(child: kindMenu('View', Icons.visibility_outlined, false, viewIt)),
        const SizedBox(width: 8),
        Expanded(flex: 2, child: kindMenu('Print', Icons.print, true, printIt)),
      ]),
    ]);
  }
}
