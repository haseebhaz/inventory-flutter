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
  /// Outlet to outlet: request from this outlet instead of the main store (null = main store).
  int? fromOutlet;
  bool get _o2o => app.cfg['flow'] == 'direct';
  List<Map<String, dynamic>> get _sources => [for (final o in s.outlets()) if (o['location_id'] != outlet) o];

  Future<void> _setFrom(int? v) async {
    if (v == fromOutlet) return;
    // a new (unsaved) list stays; a pending request of the other source opens instead
    final keep = editingId == null && !readonly ? [...lines] : null;
    setState(() => fromOutlet = v);
    await newRequest(confirmDiscard: false);
    if (keep != null && keep.isNotEmpty && editingId == null && mounted) setState(() => lines = keep);
  }

  String get _fromName => fromOutlet == null ? 'Main store' : s.outletName(fromOutlet);

  Widget _fromChip() {
    if (!_o2o) return const SizedBox.shrink();
    if (readonly || editingId != null) return PillChip('From: $_fromName', icon: Icons.arrow_forward);
    return PopupMenuButton<int>(
      onSelected: (v) => _setFrom(v < 0 ? null : v),
      itemBuilder: (_) => [
        const PopupMenuItem(value: -1, child: Text('Main store (default)')),
        for (final o in _sources) PopupMenuItem(value: o['location_id'] as int, child: Text(str(o['name']))),
      ],
      child: IgnorePointer(child: PillChip('From: $_fromName', icon: Icons.arrow_forward, dropdown: true, selected: fromOutlet != null)),
    );
  }
  late DateTime reqDate;
  final note = TextEditingController();
  final scan = TextEditingController();
  final scanFocus = FocusNode();
  double scanQty = 1;
  final _scanQtyCtl = TextEditingController(text: '1'); // kept: typed text survives screen refreshes
  int? editingId;
  /// required date of the request opened for editing, and whether it is an urgent one
  DateTime? _origDate;
  bool _editingUrgent = false;
  DateTime get _today => dateOnly(DateTime.now());
  /// outlet's urgent same-day request (a new one, or an urgent one being edited)
  bool get _isUrgent => !app.isStore && dateOnly(reqDate) == _today && (editingId == null || _editingUrgent);

  /// Required date picked: today means an urgent request (outlets), as a separate request.
  Future<void> _setDate(DateTime d) async {
    d = dateOnly(d);
    if (app.isStore || d != _today) {
      setState(() => reqDate = d);
      return;
    }
    if (!allowUrgent(app.cfg)) {
      await message(context, 'Request', 'Required date must be tomorrow or later.');
      return;
    }
    if (editingId != null && !_editingUrgent && _origDate != _today) {
      final ok = await confirm(context, 'Urgent request for today',
          'Start a separate URGENT request for today?\n\nYour pending request stays as it is for ${fmtDate(_origDate ?? reqDate)}.');
      if (ok) _newUrgent();
      return;
    }
    setState(() => reqDate = d);
  }

  /// Empty urgent request for today (does not open the pending normal request).
  void _newUrgent() {
    setState(() {
      editingId = null;
      _origDate = null;
      _editingUrgent = false;
      lines = [];
      note.clear();
      reqDate = _today;
      selLine = null;
    });
    _setMode(false, 'URGENT request for today');
  }

  Widget _urgentBanner() => !_isUrgent
      ? const SizedBox.shrink()
      : Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 4),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(color: const Color(0xFFFCEBEB), borderRadius: BorderRadius.circular(8)),
          child: const Text('⚡ Urgent – for today. The store is alerted when you send it.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFFA32D2D), fontWeight: FontWeight.w600)),
        );

  /// Confirm an urgent request; the optional reason goes into the note. false = not sent.
  Future<bool> _confirmUrgent() async {
    final reason = TextEditingController();
    final ans = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Row(children: [Icon(Icons.bolt, color: Color(0xFFA32D2D)), SizedBox(width: 6), Text('Urgent request for today?')]),
              content: SizedBox(
                width: 380,
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Normal requests are for tomorrow (order before ${str(app.cfg['cutoff_time'])}). '
                      'Use urgent only when products are needed today.', style: const TextStyle(fontSize: 13, color: Brand.muted)),
                  const SizedBox(height: 10),
                  TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (optional)', hintText: 'Ran out of aprons')),
                ]),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, 'tomorrow'), child: const Text('Change to tomorrow')),
                FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: const Color(0xFFE8344E)),
                    onPressed: () => Navigator.pop(c, 'send'),
                    child: const Text('Send urgent')),
              ],
            ));
    final r = reason.text.trim();
    reason.dispose();
    if (ans == 'tomorrow') {
      setState(() => reqDate = cutoffInfo(app.cfg).$1);
      return false;
    }
    if (ans != 'send') return false;
    if (r.isNotEmpty && !note.text.contains(r)) note.text = note.text.trim().isEmpty ? r : '$r / ${note.text.trim()}';
    return true;
  }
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
  /// phone: chosen chip - '★' favourites, '' all products, else a category
  String? _phoneCat;
  /// phone review screen rebuilds with every change on this page
  final _tick = ValueNotifier(0);
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _tick.value++;
  }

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
      _origDate = null;
      _editingUrgent = false;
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
      final pend = await s.pendingRequest(outlet!, from: fromOutlet);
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
      _origDate = d == null ? null : dateOnly(d);
      _editingUrgent = ch.urgent;
      fromOutlet = s.supplierOf(ch.root);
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
    if (mounted) toast(context, 'Copied ${ls.length} products from ${ch.name} - adjust and submit');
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
    final today = _today;
    final urgent = _isUrgent;
    if (!app.isStore) {
      // a request already dated today (e.g. made yesterday for today) can still be changed
      final keepsOwnDate = editingId != null && _origDate == dateOnly(reqDate);
      if (dateOnly(reqDate).isBefore(today) && !keepsOwnDate) {
        await message(context, 'Request', 'Required date must be tomorrow or later.');
        return;
      }
      if (dateOnly(reqDate) == today && !urgent && !keepsOwnDate) {
        await message(context, 'Request', 'Required date must be tomorrow or later.');
        return;
      }
      if (urgent && !allowUrgent(app.cfg)) {
        await message(context, 'Request', 'Urgent same-day requests are switched off in Settings. Choose tomorrow or later, or call the store.');
        return;
      }
    }
    if (submit && urgent && !await _confirmUrgent()) return;
    final (earliest, _) = cutoffInfo(app.cfg);
    final late = !urgent && reqDate.isBefore(earliest);
    if (submit && !await _review(ls, late)) return;
    int? pid;
    Rec? pend;
    final ok = await run(context, () async {
      if (editingId != null) {
        await s.updateDraftRequest(editingId!, _schedUtc, note.text.trim(), ls, submit: submit, urgent: app.isStore ? null : urgent);
        pid = editingId;
      } else {
        try {
          pid = await s.createRequest(outlet!, _schedUtc, note.text.trim(), ls, submit: submit, from: fromOutlet, urgent: urgent);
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
      await message(context, 'Request',
          '${urgent ? 'URGENT request' : 'Request'} ${p?.name} sent to the store.\n\nYou can still open it and change it until the store accepts it.');
      await newRequest(confirmDiscard: false);
    } else {
      setState(() {
        editingId = pid;
        _origDate = dateOnly(reqDate);
        _editingUrgent = urgent;
      });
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
              if (fromOutlet == outlet) fromOutlet = null;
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
                  : DateField('Required date', reqDate, (d) => _setDate(d))),
        ]),
        Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(_cutoffText, style: TextStyle(fontSize: 12, color: cutoffInfo(app.cfg).$2 ? Brand.red : Brand.muted))),
        _urgentBanner(),
        if (_o2o) Padding(padding: const EdgeInsets.only(bottom: 6), child: Align(alignment: Alignment.centerLeft, child: _fromChip())),
        TextField(
            controller: note,
            enabled: !readonly,
            maxLines: 2,
            minLines: 1,
            decoration: const InputDecoration(labelText: 'Note for the store (optional)', hintText: 'Special message, e.g. "Need by 7am"')),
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
          FilledButton(style: ctaStyle(), onPressed: readonly ? null : () => _save(true), child: Text(_isUrgent ? 'Submit urgent' : 'Submit to store')),
        ]),
      ]),
    );
  }

  // ------------------------------------------------------------ phone layout
  String _leafCat(P p) {
    final parts = m2oName(p['categ_id']).split('/').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    return parts.isEmpty ? 'No category' : parts.last;
  }

  Widget _shopChip() {
    if (!app.isStore || readonly) return PillChip(s.outletName(outlet), icon: Icons.storefront_outlined);
    return PopupMenuButton<int>(
      onSelected: (v) async {
        outlet = v;
        if (fromOutlet == outlet) fromOutlet = null;
        await _reloadFavs();
        if (lines.isEmpty || editingId != null || readonly) await newRequest(confirmDiscard: false);
        setState(() {});
      },
      itemBuilder: (_) => [for (final o in s.outlets()) PopupMenuItem(value: o['location_id'] as int, child: Text(str(o['name'])))],
      child: IgnorePointer(child: PillChip(s.outletName(outlet), icon: Icons.storefront_outlined, dropdown: true)),
    );
  }

  /// Phone: one screen - search, category chips, + / − qty + on each product, Review at the bottom.
  Widget _phoneProducts() {
    final favIds = favs.map((f) => f['product_id']).toSet();
    final cats = (catProducts.map(_leafCat).toSet().toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())));
    final chip = _phoneCat ?? (favs.isNotEmpty ? '★' : '');
    final searching = scan.text.trim().isNotEmpty;
    List<P> list;
    if (searching) {
      list = searchResults;
    } else if (chip == '★') {
      list = [for (final f in favs) if (favProducts[f['product_id']] != null) favProducts[f['product_id']]!];
    } else {
      list = [for (final p in catProducts) if (chip.isEmpty || _leafCat(p) == chip) p]
        ..sort((a, b) => str(a['name']).toLowerCase().compareTo(str(b['name']).toLowerCase()));
    }
    final (items, vcount) = _oneRowPerProduct(list);
    final inReq = _inReq;
    final tmplQty = <int, double>{};
    for (final l in lines) {
      final t = m2oId(l.product['product_tmpl_id']) ?? -(l.product['id'] as int);
      tmplQty[t] = (tmplQty[t] ?? 0) + l.qty;
    }
    final n = lines.where((l) => l.qty > 0).length;
    final tot = lines.fold<double>(0.0, (a, l) => a + l.qty);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        color: Colors.white,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 6, runSpacing: 6, children: [
            _shopChip(),
            _fromChip(),
            readonly ? PillChip(fmtDate(reqDate), icon: Icons.calendar_today) : DateChip(reqDate, (d) => _setDate(d)),
          ]),
          const SizedBox(height: 4),
          Text(_cutoffText, style: TextStyle(fontSize: 12, color: cutoffInfo(app.cfg).$2 ? Brand.cta : Brand.muted)),
          _urgentBanner(),
          if (status != 'New request')
            Padding(padding: const EdgeInsets.only(top: 2), child: Text(status, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Brand.blueDark))),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: scan,
              focusNode: scanFocus,
              decoration: InputDecoration(
                  hintText: 'Name, code or barcode',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: searching
                      ? IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            scan.clear();
                            _liveFilter();
                          })
                      : null),
              onChanged: (_) => _liveFilter(),
              onSubmitted: (_) => _scanEntered(),
            ),
          ),
          if (prn.isAndroid) ...[
            const SizedBox(width: 6),
            FilledButton.icon(
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12)),
                onPressed: () => scanContinuous(context, (code) async {
                      await _scanEntered(code);
                      final l = lines.where((x) => str(x.product['barcode']) == code || str(x.product['default_code']) == code).firstOrNull;
                      return l == null ? code : '${l.product['name']}: ${fmtQty(l.qty)}';
                    }),
                icon: const Icon(Icons.qr_code_scanner, size: 20),
                label: const Text('Scan')),
          ],
        ]),
      ),
      if (!searching)
        SizedBox(
          height: 44,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(10, 4, 10, 4), children: [
            for (final k in ['★', '', ...cats]) ...[
              PillChip(k == '★' ? 'Favourites' : (k.isEmpty ? 'All' : k),
                  icon: k == '★' ? Icons.star_border : null, selected: chip == k, onTap: () => setState(() => _phoneCat = k)),
              const SizedBox(width: 6),
            ],
          ]),
        ),
      Expanded(
        child: Container(
          color: Colors.white,
          child: items.isEmpty
              ? Center(
                  child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(chip == '★' && !searching ? 'No favourites yet. Choose All or a category, tap a product and tick Favourite.' : 'No products found.',
                          textAlign: TextAlign.center, style: const TextStyle(color: Brand.muted))))
              : RefreshIndicator(
                  onRefresh: () async {
                    await _liveFilter(force: true);
                    await _loadCats();
                    await _reloadFavs();
                  },
                  child: ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final p = items[i];
                    final t = m2oId(p['product_tmpl_id']) ?? -(p['id'] as int);
                    final multi = (vcount[t] ?? 1) > 1;
                    final q = multi ? tmplQty[t] : inReq[p['id']];
                    final has = q != null && q > 0;
                    final f = favs.where((x) => x['product_id'] == p['id']).firstOrNull;
                    Widget trailing;
                    if (multi) {
                      trailing = Row(mainAxisSize: MainAxisSize.min, children: [
                        if (has) Text(fmtQty(q), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Brand.blueDark)),
                        const SizedBox(width: 8),
                        addButton(() => productTapped(p)),
                      ]);
                    } else if (has) {
                      trailing = QtyStepper(q,
                          onMinus: () => readonly ? _addLine(p, 0) : _setLine(p, q - 1 < 0 ? 0 : q - 1),
                          onPlus: () => _addLine(p, 1),
                          onTapQty: () => productTapped(p, exact: true));
                    } else {
                      trailing = addButton(() => _addLine(p, numOf(f?['qty']) > 0 ? numOf(f?['qty']) : 1));
                    }
                    return Material(
                      color: has ? Brand.blueTint : Colors.white,
                      child: InkWell(
                        onTap: () => productTapped(p, exact: !multi),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
                          child: Row(children: [
                            Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('${favIds.contains(p['id']) ? '★ ' : ''}${p['name']}',
                                  maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 14, fontWeight: has ? FontWeight.w600 : FontWeight.normal)),
                              Text([_leafCat(p), m2oName(p['uom_id']), _variantNote(p, vcount)].where((e) => e.isNotEmpty).join(' · '),
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: subStyle),
                            ])),
                            trailing,
                          ]),
                        ),
                      ),
                    );
                  },
                )),
        ),
      ),
      bottomBar([
        Expanded(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$n item${n == 1 ? '' : 's'} · qty ${fmtQty(tot)}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          Text(readonly ? 'Accepted by the store - read only' : (editingId != null ? 'Saved request - changes not sent yet' : 'Not saved yet'),
              style: subStyle),
        ])),
        FilledButton.icon(onPressed: _openReview, icon: const Icon(Icons.arrow_forward), label: const Text('Review')),
      ]),
    ]);
  }

  void _openReview() {
    Navigator.of(context).push(MaterialPageRoute(
        builder: (rc) => Scaffold(
              appBar: AppBar(title: const Text('Review request')),
              body: AnimatedBuilder(animation: _tick, builder: (_, __) => _reviewBody(rc)),
            )));
  }

  Widget _reviewBody(BuildContext rc) {
    final shown = [for (var i = 0; i < lines.length; i++) i];
    final n = lines.where((l) => l.qty > 0).length;
    final tot = lines.fold<double>(0.0, (a, l) => a + l.qty);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        color: Colors.white,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${s.outletName(outlet)} · required ${fmtDate(reqDate)}', style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(status, style: const TextStyle(fontSize: 12, color: Brand.blueDark)),
        ]),
      ),
      Expanded(
        child: Container(
          color: Colors.white,
          child: lines.isEmpty
              ? const Center(child: Text('No products yet - go back and tap + on a product.', style: TextStyle(color: Brand.muted)))
              : ListView.separated(
                  itemCount: shown.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, j) {
                    final l = lines[shown[j]];
                    final v = variantOf(l.product);
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                      child: Row(children: [
                        Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(str(l.product['name']), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                          Text([if (v.isNotEmpty) v, m2oName(l.product['uom_id'])].join(' · '), style: subStyle),
                        ])),
                        if (readonly)
                          Padding(padding: const EdgeInsets.only(right: 12), child: Text(fmtQty(l.qty), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)))
                        else ...[
                          QtyStepper(l.qty,
                              onMinus: () => _setLine(l.product, l.qty - 1 < 0 ? 0 : l.qty - 1),
                              onPlus: () => _addLine(l.product, 1),
                              onTapQty: () => productTapped(l.product, exact: true)),
                          IconButton(
                              icon: const Icon(Icons.close, color: Brand.muted),
                              onPressed: () => setState(() => lines.removeWhere((x) => identical(x, l)))),
                        ],
                      ]),
                    );
                  },
                ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
        child: TextField(
            controller: note,
            enabled: !readonly,
            maxLines: 3,
            minLines: 1,
            decoration: const InputDecoration(labelText: 'Note for the store (optional)', hintText: 'Special message, e.g. "Need by 7am"')),
      ),
      SizedBox(
        height: 44,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(10, 4, 10, 4), children: [
          PillChip('Repeat last', icon: Icons.repeat, onTap: _repeatLast),
          const SizedBox(width: 6),
          PillChip('Load favourites', icon: Icons.star_border, onTap: () => _loadFavourites()),
          const SizedBox(width: 6),
          PillChip('New request', icon: Icons.add, onTap: () => newRequest()),
          const SizedBox(width: 6),
          PillChip('Clear 0-qty', icon: Icons.cleaning_services_outlined, onTap: () => setState(() => lines.removeWhere((l) => l.qty == 0))),
        ]),
      ),
      bottomBar([
        Expanded(child: Text('$n items · qty ${fmtQty(tot)}', style: const TextStyle(fontWeight: FontWeight.w600))),
        OutlinedButton(onPressed: readonly ? null : () => _save(false), child: const Text('Save draft')),
        const SizedBox(width: 8),
        FilledButton(
            style: ctaStyle(),
            onPressed: readonly
                ? null
                : () async {
                    await _save(true);
                    if (lines.isEmpty && rc.mounted) Navigator.of(rc).maybePop();
                  },
            child: Text(_isUrgent ? 'Submit urgent' : 'Submit')),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (!isWide(context)) return _phoneProducts();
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
