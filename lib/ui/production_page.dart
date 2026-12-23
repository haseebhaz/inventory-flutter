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

  // ============================================================ look (Production page only)
  // warm Carawan colours: maroon header / side panel, cream page, white cards
  static const _maroon = Color(0xFF7A1E2B), _cream = Color(0xFFFBF5EC), _ink = Color(0xFF2B1A12);
  static const _line = Color(0xFFEFE3D3), _tag = Color(0xFFF6ECDF), _soft = Color(0xFF8A6B55), _red = Color(0xFFE8344E);
  static const _onMaroon = Color(0xFFFFF3E6);

  /// VWH... locations are van sales warehouses.
  bool _isVan(int? id) {
    final o = s.outlets().where((o) => o['location_id'] == id).firstOrNull;
    final n = str(o?['name']).trim().toUpperCase();
    return n.startsWith('VWH');
  }

  String _shortShop(String name) {
    final m = shopShortNameMap();
    final k = name.trim().toLowerCase();
    if (m.containsKey(k)) return m[k]!;
    return name.length <= 5 ? name : name.substring(0, 5);
  }

  IconData _deptIcon(String d) {
    final x = d.toLowerCase();
    if (x.contains('bread') || x.contains('bak') || x.contains('bun')) return Icons.bakery_dining;
    if (x.contains('cake') || x.contains('premium') || x.contains('healthy')) return Icons.cake_outlined;
    if (x.contains('sweet') || x.contains('kunafa')) return Icons.icecream_outlined;
    if (x.contains('fatayer') || x.contains('pizza') || x.contains('savo')) return Icons.local_pizza_outlined;
    if (x.contains('sandw') || x.contains('kitchen')) return Icons.lunch_dining_outlined;
    return Icons.category_outlined;
  }

  static const _wd = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  static const _mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  String get _range => dateOnly(from) == dateOnly(to)
      ? '${from.day} ${_mo[from.month - 1]}'
      : from.month == to.month
          ? '${from.day}–${to.day} ${_mo[to.month - 1]}'
          : '${from.day} ${_mo[from.month - 1]} – ${to.day} ${_mo[to.month - 1]}';

  Future<void> _pickRange() async {
    final r = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2024),
        lastDate: DateTime.now().add(const Duration(days: 365)),
        initialDateRange: DateTimeRange(start: dateOnly(from), end: dateOnly(to)));
    if (r == null) return;
    setState(() {
      from = r.start;
      to = r.end;
      _datesSet = true;
    });
    load();
  }

  int get _nShops => shops.where((x) => !_isVan(x)).length;
  int get _nVans => shops.where(_isVan).length;
  String get _shopsText => '$_nShops shop${_nShops == 1 ? '' : 's'}${_nVans > 0 ? ' · $_nVans van${_nVans == 1 ? '' : 's'}' : ''}';

  /// Full-screen (phone) / dialog (Windows) shop picker: search, quick choices, Shops and Van sales groups.
  Future<void> _pickShops() async {
    final all = s.outlets();
    final sel = {...shops};
    final q = TextEditingController();
    var vansOpen = false;
    final phone = !isWide(context);
    final res = await showDialog<Set<int>>(
        context: context,
        builder: (c) => StatefulBuilder(builder: (c, set) {
              final f = q.text.trim().toLowerCase();
              bool match(Map o) => f.isEmpty || str(o['name']).toLowerCase().contains(f);
              final shopsL = [for (final o in all) if (!_isVan(o['location_id'] as int) && match(o)) o];
              final vansL = [for (final o in all) if (_isVan(o['location_id'] as int) && match(o)) o];
              Widget avatar(String name, int i) {
                const cols = [Color(0xFF7A1E2B), Color(0xFF0F6E56), Color(0xFF854F0B), Color(0xFF3C3489), Color(0xFF185FA5), Color(0xFF993556)];
                return CircleAvatar(
                    radius: 16,
                    backgroundColor: cols[i % cols.length],
                    child: Text(_shortShop(name), style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.w600)));
              }

              Widget item(Map o, int i, {bool van = false}) {
                final id = o['location_id'] as int;
                return InkWell(
                  onTap: () => set(() => sel.contains(id) ? sel.remove(id) : sel.add(id)),
                  child: Container(
                    decoration: const BoxDecoration(border: Border(top: BorderSide(color: _line))),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    child: Row(children: [
                      van ? const CircleAvatar(radius: 16, backgroundColor: _tag, child: Icon(Icons.local_shipping_outlined, size: 18, color: _maroon)) : avatar(str(o['name']), i),
                      const SizedBox(width: 10),
                      Expanded(child: Text(str(o['name']), style: const TextStyle(color: _ink))),
                      Switch(value: sel.contains(id), activeTrackColor: _maroon, onChanged: (v) => set(() => v ? sel.add(id) : sel.remove(id))),
                    ]),
                  ),
                );
              }

              Widget group(String title, IconData icon, List<Map> items, {bool van = false}) {
                final ids = [for (final o in items) o['location_id'] as int];
                final on = ids.isNotEmpty && ids.every(sel.contains);
                return Container(
                  margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: _line)),
                  clipBehavior: Clip.antiAlias,
                  child: Column(children: [
                    Container(
                      color: _tag,
                      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                      child: Row(children: [
                        Icon(icon, size: 18, color: _maroon),
                        const SizedBox(width: 8),
                        Expanded(child: Text('$title · ${items.length}', style: const TextStyle(fontWeight: FontWeight.w600, color: _ink))),
                        if (van)
                          IconButton(
                              tooltip: vansOpen ? 'Hide vans' : 'Show vans',
                              icon: Icon(vansOpen ? Icons.expand_less : Icons.expand_more, color: _soft),
                              onPressed: () => set(() => vansOpen = !vansOpen)),
                        Switch(value: on, activeTrackColor: _maroon, onChanged: (v) => set(() => v ? sel.addAll(ids) : sel.removeAll(ids))),
                      ]),
                    ),
                    if (!van || vansOpen || f.isNotEmpty)
                      for (var i = 0; i < items.length; i++) item(items[i], i, van: van),
                  ]),
                );
              }

              Widget quick(String t, VoidCallback go) => Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                        label: Text(t),
                        backgroundColor: Colors.white,
                        side: const BorderSide(color: _line),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        onPressed: () => set(go)),
                  );
              final body = Container(
                color: _cream,
                child: Column(children: [
                  Container(
                    color: _maroon,
                    padding: EdgeInsets.fromLTRB(16, phone ? MediaQuery.paddingOf(c).top + 10 : 14, 8, 12),
                    child: Row(children: [
                      Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('Shops and vans', style: TextStyle(color: _onMaroon, fontSize: 18, fontWeight: FontWeight.w600)),
                        Text('${sel.length} of ${all.length} selected', style: const TextStyle(color: _onMaroon, fontSize: 12)),
                      ])),
                      IconButton(icon: const Icon(Icons.close, color: _onMaroon), onPressed: () => Navigator.pop(c)),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                    child: TextField(
                      controller: q,
                      onChanged: (_) => set(() {}),
                      decoration: InputDecoration(
                          hintText: 'Search shop or van',
                          prefixIcon: const Icon(Icons.search),
                          filled: true,
                          fillColor: Colors.white,
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: _line))),
                    ),
                  ),
                  SizedBox(
                    height: 40,
                    child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                      quick('Select all', () => sel.addAll(all.map((o) => o['location_id'] as int))),
                      quick('None', sel.clear),
                      quick('Only shops', () => sel
                        ..clear()
                        ..addAll([for (final o in all) if (!_isVan(o['location_id'] as int)) o['location_id'] as int])),
                      quick('Only vans', () => sel
                        ..clear()
                        ..addAll([for (final o in all) if (_isVan(o['location_id'] as int)) o['location_id'] as int])),
                    ]),
                  ),
                  Expanded(
                    child: ListView(padding: const EdgeInsets.only(bottom: 12), children: [
                      if (shopsL.isNotEmpty) group('Shops', Icons.storefront_outlined, shopsL),
                      if (vansL.isNotEmpty) group('Van sales', Icons.local_shipping_outlined, vansL, van: true),
                    ]),
                  ),
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                      child: SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: _red, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                          onPressed: sel.isEmpty ? null : () => Navigator.pop(c, sel),
                          child: Text('Apply · ${sel.length} selected', style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ),
                  ),
                ]),
              );
              return phone
                  ? Dialog.fullscreen(child: body)
                  : Dialog(
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                      child: SizedBox(width: 480, height: 640, child: body));
            }));
    q.dispose();
    if (res == null || !mounted) return;
    setState(() => shops = res);
    load();
  }

  void _toggleDept(String d) => setState(() {
        if (chosen.contains(d)) {
          chosen.remove(d);
          _offDepts.add(d);
        } else {
          chosen.add(d);
          _offDepts.remove(d);
        }
      });

  void _allDepts(bool on) => setState(() {
        if (on) {
          chosen = {...depts};
          _offDepts.clear();
        } else {
          chosen = {};
          _offDepts.addAll(depts);
        }
      });

  Widget _deptChip(String label, bool on, VoidCallback tap) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: tap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
                color: on ? _ink : Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: on ? _ink : _line)),
            child: Text(label, style: TextStyle(fontSize: 12.5, color: on ? _cream : const Color(0xFF5C4636), fontWeight: FontWeight.w500)),
          ),
        ),
      );

  Widget _headChip(String text, IconData icon, VoidCallback? tap) => InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: tap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
              color: _onMaroon.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(20), border: Border.all(color: _onMaroon.withValues(alpha: 0.35))),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 15, color: _onMaroon),
            if (text.isNotEmpty) ...[const SizedBox(width: 5), Text(text, style: const TextStyle(color: _onMaroon, fontSize: 12.5))],
          ]),
        ),
      );

  Widget _warnCard({EdgeInsets margin = const EdgeInsets.fromLTRB(12, 10, 12, 0)}) => Container(
        margin: margin,
        padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
        decoration: BoxDecoration(color: const Color(0xFFFFE9B8), borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          const Icon(Icons.warning_amber_rounded, color: Color(0xFF6B4300), size: 20),
          const SizedBox(width: 8),
          Expanded(
              child: Text('${pending.length} request(s) not accepted yet - not included (${pending.map((p) => p.outlet).toSet().join(', ')})',
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B4300)))),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF6B4300), visualDensity: VisualDensity.compact),
              onPressed: acceptPending,
              child: const Text('Accept all')),
        ]),
      );

  /// View or print the production sheets or the picking list.
  Widget _actionMenu(String label, IconData icon, {required bool cta, required String kind, bool dark = true}) => PopupMenuButton<String>(
        onSelected: (v) => v == 'view' ? viewIt(kind) : printIt(kind),
        itemBuilder: (_) => [
          PopupMenuItem(value: 'view', child: Text(kind == 'picking' ? 'View picking list' : 'View production sheets')),
          PopupMenuItem(value: 'print', child: Text(kind == 'picking' ? 'Print picking list (one per shop)' : 'Print production sheets')),
        ],
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
              color: cta ? _red : (dark ? Colors.transparent : Colors.white),
              borderRadius: BorderRadius.circular(12),
              border: cta || dark ? null : Border.all(color: _line)),
          child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 18, color: cta || dark ? Colors.white : _ink),
            const SizedBox(width: 6),
            Text(label, style: TextStyle(color: cta || dark ? Colors.white : _ink, fontWeight: cta ? FontWeight.w600 : FontWeight.w500)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final shopNames = {for (final p in data) p.outletId: p.outlet};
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
    return isWide(context) ? _wide(tree, deptKeys, shopNames) : _phone(tree, deptKeys, shopNames);
  }

  // ------------------------------------------------------------ Windows: side panel + sheet
  bool _vansOpen = false;

  Widget _wide(Map<String, Map<int, (Line, Map<int?, double>)>> tree, List<String> deptKeys, Map<int?, String> shopNames) {
    final shopCols = shopNames.keys.where((x) => !_isVan(x)).toList()..sort((a, b) => shopNames[a]!.compareTo(shopNames[b]!));
    final vanCols = shopNames.keys.where(_isVan).toList()..sort((a, b) => shopNames[a]!.compareTo(shopNames[b]!));
    final cols = <(String, List<int?>)>[
      for (final x in shopCols) (_shortShop(shopNames[x]!), [x]),
      if (vanCols.isNotEmpty && !_vansOpen) ('Vans', vanCols),
      if (_vansOpen) for (final x in vanCols) (_shortShop(shopNames[x]!), [x]),
    ];
    const prodW = 260.0, uomW = 56.0, colW = 66.0, totW = 82.0;
    Widget sideLabel(String t) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 6),
        child: Text(t, style: TextStyle(color: _onMaroon.withValues(alpha: 0.75), fontSize: 11, letterSpacing: 0.6)));
    Widget sideCheck(String t, bool v, VoidCallback tap) => InkWell(
          onTap: tap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Icon(v ? Icons.check_box : Icons.check_box_outline_blank, size: 18, color: _onMaroon),
              const SizedBox(width: 8),
              Expanded(child: Text(t, style: const TextStyle(color: _onMaroon, fontSize: 13), overflow: TextOverflow.ellipsis)),
            ]),
          ),
        );
    final allShops = s.outlets();
    final shopIdsAll = [for (final o in allShops) if (!_isVan(o['location_id'] as int)) o['location_id'] as int];
    final vanIdsAll = [for (final o in allShops) if (_isVan(o['location_id'] as int)) o['location_id'] as int];
    void toggleGroup(List<int> ids) {
      setState(() => ids.every(shops.contains) ? shops.removeAll(ids) : shops.addAll(ids));
      load();
    }

    final side = Container(
      width: 230,
      color: _maroon,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 12, 16), children: [
        const Text('Production', style: TextStyle(color: _onMaroon, fontSize: 20, fontWeight: FontWeight.w600)),
        Text('${_wd[to.weekday - 1]} ${to.day} ${_mo[to.month - 1]}', style: TextStyle(color: _onMaroon.withValues(alpha: 0.8), fontSize: 12)),
        sideLabel('REQUIRED'),
        Align(alignment: Alignment.centerLeft, child: _headChip(_range, Icons.calendar_today_outlined, _pickRange)),
        sideLabel('ORDER NO. / SENT'),
        Wrap(spacing: 6, runSpacing: 6, children: [
          _headChip(orderNo.text.trim().isEmpty ? 'Any order' : '${rp.orderTokens(orderNo.text).length} order(s)', Icons.receipt_long_outlined, _chooseOrders),
          _headChip(_sentText.isEmpty ? 'Any time' : _sentText, Icons.schedule, _chooseSent),
          if (_filtered) _headChip('Clear', Icons.close, _clearFilters),
        ]),
        sideLabel('SHOPS'),
        sideCheck('Shops (${shopIdsAll.length})', shopIdsAll.isNotEmpty && shopIdsAll.every(shops.contains), () => toggleGroup(shopIdsAll)),
        if (vanIdsAll.isNotEmpty)
          sideCheck('Van sales (${vanIdsAll.length})', vanIdsAll.every(shops.contains), () => toggleGroup(vanIdsAll)),
        Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: _onMaroon, padding: EdgeInsets.zero),
                onPressed: _pickShops,
                icon: const Icon(Icons.tune, size: 16),
                label: Text('Choose… ($_shopsText)', style: const TextStyle(fontSize: 12.5)))),
        sideCheck('Include already issued', inclIssued, () {
          setState(() => inclIssued = !inclIssued);
          load();
        }),
        if (depts.isNotEmpty) ...[
          sideLabel('DEPARTMENTS'),
          sideCheck('All', chosen.length == depts.length, () => _allDepts(chosen.length != depts.length)),
          for (final d in deptKeys) sideCheck('$d (${tree[d]!.length})', chosen.contains(d), () => _toggleDept(d)),
        ],
        const SizedBox(height: 14),
        FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: _onMaroon, foregroundColor: _maroon),
            onPressed: load,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Load')),
      ]),
    );

    Widget cell(String t, double w, {bool right = true, Color? color, FontWeight? weight}) => SizedBox(
        width: w,
        child: Text(t,
            textAlign: right ? TextAlign.center : TextAlign.left,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color ?? _ink, fontWeight: weight, fontFeatures: tabular)));
    final rows = <Widget>[];
    for (final d in deptKeys.where(chosen.contains)) {
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
        child: Row(children: [
          Icon(_deptIcon(d), size: 16, color: _soft),
          const SizedBox(width: 6),
          Text(d.toUpperCase(), style: const TextStyle(color: _soft, fontSize: 11.5, fontWeight: FontWeight.w600, letterSpacing: 0.5)),
          const SizedBox(width: 6),
          Text('· ${tree[d]!.length}', style: const TextStyle(color: _soft, fontSize: 11.5)),
        ]),
      ));
      for (final e in tree[d]!.values) {
        final tot = e.$2.values.fold<double>(0, (a, b) => a + b);
        rows.add(Container(
          margin: const EdgeInsets.only(bottom: 4),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: _line)),
          clipBehavior: Clip.antiAlias,
          child: Row(children: [
            const SizedBox(width: 10),
            SizedBox(width: prodW - 10, child: Text(pname(e.$1.product), overflow: TextOverflow.ellipsis, style: const TextStyle(color: _ink))),
            cell(e.$1.uom, uomW, color: _soft),
            for (final (_, ids) in cols)
              Builder(builder: (_) {
                final q = ids.fold<double>(0, (a, x) => a + (e.$2[x] ?? 0));
                return cell(q > 0 ? fmtQty(q) : '–', colW, color: q > 0 ? _ink : const Color(0xFFCDBBA8));
              }),
            Container(
                width: totW,
                color: _maroon,
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Text(fmtQty(tot), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontFeatures: tabular))),
          ]),
        ));
      }
    }
    final tableW = prodW + uomW + colW * cols.length + totW;
    final head = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        const SizedBox(width: prodW, child: Padding(padding: EdgeInsets.only(left: 10), child: Text('Product', style: TextStyle(color: _soft, fontSize: 12)))),
        cell('UoM', uomW, color: _soft),
        for (final (label, ids) in cols)
          label == 'Vans' || (_vansOpen && ids.length == 1 && _isVan(ids.first))
              ? InkWell(
                  onTap: () => setState(() => _vansOpen = !_vansOpen),
                  child: SizedBox(
                      width: colW,
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Flexible(child: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _maroon, fontSize: 12, fontWeight: FontWeight.w600))),
                        Icon(_vansOpen ? Icons.chevron_left : Icons.chevron_right, size: 14, color: _maroon),
                      ])))
              : Tooltip(message: shopNames[ids.first] ?? '', child: cell(label, colW, color: _soft)),
        cell('Total', totW, color: _soft),
      ]),
    );

    final main = Container(
      color: _cream,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
              child: Text(
                  data.isEmpty ? 'Accepted requests by required date' : '${tree.values.fold<int>(0, (a, m) => a + m.length)} products · $_shopsText',
                  style: const TextStyle(color: _soft))),
          _actionMenu('View', Icons.visibility_outlined, cta: false, kind: 'production', dark: false),
          const SizedBox(width: 8),
          _actionMenu('Picking list', Icons.checklist, cta: false, kind: 'picking', dark: false),
          const SizedBox(width: 8),
          _actionMenu('Print sheets', Icons.print, cta: true, kind: 'production'),
        ]),
        if (pending.isNotEmpty) _warnCard(margin: const EdgeInsets.only(top: 10)),
        if (_filtered && _all.isNotEmpty) _filterBanner(),
        const SizedBox(height: 6),
        Expanded(
          child: data.isEmpty
              ? const Center(child: Text('No accepted requests for these dates. Choose the dates on the left and press Load.', style: TextStyle(color: _soft)))
              : LayoutBuilder(
                  builder: (c, k) => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: tableW > k.maxWidth ? tableW : k.maxWidth,
                      height: k.maxHeight,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        head,
                        Expanded(child: ListView(padding: const EdgeInsets.only(bottom: 16), children: rows)),
                      ]),
                    ),
                  ),
                ),
        ),
      ]),
    );
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [side, Expanded(child: main)]);
  }

  // ------------------------------------------------------------ phone
  Future<void> _filterSheet() async {
    await showModalBottomSheet(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        backgroundColor: _cream,
        builder: (c) => StatefulBuilder(
            builder: (c, set) => SafeArea(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(c).bottom),
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('More filters', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16, color: _ink)),
                      const SizedBox(height: 12),
                      _orderField(refresh: () => set(() {})),
                      const SizedBox(height: 10),
                      _sentField(refresh: () => set(() {})),
                      SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          activeTrackColor: _maroon,
                          title: const Text('Include already issued'),
                          value: inclIssued,
                          onChanged: (v) => set(() => inclIssued = v)),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: _red),
                            onPressed: () {
                              Navigator.pop(c);
                              load();
                            },
                            child: const Text('Apply')),
                      ),
                    ]),
                  ),
                )));
  }

  Widget _phone(Map<String, Map<int, (Line, Map<int?, double>)>> tree, List<String> deptKeys, Map<int?, String> shopNames) {
    final all = chosen.length == depts.length && depts.isNotEmpty;
    final count = tree.values.fold<int>(0, (a, m) => a + m.length);
    Widget card((Line, Map<int?, double>) e) {
      final tot = e.$2.values.fold<double>(0, (a, b) => a + b);
      final shopsQ = [for (final x in e.$2.keys) if (!_isVan(x) && (e.$2[x] ?? 0) > 0) x]
        ..sort((a, b) => (e.$2[b] ?? 0).compareTo(e.$2[a] ?? 0));
      final vans = [for (final x in e.$2.keys) if (_isVan(x) && (e.$2[x] ?? 0) > 0) x];
      final vanQ = vans.fold<double>(0, (a, x) => a + (e.$2[x] ?? 0));
      Widget tag(String n, double q) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: _tag, borderRadius: BorderRadius.circular(8)),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: '$n ', style: const TextStyle(color: Color(0xFF5C4636))),
              TextSpan(text: fmtQty(q), style: const TextStyle(color: _maroon, fontWeight: FontWeight.w600)),
            ]), style: const TextStyle(fontSize: 12, fontFeatures: tabular)),
          );
      return Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: _line)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(pname(e.$1.product), style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500, color: _ink)),
              const SizedBox(height: 5),
              Wrap(spacing: 4, runSpacing: 4, children: [
                for (final x in shopsQ) tag(_shortShop(shopNames[x] ?? '?'), e.$2[x]!),
                if (vans.isNotEmpty) tag(vans.length == 1 ? _shortShop(shopNames[vans.first] ?? 'Van') : 'Vans (${vans.length})', vanQ),
              ]),
            ]),
          ),
          const SizedBox(width: 10),
          Container(
            constraints: const BoxConstraints(minWidth: 56),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(color: _maroon, borderRadius: BorderRadius.circular(12)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(fmtQty(tot), style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700, fontFeatures: tabular)),
              Text(e.$1.uom, style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 10.5)),
            ]),
          ),
        ]),
      );
    }

    return Container(
      color: _cream,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // maroon header with the filters
        Container(
          color: _maroon,
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                  child: Text('${_wd[to.weekday - 1]} ${to.day} ${_mo[to.month - 1]}${data.isEmpty ? '' : ' · $count products to make'}',
                      style: const TextStyle(color: _onMaroon, fontSize: 13))),
              IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.refresh, color: _onMaroon), onPressed: load),
            ]),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              _headChip(_range, Icons.calendar_today_outlined, _pickRange),
              _headChip(_shopsText, Icons.storefront_outlined, _pickShops),
              _headChip(inclIssued ? 'More · +issued' : 'More', Icons.tune, _filterSheet),
              if (orderNo.text.trim().isNotEmpty)
                _headChip('${rp.orderTokens(orderNo.text).length} order(s)  ✕', Icons.receipt_long_outlined, () => setState(() {
                      orderNo.clear();
                      _applyFilters();
                    })),
              if (_sentText.isNotEmpty)
                _headChip('$_sentText  ✕', Icons.schedule, () => setState(() {
                      sentFrom = sentTo = null;
                      _applyFilters();
                    })),
            ]),
          ]),
        ),
        if (pending.isNotEmpty) _warnCard(),
        if (_filtered && _all.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: _filterBanner()),
        if (depts.isNotEmpty)
          SizedBox(
            height: 48,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(12, 10, 12, 2), children: [
              _deptChip('All · $count', all, () => _allDepts(!all)),
              for (final d in deptKeys) _deptChip('$d · ${tree[d]!.length}', chosen.contains(d), () => _toggleDept(d)),
            ]),
          ),
        Expanded(
          child: data.isEmpty
              ? const Center(child: Text('No accepted requests for these dates.', style: TextStyle(color: _soft)))
              : RefreshIndicator(
                  onRefresh: load,
                  child: CustomScrollView(physics: const AlwaysScrollableScrollPhysics(), slivers: [
                    for (final d in deptKeys.where(chosen.contains))
                      SliverMainAxisGroup(slivers: [
                        PinnedHeaderSliver(
                            child: InkWell(
                          onTap: () => setState(() => _collapsed.contains(d) ? _collapsed.remove(d) : _collapsed.add(d)),
                          child: Container(
                            color: _cream,
                            padding: const EdgeInsets.fromLTRB(16, 10, 12, 6),
                            child: Row(children: [
                              Icon(_deptIcon(d), size: 18, color: _soft),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: Text(d.toUpperCase(),
                                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _soft, letterSpacing: 0.6))),
                              Text('${tree[d]!.length}', style: const TextStyle(fontSize: 12, color: _soft)),
                              Icon(_collapsed.contains(d) ? Icons.expand_more : Icons.expand_less, color: _soft, size: 20),
                            ]),
                          ),
                        )),
                        if (!_collapsed.contains(d)) SliverList.list(children: [for (final e in tree[d]!.values) card(e)]),
                      ]),
                    const SliverToBoxAdapter(child: SizedBox(height: 8)),
                  ]),
                ),
        ),
        // dark action bar
        SafeArea(
          top: false,
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(color: _ink, borderRadius: BorderRadius.circular(16)),
            child: Row(children: [
              Expanded(child: _actionMenu('View', Icons.visibility_outlined, cta: false, kind: 'production')),
              Expanded(child: _actionMenu('Picking', Icons.checklist, cta: false, kind: 'picking')),
              Expanded(flex: 2, child: _actionMenu('Print sheets', Icons.print, cta: true, kind: 'production')),
            ]),
          ),
        ),
      ]),
    );
  }
}
