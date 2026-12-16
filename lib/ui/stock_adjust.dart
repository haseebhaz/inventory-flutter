// Stock section: Adjustments tab - count products in your own locations and correct on hand.
// Uses Odoo's physical inventory: "Save counts" stores counted quantities (on hand does not change),
// "Apply" (Inventory Administrator only) makes Odoo's adjustment moves, with a reason.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../core/stock_service.dart';
import '../core/util.dart';
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

final _money = NumberFormat('#,##0.00');

class StockAdjustPage extends StatefulWidget {
  final AppState app;
  const StockAdjustPage(this.app, {super.key});
  @override
  State<StockAdjustPage> createState() => _StockAdjustPageState();
}

class _StockAdjustPageState extends State<StockAdjustPage> {
  AppState get app => widget.app;
  StockService get st => app.stock!;

  List<SRec> locs = [], cats = [];
  int? loc, cat;
  final search = TextEditingController();
  final reason = TextEditingController(text: 'Stock count');
  bool onlyCounted = false, onlyDiff = false, includeZero = false;
  bool admin = false, loading = false;
  List<CountLine> lines = [];
  /// typed but not saved yet: line -> text field
  final Map<CountLine, TextEditingController> edits = {};

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    search.dispose();
    reason.dispose();
    for (final c in edits.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Own stock only: an outlet its own location, the main store its warehouses that are not outlets.
  Future<void> _init() async {
    final r = await run(context, () async {
      final s = app.service!;
      final roots = <int>[];
      if (!app.isStore && app.myOutlet != null) {
        roots.add(app.myOutlet!);
      } else {
        for (final w in await st.warehouses()) {
          final l = m2oId(w['lot_stock_id']);
          if (l != null && !s.outletLocIds.contains(l)) roots.add(l);
        }
      }
      return (await st.locationsUnder(roots), await st.categories(), await st.isInventoryAdmin());
    }, title: 'Adjustments');
    if (r == null || !mounted) return;
    setState(() {
      locs = r.$1;
      cats = r.$2;
      admin = r.$3;
      loc = locs.isEmpty ? null : locs.first['id'] as int;
    });
    load();
  }

  Future<void> load() async {
    if (loc == null) return;
    if (_unsaved > 0 && !await confirm(context, 'Adjustments', 'You have $_unsaved count(s) not saved. Load anyway and lose them?')) return;
    setState(() => loading = true);
    final r = await run(context, () => st.countLines(loc!, categId: cat, search: search.text, includeZero: includeZero), title: 'Adjustments');
    if (!mounted) return;
    setState(() {
      loading = false;
      for (final c in edits.values) {
        c.dispose();
      }
      edits.clear();
      if (r != null) lines = r;
    });
  }

  TextEditingController _ctl(CountLine l) =>
      edits.putIfAbsent(l, () => TextEditingController(text: l.counted == null ? '' : fmtQty(l.counted)));

  /// What is typed now (null = empty), and whether it differs from what Odoo has.
  double? _typed(CountLine l) {
    final t = edits[l]?.text.trim();
    if (t == null) return l.counted;
    return t.isEmpty ? null : double.tryParse(t.replaceAll(',', '.'));
  }

  bool _changed(CountLine l) => edits.containsKey(l) && _typed(l) != l.counted;
  int get _unsaved => lines.where(_changed).length;

  List<CountLine> get _shown => [
        for (final l in lines)
          if ((!onlyCounted || _typed(l) != null) && (!onlyDiff || ((_typed(l) ?? l.onHand) - l.onHand).abs() > 1e-9)) l
      ];

  /// Saved counts that differ from on hand - what Apply would change.
  List<CountLine> get _toApply => [for (final l in lines) if (l.counted != null && !_changed(l)) l];

  Future<bool> _save() async {
    final ch = {for (final l in lines) if (_changed(l)) l: _typed(l)};
    final bad = [for (final l in lines) if (edits.containsKey(l) && edits[l]!.text.trim().isNotEmpty && _typed(l) == null) l.name];
    if (bad.isNotEmpty) {
      await message(context, 'Adjustments', 'Not a number: ${bad.join(', ')}');
      return false;
    }
    if (ch.isEmpty) return true;
    final ok = await run(context, () async {
      await st.saveCounts(ch);
      return true;
    }, title: 'Save counts');
    if (ok != true || !mounted) return false;
    setState(() {
      for (final l in ch.keys) {
        edits.remove(l)?.dispose();
      }
    });
    toast(context, '${ch.length} count(s) saved in Odoo. On hand changes when they are applied.');
    return true;
  }

  Future<void> _apply() async {
    if (!await _save() || !mounted) return;
    final ls = _toApply;
    if (ls.isEmpty) {
      toast(context, 'No saved counts to apply.');
      return;
    }
    final changes = ls.where((l) => (l.diff ?? 0).abs() > 1e-9).toList();
    final value = changes.fold<double>(0, (a, l) => a + (l.diff ?? 0) * l.cost);
    if (reason.text.trim().isEmpty) reason.text = 'Stock count';
    final ok = await confirm(
        context,
        'Apply counts',
        'Change on hand for ${changes.length} product(s) in ${_locName(loc)}'
            '${ls.length > changes.length ? ' (${ls.length - changes.length} counted with no difference)' : ''}.\n\n'
            'Value of the change: ${_money.format(value)}\nReason: ${reason.text.trim()}\n\nThis cannot be undone from the app.',
        yes: 'Apply');
    if (!ok || !mounted) return;
    final done = await run(context, () async {
      await st.applyCounts(ls, reason.text);
      return true;
    }, title: 'Apply counts');
    if (done == true && mounted) {
      toast(context, 'Applied: ${changes.length} product(s) adjusted in Odoo.');
      load();
    }
  }

  String _locName(int? id) => str(locs.firstWhere((l) => l['id'] == id, orElse: () => {})['complete_name']);

  @override
  Widget build(BuildContext context) {
    final phone = MediaQuery.sizeOf(context).width < 700;
    final shown = _shown;
    final pend = _toApply.where((l) => (l.diff ?? 0).abs() > 1e-9).length;
    final value = _toApply.fold<double>(0, (a, l) => a + (l.diff ?? 0) * l.cost);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: phone ? double.infinity : 280,
              child: DropdownButtonFormField<int>(
                isExpanded: true,
                key: ValueKey('loc$loc'),
                initialValue: loc,
                decoration: const InputDecoration(labelText: 'Location (your stock only)', isDense: true),
                items: [for (final l in locs) DropdownMenuItem(value: l['id'] as int, child: Text(str(l['complete_name']), overflow: TextOverflow.ellipsis))],
                onChanged: (v) {
                  loc = v;
                  load();
                },
              ),
            ),
            SizedBox(
              width: phone ? double.infinity : 240,
              child: DropdownButtonFormField<int?>(
                isExpanded: true,
                key: ValueKey('cat$cat'),
                initialValue: cat,
                decoration: const InputDecoration(labelText: 'Category', isDense: true),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('All categories')),
                  for (final c in cats) DropdownMenuItem<int?>(value: c['id'] as int, child: Text(str(c['complete_name']), overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) {
                  cat = v;
                  load();
                },
              ),
            ),
            SizedBox(
              width: phone ? double.infinity : 260,
              child: TextField(
                controller: search,
                decoration: InputDecoration(
                    labelText: 'Search product, code or barcode',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), onPressed: load)),
                onSubmitted: (_) => load(),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 4, children: [
            FilterChip(label: Text('Only counted (${lines.where((l) => _typed(l) != null).length})'), selected: onlyCounted,
                onSelected: (v) => setState(() => onlyCounted = v)),
            FilterChip(label: const Text('Only differences'), selected: onlyDiff, onSelected: (v) => setState(() => onlyDiff = v)),
            FilterChip(label: const Text('Include zero stock'), selected: includeZero, onSelected: (v) {
              includeZero = v;
              load();
            }),
          ]),
          const SizedBox(height: 6),
          _head(phone),
          Expanded(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                    ? const Center(child: Text('No products for this filter.', style: TextStyle(color: Brand.muted)))
                    : ListView.separated(
                        itemCount: shown.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) => _row(shown[i], phone),
                      ),
          ),
          const Divider(height: 1),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.end, children: [
            if (admin)
              SizedBox(
                width: phone ? double.infinity : 260,
                child: TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (shown in Odoo)', isDense: true)),
              ),
            Text(
                admin
                    ? '$pend saved change(s) · value ${_money.format(value)}'
                    : 'Counts are applied by an Inventory Administrator',
                style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
            OutlinedButton.icon(
                onPressed: _unsaved == 0 ? null : _save,
                icon: const Icon(Icons.save_outlined),
                label: Text('Save counts${_unsaved == 0 ? '' : ' ($_unsaved)'}')),
            if (admin)
              FilledButton.icon(
                  onPressed: (_toApply.isEmpty && _unsaved == 0) ? null : _apply,
                  icon: const Icon(Icons.check),
                  label: Text('Apply${pend == 0 ? '' : ' $pend change(s)'}')),
          ]),
        ]),
      ),
    );
  }

  Widget _head(bool phone) => Container(
        color: const Color(0xFFF1F3F8),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Row(children: [
          const Expanded(child: Text('Product', style: TextStyle(fontWeight: FontWeight.w600, color: Brand.muted))),
          SizedBox(width: phone ? 66 : 84, child: const Text('On hand', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w600, color: Brand.muted))),
          SizedBox(width: phone ? 74 : 92, child: const Text('Counted', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w600, color: Brand.muted))),
          SizedBox(width: phone ? 64 : 80, child: Text(phone ? 'Diff.' : 'Difference', textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w600, color: Brand.muted))),
        ]),
      );

  Widget _row(CountLine l, bool phone) {
    final typed = _typed(l);
    final d = typed == null ? null : typed - l.onHand;
    final changed = _changed(l);
    return Container(
      color: changed ? const Color(0xFFEAF1FF) : (d != null && d.abs() > 1e-9 ? const Color(0xFFFFF8E6) : null),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.name, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (l.code.isNotEmpty || l.location.isNotEmpty)
              Text([if (l.code.isNotEmpty) l.code, if (l.location.isNotEmpty && l.locationId != loc) l.location].join(' · '),
                  style: const TextStyle(fontSize: 11.5, color: Brand.muted)),
          ]),
        ),
        SizedBox(width: phone ? 66 : 84, child: Text('${fmtQty(l.onHand)} ${l.uom}', textAlign: TextAlign.right)),
        SizedBox(
          width: phone ? 74 : 92,
          child: Padding(
            padding: const EdgeInsets.only(left: 8),
            child: TextField(
              controller: _ctl(l),
              textAlign: TextAlign.right,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
              decoration: InputDecoration(isDense: true, hintText: '–', suffixText: changed ? '•' : null),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ),
        SizedBox(
          width: 80,
          child: Text(
            d == null ? '' : d.abs() < 1e-9 ? '0' : '${d > 0 ? '+' : '−'}${fmtQty(d.abs())} ${l.uom}',
            textAlign: TextAlign.right,
            style: TextStyle(
                fontWeight: FontWeight.w600,
                color: d == null || d.abs() < 1e-9 ? Brand.muted : (d < 0 ? const Color(0xFFA32D2D) : const Color(0xFF2E7D32))),
          ),
        ),
      ]),
    );
  }
}
