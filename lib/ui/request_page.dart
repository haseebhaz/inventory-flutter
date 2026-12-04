// Outlet REQUEST screen: scan / search / categories / favourites -> request lines -> review -> send.
// One pending request per shop: it opens the pending one until the store accepts it.
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/config.dart';
import '../core/services.dart';
import '../core/util.dart';
import '../print/printer.dart' as prn;
import '../print/reports.dart' as rp;
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

typedef P = Map<String, dynamic>;

class ReqLine {
  P product;
  double qty;
  ReqLine(this.product, this.qty);
}

class RequestPage extends StatefulWidget {
  final AppState app;
  const RequestPage(this.app, {super.key});
  @override
  State<RequestPage> createState() => _RequestPageState();
}

class _RequestPageState extends State<RequestPage> {
  AppState get app => widget.app;
  Service get s => app.service!;
  int? outlet;
  late DateTime reqDate;
  final note = TextEditingController();
  final scan = TextEditingController();
  final scanFocus = FocusNode();
  double scanQty = 1;
  final _scanQtyCtl = TextEditingController(text: '1'); // kept: typed text survives screen refreshes
  int? editingId;
  bool readonly = false;
  String status = 'New request';
  List<ReqLine> lines = [];
  int? selLine;

  List<P> searchResults = [];
  String catFilter = '';
  List<P> catProducts = [];
  final Set<String> openCats = {};
  List<P> favs = [];
  Map<int, P> favProducts = {};
  String favMode = 'all';
  List<({int productId, int count, double qty})> fast = [];
  int? favSel;

  @override
  void initState() {
    super.initState();
    outlet = app.isStore ? (s.outlets().isNotEmpty ? s.outlets().first['location_id'] as int : null) : app.myOutlet;
    reqDate = cutoffInfo(app.cfg).$1;
    app.openInRequest = (ch) => _openChain(ch);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    try {
      s.checkSetup();
    } catch (e) {
      if (mounted) setState(() => status = '$e');
      return;
    }
    await _liveFilter();
    await _loadCats();
    await _reloadFavs();
    await newRequest(confirmDiscard: false);
  }

  // ------------------------------------------------------------ data
  Future<void> _liveFilter({bool force = false}) async {
    try {
      if (force) await s.allProducts(force: true);
      final r = await s.filterProducts(scan.text);
      if (mounted) setState(() => searchResults = r);
    } catch (_) {}
  }

  Future<void> _loadCats({bool force = false}) async {
    try {
      if (force) await s.allProducts(force: true);
      final r = catFilter.trim().isEmpty ? await s.allProducts() : await s.filterProducts(catFilter, limit: 100000);
      if (mounted) setState(() => catProducts = r);
    } catch (_) {}
  }

  Future<void> _reloadFavs() async {
    favs = await Favourites.get(outlet);
    try {
      favProducts = await s.productsByIds(favs.map((f) => f['product_id'] as int));
      if (favMode == 'fast' && outlet != null) {
        fast = await s.fastMovers(outlet!);
        favProducts.addAll(await s.productsByIds(fast.map((f) => f.productId)));
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  String get _cutoffText {
    final (_, after) = cutoffInfo(app.cfg);
    final t = str(app.cfg['cutoff_time']);
    return after
        ? 'After $t - late order: delivery tomorrow evening at the earliest, or the day after.'
        : 'Order before $t for delivery tomorrow.';
  }

  // ------------------------------------------------------------ lines
  void _addLine(P p, double q) {
    if (readonly) {
      toast(context, 'This request is already accepted by the store. Tap New to start another.');
      return;
    }
    final i = lines.indexWhere((l) => l.product['id'] == p['id']);
    setState(() {
      if (i >= 0) {
        lines[i].qty += q;
        selLine = i;
      } else {
        lines.add(ReqLine(p, q));
        selLine = lines.length - 1;
      }
    });
  }

  void _setLine(P p, double q) {
    final i = lines.indexWhere((l) => l.product['id'] == p['id']);
    setState(() {
      if (i >= 0) {
        q > 0 ? lines[i].qty = q : lines.removeAt(i);
      } else if (q > 0) {
        lines.add(ReqLine(p, q));
      }
    });
  }

  void _removeSelected() {
    if (readonly || selLine == null || selLine! >= lines.length) return;
    final n = lines[selLine!].product['name'];
    setState(() {
      lines.removeAt(selLine!);
      selLine = lines.isEmpty ? null : selLine!.clamp(0, lines.length - 1);
    });
    toast(context, 'Removed: $n');
  }

  /// [exact]: this very variant (a favourite or a line of the request); otherwise a product with
  /// several variants first asks which one (e.g. Sponge 60x40: Black / White).
  Future<void> productTapped(P? tapped, {P? fav, bool exact = false}) async {
    if (tapped == null) {
      toast(context, 'This item is no longer a shop product in Odoo.');
      return;
    }
    var p = tapped;
    if (readonly) {
      toast(context, 'This request is already accepted by the store. Tap New to start another.');
      return;
    }
    if (!exact) {
      final vs = await s.variantsOf(p);
      if (vs.length > 1) {
        if (!mounted) return;
        final inReq = _inReq;
        final v = await showDialog<P>(
            context: context,
            builder: (c) => SimpleDialog(title: Text('${p['name']}\nChoose the variant'), children: [
                  for (final x in vs)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(c, x),
                      child: Row(children: [
                        Expanded(child: Text(variantOf(x).isEmpty ? pname(x) : variantOf(x), style: const TextStyle(fontSize: 16))),
                        if (inReq[x['id']] != null)
                          Text(fmtQty(inReq[x['id']]), style: const TextStyle(fontWeight: FontWeight.bold, color: Brand.blueDark)),
                      ]),
                    ),
                ]));
        if (v == null) return;
        p = v;
      }
    }
    final f = favs.where((x) => x['product_id'] == p['id']).firstOrNull;
    final cur = lines.where((l) => l.product['id'] == p['id']).firstOrNull?.qty;
    final dec = await s.uomDecimals(m2oId(p['uom_id']));
    if (!mounted) return;
    final r = await askQty(context, p, start: cur ?? numOf(f?['qty']).clamp(1, double.infinity).toDouble(), decimals: dec, isFav: f != null);
    if (r == null) return;
    _setLine(p, r.qty);
    if (outlet != null) {
      if (r.fav && f == null) {
        await Favourites.add(outlet!, p);
      } else if (!r.fav && f != null) {
        await Favourites.remove(outlet!, p['id'] as int);
      }
      await _reloadFavs();
    }
  }

  Future<void> _scanEntered([String? code]) async {
    final text = (code ?? scan.text).trim();
    if (text.isEmpty) return;
    final p = await run(context, () => s.findProductExact(text), title: 'Scan');
    if (p != null) {
      _addLine(p, scanQty);
      scan.clear();
      await _liveFilter();
      scanFocus.requestFocus();
      return;
    }
    final found = await s.filterProducts(text);
    setState(() => searchResults = found);
    if (found.isEmpty && mounted) toast(context, "No shop product found for '$text'.");
    if (found.length == 1) {
      await productTapped(found.first, exact: true);
      scan.clear();
    }
  }

  // ------------------------------------------------------------ request lifecycle
  void _setMode(bool ro, String st) => setState(() {
        readonly = ro;
        status = st;
      });

  Future<void> newRequest({bool confirmDiscard = true}) async {
    if (confirmDiscard && lines.isNotEmpty && !readonly && editingId == null &&
        !await confirm(context, 'New request', 'Discard the lines on screen?')) return;
    setState(() {
      editingId = null;
      lines = [];
      note.clear();
      reqDate = cutoffInfo(app.cfg).$1;
      selLine = null;
    });
    _setMode(false, 'New request');
    await _openPending();
  }

  /// One pending request per shop: continue it instead of starting a new one.
  Future<bool> _openPending() async {
    if (outlet == null) return false;
    try {
      final pend = await s.pendingRequest(outlet!);
      if (pend == null) return false;
      final ch = (await s.chains(rootIds: [pend['id'] as int])).first;
      await _openChain(ch,
          st: 'Pending request ${ch.name} (${ch.state}) - add or change items here. '
              'A new request is possible after the store accepts it.');
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _openChain(Chain ch, {String? st}) async {
    final allowed = await s.productsByIds(ch.lines.map((l) => l.productId));
    final draft = ch.state == stDraft || ch.state == stSent;
    setState(() {
      lines = [for (final l in ch.lines) ReqLine(allowed[l.productId] ?? {'id': l.productId, 'name': l.name, 'default_code': l.code, 'uom_id': l.product['uom_id']}, l.requested)];
      note.text = ch.note;
      final d = utcToLocal(ch.scheduledDate);
      if (d != null) reqDate = dateOnly(d);
      editingId = draft ? ch.id : null;
      if (app.isStore && ch.outletId != null) outlet = ch.outletId;
      selLine = null;
    });
    final hint = ch.state == stDraft
        ? ' (not sent yet)'
        : ch.state == stSent
            ? ' - you can still change it and send again'
            : ' (read only)';
    _setMode(!draft, st ?? '${ch.name} - ${ch.state}$hint');
    app.go(0);
  }

  Future<void> _repeatLast() async {
    if (outlet == null) return;
    final r = await run(context, () => s.lastRequestLines(outlet!), title: 'Repeat last');
    if (r == null) return;
    final (ch, ls) = r;
    if (ch == null) {
      if (mounted) toast(context, 'No earlier request found for this shop.');
      return;
    }
    if (lines.isNotEmpty && !readonly &&
        !await confirm(context, 'Repeat last', 'Replace the lines on screen with ${ch.name} (${fmtDt(ch.scheduledDate, time: false)})?')) {
      return;
    }
    if (readonly) await newRequest(confirmDiscard: false);
    setState(() => lines = [for (final (p, q) in ls) ReqLine(p, q)]);
    if (mounted) toast(context, 'Copied ${ls.length} lines from ${ch.name} - adjust and submit');
  }

  Future<void> _loadFavourites([List<P>? only]) async {
    final list = only ?? favs;
    if (list.isEmpty) {
      toast(context, "No favourites yet. Tap a product and tick ★ Favourite.");
      return;
    }
    if (readonly) await newRequest(confirmDiscard: false);
    final allowed = await s.productsByIds(list.map((f) => f['product_id'] as int));
    final missing = <String>[];
    for (final f in list) {
      final p = allowed[f['product_id']];
      p == null ? missing.add(str(f['name'])) : _addLine(p, numOf(f['qty']));
    }
    if (missing.isNotEmpty && mounted) await message(context, 'Favourites', 'No longer shop products, skipped:\n${missing.join('\n')}');
  }

  String get _schedUtc => toOdoo(DateTime(reqDate.year, reqDate.month, reqDate.day, 6));

  bool _saving = false;

  /// A second click while saving is ignored (double click = two requests otherwise).
  Future<void> _save(bool submit) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _saveNow(submit);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveNow(bool submit) async {
    final ls = [for (final l in lines) if (l.qty > 0) (l.product, l.qty)];
    if (ls.isEmpty) {
      toast(context, 'Enter a quantity for at least one item.');
      return;
    }
    final today = dateOnly(DateTime.now());
    if (!app.isStore && !reqDate.isAfter(today)) {
      await message(context, 'Request', 'Required date must be tomorrow or later.');
      return;
    }
    final (earliest, _) = cutoffInfo(app.cfg);
    final late = reqDate.isBefore(earliest);
    if (submit && !await _review(ls, late)) return;
    int? pid;
    Rec? pend;
    final ok = await run(context, () async {
      if (editingId != null) {
        await s.updateDraftRequest(editingId!, _schedUtc, note.text.trim(), ls, submit: submit);
        pid = editingId;
      } else {
        try {
          pid = await s.createRequest(outlet!, _schedUtc, note.text.trim(), ls, submit: submit);
        } on PendingRequestExists catch (e) {
          pend = e.pending;
        }
      }
      return true;
    }, title: 'Save request');
    if (ok == null) return;
    if (pend != null) {
      await _pendingConflict(pend!, ls);
      return;
    }
    final p = await s.request(pid!);
    if (!mounted) return;
    if (submit) {
      await message(context, 'Request', 'Request ${p?.name} sent to the store.\n\nYou can still open it and change it until the store accepts it.');
      await newRequest(confirmDiscard: false);
    } else {
      setState(() => editingId = pid);
      _setMode(false, 'Draft ${p?.name} (not yet sent to store)');
    }
  }

  Future<void> _pendingConflict(Rec pend, List<(P, double)> mine) async {
    final ans = await choose(context, 'Request already pending',
        'This shop already has a pending request ${pend['name']} (required ${fmtDt(pend['scheduled_date'], time: false)}).\n\n'
            'Only one request can be pending until the store accepts it. What do you want to do with the lines on screen?',
        'Add my lines to it', 'Open it');
    if (ans == null) return;
    final ch = (await s.chains(rootIds: [pend['id'] as int])).first;
    await _openChain(ch, st: ans == 0 ? '${ch.name}: your lines were added - check and send.' : null);
    if (ans == 0) {
      for (final (p, q) in mine) {
        _addLine(p, q);
      }
    }
  }

  Future<bool> _review(List<(P, double)> ls, bool late) async {
    final company = str(app.cfg['company_name']);
    final by = await run(context, () => s.myName(), title: 'Review') ?? '';
    if (!mounted) return false;
    rp.Report build(String fmt) =>
        rp.requestReview(s.outletName(outlet), fmtDate(reqDate), note.text.trim(), ls, company, late: late, requestedBy: by);
    return await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
                  title: const Text('Review request before sending'),
                  content: SizedBox(
                    width: 640,
                    height: 460,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(s.outletName(outlet), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                      Text('Required: ${fmtDate(reqDate)}${note.text.trim().isEmpty ? '' : '\nNote: ${note.text.trim()}'}'),
                      if (late)
                        Text('LATE ORDER (after ${app.cfg['cutoff_time']}): the store may deliver it tomorrow evening or the day after.',
                            style: const TextStyle(color: Brand.red, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      Expanded(
                          child: SimpleTable(const [TCol('Product', flex: 6), TCol('UoM', flex: 2), TCol('Qty', flex: 2, right: true)],
                              [for (final (p, q) in ls) [str(p['name']), m2oName(p['uom_id']), fmtQty(q)]])),
                      const SizedBox(height: 6),
                      Text('${ls.length} items · total qty ${fmtQty(ls.fold<double>(0.0, (a, e) => a + e.$2))}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ]),
                  ),
                  actions: [
                    OutlinedButton(onPressed: () => run(context, () => prn.printThermal(build('thermal'), app.cfg.print)), child: const Text('🖨 80mm')),
                    OutlinedButton(onPressed: () => run(context, () => prn.printA4(build('a4'), app.cfg.print)), child: const Text('🖨 A4')),
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Back to edit')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('✔ Confirm and send')),
                  ],
                )) ??
        false;
  }

  // ------------------------------------------------------------ favourites
  Future<void> _favMove(int step) async {
    if (favMode != 'all' || favSel == null) return;
    final items = [...favs];
    final it = items.removeAt(favSel!);
    final pos = (favSel! + step).clamp(0, items.length);
    items.insert(pos, it);
    await Favourites.save(outlet!, items);
    favSel = pos;
    await _reloadFavs();
  }

  Future<void> _favSetQty() async {
    if (favSel == null || favMode != 'all') {
      toast(context, 'Select a favourite first (My order view).');
      return;
    }
    final f = favs[favSel!];
    final p = favProducts[f['product_id']] ?? {'name': f['name'], 'uom_id': [0, f['uom']], 'default_code': f['code']};
    final r = await askQty(context, p, start: numOf(f['qty']), title: 'Default qty', note: '0 = leave empty, you type it each day');
    if (r == null) return;
    final items = [...favs];
    items[favSel!] = {...f, 'qty': r.qty};
    await Favourites.save(outlet!, items);
    await _reloadFavs();
  }

  Future<void> _favExport() async {
    final data = XFile.fromData(Uint8List.fromList(utf8.encode(await Favourites.exportJson(outlet!))),
        mimeType: 'application/json', name: 'favourites.json');
    if (prn.isWeb) {
      await data.saveTo('favourites.json'); // browser download
    } else {
      final loc = await getSaveLocation(suggestedName: 'favourites.json');
      if (loc == null) return;
      await data.saveTo(loc.path);
    }
    if (mounted) toast(context, 'Exported');
  }

  Future<void> _favImport() async {
    final f = await openFile(acceptedTypeGroups: [const XTypeGroup(label: 'JSON', extensions: ['json'])]);
    if (f == null) return;
    if (!mounted || !await confirm(context, 'Import', "Replace this shop's favourites with the file?")) return;
    final ok = await run(context, () async {
      await Favourites.importJson(outlet!, utf8.decode(await f.readAsBytes(), allowMalformed: true));
      return true;
    }, title: 'Import favourites');
    if (ok == true) await _reloadFavs();
  }

  // ------------------------------------------------------------ UI parts
  Map<int, double> get _inReq => {for (final l in lines) l.product['id'] as int: l.qty};

  /// One row per product: variants of the same product are chosen after tapping it.
  (List<P>, Map<int, int>) _oneRowPerProduct(List<P> items) {
    final count = <int, int>{};
    for (final p in items) {
      final t = m2oId(p['product_tmpl_id']) ?? -(p['id'] as int);
      count[t] = (count[t] ?? 0) + 1;
    }
    final seen = <int>{};
    return (items.where((p) => seen.add(m2oId(p['product_tmpl_id']) ?? -(p['id'] as int))).toList(), count);
  }

  String _variantNote(P p, Map<int, int> count) {
    final n = count[m2oId(p['product_tmpl_id']) ?? -(p['id'] as int)] ?? 1;
    return n > 1 ? '$n variants' : '';
  }

  Widget _productList(List<P> all, {Map<int, String>? info, bool showStar = true}) {
    final (items, vcount) = _oneRowPerProduct(all);
    final inReq = _inReq;
    final favIds = favs.map((f) => f['product_id']).toSet();
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (c, i) {
        final p = items[i];
        final q = inReq[p['id']];
        return ListTile(
          dense: true,
          title: Text('${showStar && favIds.contains(p['id']) ? '★ ' : ''}${p['name']}'),
          subtitle: Text([m2oName(p['uom_id']), _variantNote(p, vcount), if (info?[p['id']] != null) info![p['id']]!]
              .where((e) => e.isNotEmpty)
              .join('  ·  ')),
          trailing: q != null ? Text(fmtQty(q), style: const TextStyle(fontWeight: FontWeight.bold, color: Brand.blueDark, fontSize: 16)) : null,
          onTap: () => productTapped(p),
        );
      },
    );
  }

  Widget _searchTab() => Column(children: [
        Row(children: [
          Expanded(
            child: TextField(
              controller: scan,
              focusNode: scanFocus,
              autofocus: prn.isWindows,
              decoration: const InputDecoration(hintText: 'Type name / item code, or scan barcode', prefixIcon: Icon(Icons.search)),
              onChanged: (_) => _liveFilter(),
              onSubmitted: (_) => _scanEntered(),
            ),
          ),
          if (prn.isAndroid)
            IconButton(
                icon: const Icon(Icons.qr_code_scanner),
                onPressed: () async {
                  final code = await scanWithCamera(context);
                  if (code != null) await _scanEntered(code);
                }),
          const SizedBox(width: 6),
          SizedBox(
            width: 86,
            child: TextField(
              decoration: const InputDecoration(labelText: 'Qty / scan'),
              controller: _scanQtyCtl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (v) => scanQty = parseQty(v) ?? 1,
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Expanded(child: _productList(searchResults)),
        Row(children: [
          const Expanded(child: Text('Tap a product to enter its quantity.', style: TextStyle(color: Brand.muted, fontSize: 12))),
          TextButton.icon(onPressed: () => _liveFilter(force: true), icon: const Icon(Icons.refresh, size: 16), label: const Text('Refresh')),
        ]),
      ]);

  /// Category list: only the last level of each branch, products under it.
  Widget _catTab() {
    final groups = <String, List<P>>{};
    final paths = <String, List<String>>{};
    for (final p in catProducts) {
      var parts = m2oName(p['categ_id']).split('/').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      if (parts.length > 1 && parts.first.toLowerCase() == 'all') parts = parts.sublist(1);
      if (parts.isEmpty) parts = ['No category'];
      final key = parts.join('/');
      groups.putIfAbsent(key, () => []).add(p);
      paths[key] = parts;
    }
    final leafCount = <String, int>{};
    for (final pa in paths.values) {
      leafCount[pa.last] = (leafCount[pa.last] ?? 0) + 1;
    }
    String label(String k) {
      final pa = paths[k]!;
      return (leafCount[pa.last]! > 1 && pa.length > 1) ? '${pa.last} (${pa[pa.length - 2]})' : pa.last;
    }

    final keys = groups.keys.toList()..sort((a, b) => label(a).toLowerCase().compareTo(label(b).toLowerCase()));
    final filtering = catFilter.trim().isNotEmpty;
    final inReq = _inReq;
    final favIds = favs.map((f) => f['product_id']).toSet();
    return Column(children: [
      Row(children: [
        Expanded(
            child: TextField(
                decoration: const InputDecoration(hintText: 'Filter by name / code', prefixIcon: Icon(Icons.filter_list)),
                onChanged: (v) {
                  catFilter = v;
                  _loadCats();
                })),
        IconButton(onPressed: () => _loadCats(force: true), icon: const Icon(Icons.refresh)),
      ]),
      const SizedBox(height: 6),
      Expanded(
        child: ListView(children: [
          for (final k in keys) ...[
            ListTile(
              dense: true,
              tileColor: const Color(0xFFF3F5F9),
              leading: Icon(openCats.contains(k) || filtering ? Icons.expand_more : Icons.chevron_right),
              title: Text('${label(k)}   (${groups[k]!.length})', style: const TextStyle(fontWeight: FontWeight.bold)),
              onTap: () => setState(() => openCats.contains(k) ? openCats.remove(k) : openCats.add(k)),
            ),
            if (openCats.contains(k) || filtering)
              for (final p in _oneRowPerProduct(groups[k]!..sort((a, b) => str(a['name']).toLowerCase().compareTo(str(b['name']).toLowerCase()))).$1)
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 40, right: 12),
                  title: Text('${favIds.contains(p['id']) ? '★ ' : ''}${p['name']}'),
                  subtitle: Text([m2oName(p['uom_id']), _variantNote(p, _oneRowPerProduct(groups[k]!).$2)].where((e) => e.isNotEmpty).join('  ·  ')),
                  trailing: inReq[p['id']] != null
                      ? Text(fmtQty(inReq[p['id']]), style: const TextStyle(fontWeight: FontWeight.bold, color: Brand.blueDark, fontSize: 16))
                      : null,
                  onTap: () => productTapped(p),
                ),
          ],
        ]),
      ),
      Row(children: [
        TextButton(onPressed: () => setState(() => openCats.addAll(keys)), child: const Text('Expand all')),
        TextButton(onPressed: () => setState(openCats.clear), child: const Text('Collapse all')),
      ]),
    ]);
  }

  Widget _favTab() {
    final inReq = _inReq;
    Widget body;
    if (favMode == 'fast') {
      final favIds = favs.map((f) => f['product_id']).toSet();
      body = ListView.separated(
        itemCount: fast.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (c, i) {
          final x = fast[i];
          final p = favProducts[x.productId];
          return ListTile(
            dense: true,
            title: Text('${favIds.contains(x.productId) ? '★ ' : ''}${p == null ? '?' : pname(p)}'),
            subtitle: Text('${m2oName(p?['uom_id'])}  ·  requested ${x.count}× · ${fmtQty(x.qty)} in 30 days'),
            trailing: inReq[x.productId] != null ? Text(fmtQty(inReq[x.productId]), style: const TextStyle(fontWeight: FontWeight.bold, color: Brand.blueDark)) : null,
            onTap: () => productTapped(p, exact: true),
          );
        },
      );
    } else if (favMode == 'category') {
      final groups = <String, List<P>>{};
      for (final f in favs) {
        final p = favProducts[f['product_id']];
        if (p == null) continue;
        final parts = m2oName(p['categ_id']).split('/').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        groups.putIfAbsent(parts.isEmpty ? 'No category' : parts.last, () => []).add(p);
      }
      final keys = groups.keys.toList()..sort();
      body = ListView(children: [
        for (final k in keys) ...[
          ListTile(dense: true, tileColor: const Color(0xFFF3F5F9), title: Text('$k   (${groups[k]!.length})', style: const TextStyle(fontWeight: FontWeight.bold))),
          for (final p in groups[k]!)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 30, right: 12),
              title: Text(pname(p)),
              subtitle: Text(m2oName(p['uom_id'])),
              trailing: inReq[p['id']] != null ? Text(fmtQty(inReq[p['id']]), style: const TextStyle(fontWeight: FontWeight.bold, color: Brand.blueDark)) : null,
              onTap: () => productTapped(p, exact: true),
            ),
        ],
      ]);
    } else {
      body = ReorderableListView.builder(
        buildDefaultDragHandles: true,
        itemCount: favs.length,
        onReorder: (a, b) async {
          final items = [...favs];
          if (b > a) b--;
          items.insert(b, items.removeAt(a));
          await Favourites.save(outlet!, items);
          favSel = b;
          await _reloadFavs();
        },
        itemBuilder: (c, i) {
          final f = favs[i];
          final p = favProducts[f['product_id']];
          return Material(
            key: ValueKey(f['product_id']),
            color: i == favSel ? const Color(0xFFE3EEFF) : Colors.white,
            child: ListTile(
              dense: true,
              title: Text(str(f['name']), style: TextStyle(color: p == null ? Brand.muted : null)),
              subtitle: Text([str(f['code']), str(f['uom']), if (numOf(f['qty']) > 0) 'default ${fmtQty(numOf(f['qty']))}'].where((e) => e.isNotEmpty).join('  ·  ')),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (inReq[f['product_id']] != null)
                  Text(fmtQty(inReq[f['product_id']]), style: const TextStyle(fontWeight: FontWeight.bold, color: Brand.blueDark)),
                const SizedBox(width: 26),
              ]),
              onTap: () {
                setState(() => favSel = i);
                productTapped(p, fav: f, exact: true);
              },
              onLongPress: () => setState(() => favSel = i),
            ),
          );
        },
      );
    }
    return Column(children: [
      DropdownButtonFormField<String>(
        initialValue: favMode,
        decoration: const InputDecoration(labelText: 'Show'),
        items: const [
          DropdownMenuItem(value: 'all', child: Text('My order - all favourites')),
          DropdownMenuItem(value: 'category', child: Text('By category')),
          DropdownMenuItem(value: 'fast', child: Text('Fast moving - this shop, last 30 days')),
        ],
        onChanged: (v) {
          favMode = v ?? 'all';
          _reloadFavs();
        },
      ),
      const SizedBox(height: 6),
      Expanded(child: body),
      Wrap(spacing: 4, runSpacing: 4, children: [
        if (favMode == 'all') ...[
          IconButton(tooltip: 'Top', onPressed: () => _favMove(-999), icon: const Icon(Icons.vertical_align_top)),
          IconButton(tooltip: 'Up', onPressed: () => _favMove(-1), icon: const Icon(Icons.arrow_upward)),
          IconButton(tooltip: 'Down', onPressed: () => _favMove(1), icon: const Icon(Icons.arrow_downward)),
          IconButton(tooltip: 'Bottom', onPressed: () => _favMove(999), icon: const Icon(Icons.vertical_align_bottom)),
          OutlinedButton(onPressed: _favSetQty, child: const Text('Default qty')),
        ],
        FilledButton(onPressed: () => _loadFavourites(), child: const Text('Load ALL into request')),
        PopupMenuButton<String>(
          onSelected: (v) => v == 'export' ? _favExport() : _favImport(),
          itemBuilder: (_) => const [PopupMenuItem(value: 'export', child: Text('Export…')), PopupMenuItem(value: 'import', child: Text('Import…'))],
        ),
      ]),
    ]);
  }

  Widget _productsPanel() => DefaultTabController(
        length: 3,
        child: Panel(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: Column(children: [
            TabBar(labelPadding: const EdgeInsets.symmetric(horizontal: 4), tabs: [fitTab('Search'), fitTab('Categories'), fitTab('★ Favourites')]),
            Expanded(child: TabBarView(children: [for (final w in [_searchTab(), _catTab(), _favTab()]) Padding(padding: const EdgeInsets.only(top: 12), child: w)])),
          ]),
        ),
      );

  Widget _requestPanel() {
    final n = lines.where((l) => l.qty > 0).length;
    final shopField = app.isStore
        ? DropdownButtonFormField<int>(
            key: ValueKey('shop$outlet'),
            initialValue: outlet,
            decoration: const InputDecoration(labelText: 'Shop'),
            items: [for (final o in s.outlets()) DropdownMenuItem(value: o['location_id'] as int, child: Text(str(o['name'])))],
            onChanged: (v) async {
              outlet = v;
              await _reloadFavs();
              if (lines.isEmpty || editingId != null || readonly) await newRequest(confirmDiscard: false);
            },
          )
        : InputDecorator(decoration: const InputDecoration(labelText: 'Shop'), child: Text(s.outletName(outlet)));
    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: shopField),
          const SizedBox(width: 8),
          Expanded(
              child: readonly
                  ? InputDecorator(decoration: const InputDecoration(labelText: 'Required date'), child: Text(fmtDate(reqDate)))
                  : DateField('Required date', reqDate, (d) => setState(() => reqDate = d))),
        ]),
        Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(_cutoffText, style: TextStyle(fontSize: 12, color: cutoffInfo(app.cfg).$2 ? Brand.red : Brand.muted))),
        TextField(controller: note, enabled: !readonly, decoration: const InputDecoration(labelText: 'Note')),
        const SizedBox(height: 6),
        Text(status, style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        Expanded(
          child: Focus(
            onKeyEvent: (node, e) {
              if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.delete) {
                _removeSelected();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: SimpleTable(
              const [TCol('Product', flex: 6), TCol('Variant', flex: 2), TCol('UoM', flex: 2), TCol('Qty', flex: 2, right: true)],
              [for (final l in lines) [str(l.product['name']), variantOf(l.product), m2oName(l.product['uom_id']), fmtQty(l.qty)]],
              colors: [for (final l in lines) l.qty == 0 ? Brand.grey : null],
              selected: selLine,
              onTap: (i) {
                setState(() => selLine = i);
                productTapped(lines[i].product, exact: true);
              },
              onLongPress: (i) => setState(() => selLine = i),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text('$n items with qty  ·  total qty ${fmtQty(lines.fold<double>(0.0, (a, l) => a + l.qty))}'
            '${n < lines.length ? '   (lines with 0 qty are skipped)' : ''}', style: const TextStyle(color: Brand.muted)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, alignment: WrapAlignment.end, children: [
          OutlinedButton(onPressed: () => newRequest(), child: const Text('New')),
          OutlinedButton(onPressed: _repeatLast, child: const Text('Repeat last')),
          OutlinedButton(onPressed: () => _loadFavourites(), child: const Text('Load favourites')),
          OutlinedButton(onPressed: _removeSelected, child: const Text('Remove line')),
          OutlinedButton(onPressed: () => setState(() => lines.removeWhere((l) => l.qty == 0)), child: const Text('Clear 0-qty')),
          OutlinedButton(onPressed: readonly ? null : () => _save(false), child: const Text('Save draft')),
          FilledButton(onPressed: readonly ? null : () => _save(true), child: const Text('Submit to store')),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (isWide(context)) {
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(flex: 5, child: _productsPanel()),
        const SizedBox(width: 12),
        Expanded(flex: 7, child: _requestPanel()),
      ]);
    }
    return DefaultTabController(
      length: 2,
      child: Column(children: [
        TabBar(labelPadding: const EdgeInsets.symmetric(horizontal: 4), tabs: [fitTab('Add items'), fitTab('Request (${lines.length})')]),
        const SizedBox(height: 6),
        Expanded(child: TabBarView(children: [_productsPanel(), _requestPanel()])),
      ]),
    );
  }
}
