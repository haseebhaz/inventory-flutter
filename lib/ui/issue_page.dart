// Store ISSUE screen: NEW / To Do requests -> scan / type issued qty -> validate one trip
// (keep balance for next trip or close short) -> delivery slip for the driver.
import '../platform/platform.dart' as plat;

import 'package:flutter/material.dart';

import '../core/services.dart';
import '../core/util.dart';
import '../print/reports.dart' as rp;
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

class IssuePage extends StatefulWidget {
  final AppState app;
  const IssuePage(this.app, {super.key});
  @override
  State<IssuePage> createState() => _IssuePageState();
}

class _Cur {
  final Picking? p; // null = issue without request
  final int? outletId;
  final String outlet;
  _Cur(this.p, this.outletId, this.outlet);
  bool get isNew => p?.state == 'draft';
}

class _IssuePageState extends State<IssuePage> {
  AppState get app => widget.app;
  Service get s => app.service!;
  /// New (sent) requests from this day on; accepted requests and balances are always listed.
  DateTime from = DateTime.now().subtract(const Duration(days: 1));
  bool _fromSet = false;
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
  List<Picking> reqs = [];
  int? sel;
  _Cur? cur;
  List<rp.IssueRow> rows = [];
  final scan = TextEditingController();
  final scanFocus = FocusNode();
  double qty = 1;
  final _qtyCtl = TextEditingController(text: '1'); // kept: typed text survives screen refreshes
  bool setMode = false;
  int vRun = 1;
  int? selRow;
  double? loadSecs;
  /// Accepted requests required more than [oldDays] days ago are hidden until "Show" is tapped.
  static const oldDays = 10;
  List<Picking> _all = [];
  bool showOld = false;
  int get _oldCount => _all.length - _shown(_all).length;
  bool _isOld(Picking p) {
    if (p.state == 'draft') return false;
    final d = utcToLocal(p.raw['scheduled_date']);
    final now = DateTime.now();
    return d != null && d.isBefore(DateTime(now.year, now.month, now.day).subtract(const Duration(days: oldDays)));
  }

  List<Picking> _shown(List<Picking> all) => showOld ? all : all.where((p) => !_isOld(p)).toList();

  @override
  void initState() {
    super.initState();
    // the new-request pop-up and the bell open a request here
    app.openInIssue = (int id) async {
      if (cur?.p?.id == id) return;
      if (_hasTyped &&
          !await confirm(context, 'Open request',
              'Issued quantities for ${cur!.outlet} are not saved and will be lost. Open the new request anyway?')) {
        return;
      }
      setState(() => rows = []); // already confirmed: no second question
      await load(ask: false);
      var i = reqs.indexWhere((p) => p.id == id);
      if (i < 0) {
        // e.g. its shop is not ticked here: open it anyway
        final p = await run(context, () => s.request(id), title: 'Open request');
        if (p != null && (openStates.contains(p.state) || p.state == 'draft') && !p.awaitingShop) {
          setState(() => reqs = [p, ...reqs]);
          i = 0;
        }
      }
      if (i >= 0) {
        await open(i);
      } else if (mounted) {
        toast(context, 'That request is no longer open (accepted / issued already?).');
      }
    };
    WidgetsBinding.instance.addPostFrameCallback((_) => load());
  }

  Future<void> load({bool ask = true}) async {
    if (ask && _hasTyped &&
        !await confirm(context, 'Load requests', 'Issued quantities for ${cur!.outlet} are not saved and will be lost. Load anyway?')) {
      return;
    }
    _addNewShops();
    if (!_fromSet) from = DateTime.now().subtract(const Duration(days: 1));
    // outlet user: every other outlet may ask this one
    final ids = supplierMode ? [for (final o in s.outlets()) if (o['location_id'] != app.myOutlet) o['location_id'] as int] : shops.toList();
    final sw = Stopwatch()..start();
    final r = await run(context, () async {
      // Headings only (fast); a request's lines are read when it is opened.
      // accepted requests and kept balances: always, whatever their required date (late orders, old balances)
      // new requests: from the From day on, no end (orders after the cut-off are for the day after tomorrow)
      final both = await Future.wait([
        s.requests(outletIds: ids, states: openStates, withLines: false, supplier: supplierMode ? app.myOutlet : null),
        s.requests(outletIds: ids, from: from, states: ['draft'], withLines: false, supplier: supplierMode ? app.myOutlet : null),
      ]);
      return [...both[0], ...both[1]];
    }, title: 'Load');
    loadSecs = sw.elapsedMilliseconds / 1000;
    if (r == null || !mounted) return;
    // Direct flow: requests already sent to the shop wait there for Accept - not issuable again.
    // Odoo drafts still being typed are listed (grey) but cannot be opened / accepted yet.
    final list = r.where((p) => (p.state != 'draft' || p.sent || p.entering) && !p.awaitingShop).toList()
      ..sort((a, b) {
        // urgent same-day requests first
        final u = (a.urgent ? 0 : 1).compareTo(b.urgent ? 0 : 1);
        if (u != 0) return u;
        final x = (a.state == 'draft' ? 0 : 1).compareTo(b.state == 'draft' ? 0 : 1);
        if (x != 0) return x;
        final y = a.scheduledDate.compareTo(b.scheduledDate);
        return y != 0 ? y : a.id.compareTo(b.id);
      });
    setState(() {
      _all = list;
      reqs = _shown(list);
      sel = null;
      cur = null;
      rows = [];
    });
  }

  /// Issued quantities as last opened / saved: anything else on screen is unsaved.
  List<double> _base = [];
  bool get _hasTyped => [for (var i = 0; i < rows.length; i++) i].any((i) => rows[i].iss != (i < _base.length ? _base[i] : 0));

  /// Save the issued quantities in Odoo without issuing (like Save in Odoo); continue later on any device.
  Future<void> saveNow() async {
    final c = cur;
    if (c == null) return;
    if (c.p == null) {
      toast(context, 'An issue without request cannot be saved - validate it when ready.');
      return;
    }
    final issued = {for (final r in rows) if (!r.extra) r.product['id'] as int: r.iss};
    final extra = [for (final r in rows) if (r.extra && r.iss > 0) (r.product, r.iss)];
    final p = await run(context, () async {
      await s.saveIssue(c.p!.id, issued, extra: extra);
      return s.request(c.p!.id);
    }, title: 'Save');
    if (p == null || !mounted) return;
    p.late = c.p!.late;
    p.sent = c.p!.sent;
    p.sentAt = c.p!.sentAt;
    final at = reqs.indexWhere((x) => x.id == p.id);
    setState(() {
      if (at >= 0) reqs[at] = p;
      cur = _Cur(p, p.outletId, p.outlet);
      rows = [for (final l in p.lines) rp.IssueRow(l.product, l.code, l.barcode, l.name, l.department, l.uom, l.requested, l.saved, false)];
      _base = [for (final r in rows) r.iss];
    });
    toast(context, 'Saved in Odoo - not issued yet. Open this request again later to continue.');
  }

  Future<void> open(int i) async {
    if (cur?.p?.id == reqs[i].id) return;
    if (reqs[i].entering) {
      toast(context, '${reqs[i].outlet} is still adding products in Odoo. It opens about ${odooMinutesLeft(reqs[i].raw)} min after their last change (tap Load requests).');
      return;
    }
    if (_hasTyped && !await confirm(context, 'Switch request', 'Issued quantities for ${cur!.outlet} are not saved and will be lost. Switch anyway?')) {
      return;
    }
    var p = reqs[i];
    var mustRead = !p.linesLoaded;
    if (supplierMode && p.state == 'draft') {
      // outlet to outlet: opening = accepting (no separate Accept step); the requester can't edit any more
      final ok = await run(context, () => s.markTodo([p.id]), title: 'Open request');
      if (ok == null || !mounted) return;
      mustRead = true;
    }
    if (mustRead) {
      final full = await run(context, () => s.request(p.id), title: 'Open request');
      if (full == null || !mounted) return;
      if (!(openStates.contains(full.state) || full.state == 'draft') || full.awaitingShop) {
        toast(context, 'That request is no longer open (accepted / issued already?). The list is reloaded.');
        await load(ask: false);
        return;
      }
      full.late = p.late;
      full.sent = p.sent;
      full.sentAt = p.sentAt;
      p = full;
      final at = reqs.indexWhere((x) => x.id == p.id);
      if (at >= 0) reqs[at] = p;
    }
    setState(() {
      sel = i;
      cur = _Cur(p, p.outletId, p.outlet);
      // quantities saved earlier (Save) come back
      // outlet supplying another outlet: issued already filled with what was asked - change only the differences
      rows = [
        for (final l in p.lines)
          rp.IssueRow(l.product, l.code, l.barcode, l.name, l.department, l.uom, l.requested, l.saved > 0 ? l.saved : (supplierMode ? l.requested : 0), false)
      ];
      _base = supplierMode ? [for (final _ in rows) 0.0] : [for (final r in rows) r.iss];
      dept = '';
      selRow = null;
    });
    scanFocus.requestFocus();
  }

  /// Outlet user on the Issue page: supplies other outlets (their requests from this outlet, Send to outlet).
  bool get supplierMode => !app.isStore;
  String get sendLabel => supplierMode ? 'Send to outlet' : 'Issue without request';

  Future<bool> newUnrequested() async {
    final outs = [for (final o in s.outlets()) if (!supplierMode || o['location_id'] != app.myOutlet) o];
    if (_hasTyped && !await confirm(context, 'New issue', 'Issued quantities on screen are not saved and will be lost. Continue?')) return false;
    if (!mounted) return false;
    final o = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (c) => SimpleDialog(title: Text(supplierMode ? 'Send from ${s.outletName(app.myOutlet)} to:' : 'No request selected.\nIssue without a request to shop:'), children: [
              for (final o in outs) SimpleDialogOption(onPressed: () => Navigator.pop(c, o), child: Text(str(o['name']))),
            ]));
    if (o == null) return false;
    setState(() {
      sel = null;
      cur = _Cur(null, o['location_id'] as int, str(o['name']));
      rows = [];
    });
    return true;
  }

  // ------------------------------------------------------------ adding quantities
  void _apply(int i, double q, {bool? set}) {
    setState(() {
      (set ?? setMode) ? rows[i].iss = q : rows[i].iss += q;
      selRow = i;
    });
  }

  Future<void> addProduct(Map<String, dynamic> p, {double? setQty, bool confirmExtra = false}) async {
    final i = rows.indexWhere((r) => r.product['id'] == p['id']);
    if (i >= 0) {
      setQty == null ? _apply(i, qty) : _apply(i, setQty, set: true);
      return;
    }
    if (confirmExtra && cur?.p != null &&
        !await confirm(context, 'Not requested', '${p['name']} was not requested by ${cur!.outlet}.\nAdd it as an extra item?')) {
      return;
    }
    setState(() => rows.add(rp.IssueRow(p, str(p['default_code']), str(p['barcode']), str(p['name']), s.departmentOf(p['categ_id']),
        m2oName(p['uom_id']), 0, 0, true)));
    setQty == null ? _apply(rows.length - 1, qty) : _apply(rows.length - 1, setQty, set: true);
  }

  /// Typed text filters the lines as you type (name, variant, code or barcode; every word must match).
  String filter = '';
  /// Department filter ('' = all departments)
  String dept = '';
  List<int> get _visible {
    final words = filter.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    return [
      for (var i = 0; i < rows.length; i++)
        if ((dept.isEmpty || rows[i].dept == dept) &&
            words.every((w) => '${rows[i].name} ${variantOf(rows[i].product)} ${rows[i].code} ${rows[i].barcode}'.toLowerCase().contains(w))) i
    ];
  }

  Future<void> scanEntered() async {
    final text = scan.text.trim();
    scan.clear();
    setState(() => filter = '');
    if (text.isEmpty || cur == null) return;
    for (var i = 0; i < rows.length; i++) {
      if (text == rows[i].barcode || text == rows[i].code) {
        if (dept.isNotEmpty && rows[i].dept != dept) setState(() => dept = ''); // scanned from another department: show it
        _apply(i, qty);
        scanFocus.requestFocus();
        return;
      }
    }
    final hits = [for (var i = 0; i < rows.length; i++) if (rows[i].name.toLowerCase().contains(text.toLowerCase())) i];
    if (hits.length == 1) {
      _apply(hits.first, qty);
      return;
    }
    if (hits.length > 1) {
      setState(() => selRow = hits.first);
      toast(context, "${hits.length} lines match '$text'. Tap the line to type its issued qty.");
      return;
    }
    final p = await run(context, () => s.findProductExact(text), title: 'Scan');
    if (p != null) {
      await addProduct(p, confirmExtra: true);
    } else {
      await findProduct(text);
    }
    scanFocus.requestFocus();
  }

  /// Any shop product -> qty pop-up -> issue list (extra when not requested).
  Future<void> findProduct([String text = '']) async {
    if (cur == null && !await newUnrequested()) return;
    if (!mounted) return;
    final p = await pickProduct(context, s, text: text);
    if (p == null || !mounted) return;
    final i = rows.indexWhere((r) => r.product['id'] == p['id']);
    final r = i >= 0 ? rows[i] : null;
    final dec = await s.uomDecimals(m2oId(p['uom_id']));
    if (!mounted) return;
    final res = await askQty(context, p,
        start: r == null ? 1 : (r.iss > 0 ? r.iss : r.req),
        decimals: dec,
        title: 'Issue quantity',
        note: r != null && r.req > 0 ? 'Requested: ${fmtQty(r.req)}' : 'Not requested by ${cur!.outlet} - added as an extra item');
    if (res != null) await addProduct(p, setQty: res.qty);
  }

  Future<void> tapRow(int i) async {
    setState(() => selRow = i);
    final r = rows[i];
    final dec = await s.uomDecimals(m2oId(r.product['uom_id']));
    if (!mounted) return;
    final res = await askQty(context, r.product, start: r.iss > 0 ? r.iss : r.req, decimals: dec, title: 'Issued quantity',
        note: r.req > 0 ? 'To deliver: ${fmtQty(r.req)}' : 'Extra item (not requested)');
    if (res != null) _apply(i, res.qty, set: true);
  }

  // ------------------------------------------------------------ actions
  Future<void> markSelectedTodo() async {
    final p = cur?.p;
    if (p == null || p.state != 'draft') {
      toast(context, 'Select a NEW request in the list.');
      return;
    }
    final n = await run(context, () => s.markTodo([p.id]), title: 'Accept');
    if (n != null && mounted) toast(context, 'Accepted - the shop is notified and can no longer edit it');
    final id = p.id;
    await load();
    final i = reqs.indexWhere((x) => x.id == id);
    if (i >= 0) await open(i);
  }

  Future<void> markAllTodo() async {
    final news = reqs.where((p) => p.state == 'draft' && !p.entering).toList();
    if (news.isEmpty) {
      toast(context, 'No NEW requests (tap Load requests to refresh).');
      return;
    }
    if (!await confirm(context, 'Accept',
        'Accept all ${news.length} NEW request(s)?\n${news.map((p) => '  ${p.outlet} - ${p.name}').join('\n')}\n\nThe shops can no longer edit them after this.')) {
      return;
    }
    await run(context, () => s.markTodo(news.map((p) => p.id).toList()), title: 'Accept');
    await load();
  }

  Future<void> closeBalance() async {
    final p = cur?.p;
    if (p == null || p.state == 'draft') return;
    final what = p.tripNo > 1 ? 'the remaining balance' : 'this whole request (nothing delivered yet)';
    if (!await confirm(context, 'Close balance', 'No more deliveries for ${p.outlet} / ${p.rootName}?\n\nThis cancels $what; it will show as SHORT in the shortage report.')) {
      return;
    }
    await run(context, () => s.closeBalance(p.id), title: 'Close balance');
    await load();
  }

  void printSheet({bool view = false}) {
    final c = cur;
    if (c == null) return;
    final company = str(app.cfg['company_name']);
    rp.Report b(String fmt) => rp.issueSheet(c.outlet, c.p?.rootName ?? 'no request', c.p?.tripNo ?? 1,
        c.p?.scheduledDate ?? nowUtc(), c.p?.late ?? false, rows, company, run: vRun, requestedBy: c.p?.requestedBy ?? '', note: c.p?.note ?? '');
    view ? viewReport(context, b) : printDialog(context, b, app.cfg.print);
  }

  bool _validating = false;

  /// A second click while validating is ignored.
  Future<void> validate() async {
    if (_validating) return;
    _validating = true;
    try {
      await _validateNow();
    } finally {
      _validating = false;
    }
  }

  /// Short products: Keep (balance on the next trip) or Close (not owed) for each one.
  /// Returns the product ids closed short, or null when cancelled.
  Future<Set<int>?> _shortDialog(String outlet, String request, List<rp.IssueRow> short, String msg) async {
    final close = <int>{};
    int pid(rp.IssueRow r) => r.product['id'] as int;
    return showDialog<Set<int>>(
        context: context,
        builder: (c) => StatefulBuilder(builder: (c, set) {
              final kept = [for (final r in short) if (!close.contains(pid(r))) '${r.name} ${fmtQty(r.req - r.iss)} ${r.uom}'];
              final closed = [for (final r in short) if (close.contains(pid(r))) '${r.name} ${fmtQty(r.req - r.iss)} ${r.uom}'];
              return AlertDialog(
                title: Text('Validate issue · $outlet'),
                content: SizedBox(
                  width: 600,
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('$msg\n\n${request.isEmpty ? '' : '$request · '}${short.length} product(s) short. Choose for each one.',
                        style: const TextStyle(fontSize: 13, color: Brand.muted)),
                    const SizedBox(height: 8),
                    Wrap(spacing: 6, children: [
                      ActionChip(label: const Text('All: keep for next trip'), onPressed: () => set(close.clear)),
                      ActionChip(label: const Text('All: close short'), onPressed: () => set(() => close.addAll(short.map(pid)))),
                    ]),
                    const SizedBox(height: 6),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(children: [
                          for (final r in short)
                            Container(
                              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Brand.border))),
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(children: [
                                Expanded(
                                    child: Text('${r.name}\nReq ${fmtQty(r.req)} · issued ${fmtQty(r.iss)} · short ${fmtQty(r.req - r.iss)} ${r.uom}',
                                        style: const TextStyle(fontSize: 13))),
                                SegmentedButton<bool>(
                                  showSelectedIcon: false,
                                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                                  segments: const [
                                    ButtonSegment(value: false, label: Text('Keep')),
                                    ButtonSegment(value: true, label: Text('Close')),
                                  ],
                                  selected: {close.contains(pid(r))},
                                  onSelectionChanged: (v) => set(() => v.first ? close.add(pid(r)) : close.remove(pid(r))),
                                ),
                              ]),
                            ),
                        ]),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (kept.isNotEmpty)
                      Text('🚚 Next trip (balance): ${kept.join(', ')}', style: const TextStyle(fontSize: 12.5)),
                    if (closed.isNotEmpty)
                      Text('✕ Closed short: ${closed.join(', ')}. The shop is not owed these.',
                          style: const TextStyle(fontSize: 12.5, color: Color(0xFFA32D2D))),
                  ]),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c), child: const Text('Back to issue')),
                  FilledButton(onPressed: () => Navigator.pop(c, {...close}), child: const Text('Confirm and send')),
                ],
              );
            }));
  }

  Future<void> _validateNow() async {
    final c = cur;
    if (c == null) return;
    final short = rows.where((r) => r.iss < r.req).toList();
    final totIss = rows.fold<double>(0.0, (a, r) => a + r.iss), totReq = rows.fold<double>(0.0, (a, r) => a + r.req);
    final msg = 'Load on VEHICLE RUN $vRun for ${c.outlet}?\n\n${c.p == null ? 'Issue WITHOUT REQUEST: ${rows.where((r) => r.iss > 0).length} items, qty ${fmtQty(totIss)}.' : 'Issued qty ${fmtQty(totIss)} of ${fmtQty(totReq)} to deliver.'}';
    var keep = true;
    var closeIds = <int>{};
    if (short.isNotEmpty) {
      // per product: keep the balance for the next trip, or close it short
      final closed = await _shortDialog(c.outlet, c.p?.rootName ?? '', short, msg);
      if (closed == null) return;
      if (closed.length >= short.length) {
        keep = false; // everything closed: like "Close request short"
      } else {
        closeIds = closed;
      }
    } else if (!await confirm(context, 'Validate issue', msg, yes: 'Validate')) {
      return;
    }
    final issued = {for (final r in rows) if (!r.extra) r.product['id'] as int: r.iss};
    final extra = [for (final r in rows) if (r.extra && r.iss > 0) (r.product, r.iss)];
    Picking? done;
    int? balance;
    var issuedOk = false;
    final ok = await run(context, () async {
      var pid = c.p?.id;
      var iss = issued;
      var ext = extra;
      int? created; // issue without request: the transfer made by THIS attempt
      try {
        if (pid == null) {
          if (ext.isEmpty) throw AppError('Add at least one product with an issued quantity.');
          pid = created = await s.createRequest(c.outletId!, nowUtc(), noRequestNote, ext,
              submit: true, allowPending: true, from: supplierMode ? app.myOutlet : null);
          await s.markTodo([pid]); // store's own issue: accepted at once
          iss = {for (final (p, q) in ext) p['id'] as int: q};
          ext = [];
        } else if (c.isNew) {
          await s.markTodo([pid]); // NEW request: accept it first
        }
        final (rid, bo) = await s.issue(pid, iss, extra: ext, keepBalance: keep, run: vRun, closeProducts: closeIds);
        issuedOk = true;
        balance = bo;
        done = await s.request(pid);
        // Production -> shop: not validated yet (the shop does that), so the slip uses the issue time
        if (done!.dateDone.isEmpty) done!.raw['date_done'] = done!.issuedAt ?? nowUtc();
        if (rid != null) done!.receiptName = str((await s.c.read('stock.picking', [rid], ['name'])).first['name']);
        done!.run = vRun;
      } catch (e) {
        if (issuedOk) return true; // issued in Odoo; only reading it back failed - never issue it twice
        if (created != null) {
          // the half-made "issue without request" must not stay behind as goods to deliver
          try {
            await s.c.execute('stock.picking', 'action_cancel', [[created]]);
          } catch (_) {}
        }
        rethrow;
      }
      return true;
    }, title: 'Validate issue');
    if (ok == null || !mounted) return;
    if (done == null) {
      setState(() => rows = []);
      toast(context, 'Issued. Reload the list to see it (the confirmation could not be read back).');
      await load(ask: false);
      return;
    }
    final p = done!;
    final n = p.lines.where((l) => l.issued > 0).length;
    final company = str(app.cfg['company_name']);
    setState(() => rows = []);
    await doneDialog(
        context,
        'Issued',
        '${p.name} issued to ${p.outlet}\ntrip ${p.tripNo} · vehicle run $vRun · $n items${balance != null ? '\nBalance kept for the next trip.' : ''}${s.direct ? '\nThe shop accepts it in Receiving when it arrives.' : ''}\n\n'
            'Print the delivery slip for the driver?\n(All shops of a run together: Reports → Driver dispatch note.)',
        (fmt) => rp.dispatch([rp.Src.p(p)], fmtDt(p.dateDone, time: false), company, run: vRun),
        app.cfg.print);
    await load();
  }

  // ------------------------------------------------------------ UI
  Color? _rowColor(rp.IssueRow r) {
    if (r.iss == 0) return Brand.grey;
    if (r.iss == r.req) return Brand.green;
    return r.iss < r.req ? Brand.yellow : Brand.orange;
  }

  Widget _filters() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(width: 160, child: DateField('New from', from, (d) => setState(() {
                from = d;
                _fromSet = true;
              }))),
          FilledButton(onPressed: load, child: const Text('Load requests')),
          if (!supplierMode) OutlinedButton(onPressed: markAllTodo, child: const Text('Accept all NEW')),
        ]),
        const SizedBox(height: 6),
        if (!supplierMode) ShopChips(s.outlets(), shops, (v) => setState(() => shops = v)),
      ]);

  Widget _list() => ListView.separated(
        itemCount: reqs.length + (_oldCount > 0 || showOld ? 1 : 0),
        separatorBuilder: (_, __) => const SizedBox(height: 4),
        itemBuilder: (c, i) {
          if (i == reqs.length) {
            return Center(
                child: TextButton.icon(
                    icon: Icon(showOld ? Icons.visibility_off : Icons.visibility),
                    label: Text(showOld
                        ? 'Hide accepted requests required more than $oldDays days ago'
                        : '+$_oldCount older accepted request${_oldCount == 1 ? '' : 's'} hidden (required more than $oldDays days ago) - Show'),
                    onPressed: () => setState(() {
                          final id = cur?.p?.id;
                          showOld = !showOld;
                          reqs = _shown(_all);
                          final at = id == null ? -1 : reqs.indexWhere((x) => x.id == id);
                          sel = at >= 0 ? at : null;
                        })));
          }
          final p = reqs[i];
          final isNew = p.state == 'draft';
          return Card(
            color: i == sel ? const Color(0xFFE3EEFF) : (p.entering ? Brand.grey : p.late ? Brand.orange : isNew ? Brand.newBlue : Colors.white),
            child: ListTile(
              dense: true,
              title: Text('${p.outlet}  ·  ${p.name}', style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text('Required ${fmtDt(p.scheduledDate, time: false)}  ·  ${p.tripNo == 1 ? '1st' : 'balance - trip ${p.tripNo}'}'
                  '  ·  ${p.lineCount} products${p.requestedBy.isNotEmpty ? '  ·  by ${p.requestedBy}' : ''}${p.note.isNotEmpty ? '  ·  ${p.note}' : ''}'),
              trailing: Wrap(spacing: 4, children: [
                if (p.urgent) statusChip('URGENT · today', const Color(0xFFF7C1C1)),
                if (p.late && !p.entering) statusChip('LATE', Brand.orange),
                if (p.entering) statusChip('Being entered in Odoo', Brand.grey) else statusChip(isNew ? 'NEW${p.sentAt != null ? ' ${fmtDt(p.sentAt)}' : ''}' : 'Accepted', isNew ? Brand.newBlue : const Color(0xFFE8EEF8)),
              ]),
              onTap: () => open(i),
            ),
          );
        },
      );

  /// Phone request list: one card per request (shop, status, number, date, lines).
  Widget _phoneCards() => ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        itemCount: reqs.length + 1,
        itemBuilder: (c, i) {
          if (i == reqs.length) {
            if (reqs.isEmpty && _oldCount == 0) {
              return const Padding(
                  padding: EdgeInsets.all(30),
                  child: Text('No open requests. Pull down to refresh, or open Filters and tap Load requests.', textAlign: TextAlign.center, style: subStyle));
            }
            if (_oldCount == 0 && !showOld) return const SizedBox(height: 8);
            return TextButton(
                onPressed: () => setState(() {
                      showOld = !showOld;
                      reqs = _shown(_all);
                      sel = null;
                    }),
                child: Text(showOld ? 'Hide accepted requests older than $oldDays days' : '+$_oldCount older accepted hidden - Show'));
          }
          final p = reqs[i];
          final isNew = p.state == 'draft';
          final (label, bg, fg) = p.entering
              ? ('Being entered', const Color(0xFFEEEEEE), Brand.muted)
              : p.urgent
                  ? ('URGENT · today', const Color(0xFFFCEBEB), const Color(0xFFA32D2D))
              : p.late
                  ? ('LATE', const Color(0xFFFAEEDA), const Color(0xFF854F0B))
                  : isNew
                      ? ('NEW', Brand.blueTint, Brand.blueDark)
                      : ('Accepted', const Color(0xFFEAF3DE), const Color(0xFF3B6D11));
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Brand.border)),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => open(i),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text(p.outlet, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
                      Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
                          child: Text(label, style: TextStyle(fontSize: 12, color: fg, fontWeight: FontWeight.w600))),
                    ]),
                    const SizedBox(height: 2),
                    Text('${p.name}${p.tripNo > 1 ? '  ·  balance trip ${p.tripNo}' : ''}', style: subStyle),
                    if (p.note.isNotEmpty)
                      Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text('Note: ${p.note}',
                              maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: Color(0xFF8A5A00), fontWeight: FontWeight.w600))),
                    const SizedBox(height: 4),
                    Row(children: [
                      const Icon(Icons.calendar_today, size: 14, color: Brand.muted),
                      const SizedBox(width: 4),
                      Text(fmtDt(p.scheduledDate, time: false), style: subStyle),
                      const SizedBox(width: 14),
                      const Icon(Icons.list, size: 16, color: Brand.muted),
                      const SizedBox(width: 4),
                      Text('${p.lineCount} products', style: subStyle),
                      if (p.requestedBy.isNotEmpty) ...[
                        const SizedBox(width: 14),
                        Expanded(child: Text(p.requestedBy, maxLines: 1, overflow: TextOverflow.ellipsis, style: subStyle)),
                      ],
                    ]),
                  ]),
                ),
              ),
            ),
          );
        },
      );

  /// Department drop-down: "Cakes (3/12)" = 3 of 12 lines issued.
  Widget _deptFilter() {
    final depts = (rows.map((r) => r.dept).toSet().toList()..sort());
    if (depts.length < 2) return const SizedBox.shrink();
    String lbl(String d) {
      final rs = rows.where((r) => d.isEmpty || r.dept == d);
      return '${d.isEmpty ? 'All departments' : d}  (${rs.where((r) => r.iss > 0).length}/${rs.length})';
    }

    return DropdownButton<String>(
      value: depts.contains(dept) ? dept : '',
      items: [for (final d in ['', ...depts]) DropdownMenuItem(value: d, child: Text(lbl(d)))],
      onChanged: (v) => setState(() => dept = v ?? ''),
    );
  }

  Widget _detail() {
    final c = cur;
    final head = c == null
        ? '${supplierMode ? 'Requests other outlets made from ${s.outletName(app.myOutlet)}: ' : ''}${reqs.length} open requests${loadSecs != null ? ' (loaded in ${loadSecs!.toStringAsFixed(1)} s)' : ''}${reqs.any((p) => p.state == 'draft') ? ' - ${reqs.where((p) => p.state == 'draft').length} NEW (shops can still edit them until you Accept)' : ''}'
        : c.p == null
            ? '${c.outlet}  -  ISSUE WITHOUT REQUEST'
            : '${c.outlet}  -  request ${c.p!.rootName}  -  trip ${c.p!.tripNo}  (required ${fmtDt(c.p!.scheduledDate, time: false)})'
                '${c.p!.urgent ? '   URGENT - for today' : ''}${c.p!.late ? '   LATE' : ''}${c.isNew ? '   NEW - not accepted yet' : ''}';
    final runs = (app.cfg['vehicle_runs'] as num?)?.toInt() ?? 3;
    final done = rows.where((r) => r.iss > 0).length;
    final vis = _visible;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(head, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      if (c?.p != null) noteBanner(c!.p!.note),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(
          child: TextField(
            controller: scan,
            focusNode: scanFocus,
            decoration: InputDecoration(
                hintText: 'Type to find a line (name / code) - or scan a barcode',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: filter.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() {
                              scan.clear();
                              filter = '';
                            }))),
            onChanged: (v) => setState(() => filter = v.trim()),
            onSubmitted: (_) => scanEntered(),
          ),
        ),
        if (plat.isAndroid)
          IconButton(
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: () async {
                final code = await scanWithCamera(context);
                if (code != null) {
                  scan.text = code;
                  await scanEntered();
                }
              }),
        const SizedBox(width: 6),
        SizedBox(
            width: 80,
            child: TextField(
                decoration: const InputDecoration(labelText: 'Qty'),
                controller: _qtyCtl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (v) => qty = parseQty(v) ?? 1)),
      ]),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SegmentedButton<bool>(
          segments: const [ButtonSegment(value: false, label: Text('add qty')), ButtonSegment(value: true, label: Text('set qty'))],
          selected: {setMode},
          onSelectionChanged: (v) => setState(() => setMode = v.first),
        ),
        DropdownButton<int>(
          value: vRun,
          items: [for (var i = 1; i <= runs; i++) DropdownMenuItem(value: i, child: Text('Vehicle run $i'))],
          onChanged: (v) => setState(() => vRun = v ?? 1),
        ),
        OutlinedButton.icon(onPressed: () => findProduct(), icon: const Icon(Icons.add), label: const Text('Find / add product')),
        _deptFilter(),
      ]),
      const SizedBox(height: 6),
      Expanded(
        child: SimpleTable(const [
          TCol('Product', flex: 6), TCol('Variant', flex: 2), TCol('Dept', flex: 2), TCol('UoM', flex: 2),
          TCol('To deliver', flex: 2, right: true), TCol('Issued', flex: 2, right: true),
        ], [
          for (final i in vis)
            [rows[i].name + (rows[i].extra ? '  (extra)' : ''), variantOf(rows[i].product), rows[i].dept, rows[i].uom, fmtQty(rows[i].req), fmtQty(rows[i].iss)]
        ],
            colors: [for (final i in vis) _rowColor(rows[i])],
            selected: selRow == null ? null : (vis.indexOf(selRow!) < 0 ? null : vis.indexOf(selRow!)),
            onTap: (j) => tapRow(vis[j])),
      ),
      const SizedBox(height: 4),
      Text('Lines issued $done/${rows.length}  ·  to deliver ${fmtQty(rows.fold<double>(0.0, (a, r) => a + r.req))}  ·  issued ${fmtQty(rows.fold<double>(0.0, (a, r) => a + r.iss))}'
          '   (green = full, yellow = short, orange = more)', style: const TextStyle(color: Brand.muted, fontSize: 12)),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, alignment: WrapAlignment.end, children: [
        OutlinedButton(
            onPressed: () => setState(() {
                  // with a department chosen: only that department's lines
                  for (final r in rows) {
                    if (!r.extra && (dept.isEmpty || r.dept == dept)) r.iss = r.req;
                  }
                }),
            child: Text('Issued = To deliver (${dept.isEmpty ? 'all' : dept})')),
        OutlinedButton(onPressed: _clearIssued, child: const Text('Clear issued')),
        OutlinedButton.icon(onPressed: () => printSheet(view: true), icon: const Icon(Icons.visibility, size: 18), label: const Text('View')),
        OutlinedButton(onPressed: printSheet, child: const Text('Print issue sheet')),
        if (cur?.isNew == true)
          FilledButton.icon(onPressed: markSelectedTodo, icon: const Icon(Icons.check), label: const Text('Accept'))
        else ...[
          OutlinedButton(onPressed: closeBalance, child: const Text('Close balance')),
          if (cur?.p != null) OutlinedButton.icon(onPressed: saveNow, icon: const Icon(Icons.save_outlined), label: const Text('Save')),
          FilledButton(style: ctaStyle(), onPressed: cur == null ? null : validate, child: const Text('Validate issue')),
        ],
      ]),
    ]);
  }

  /// Clear issued quantities; Undo for a few seconds.
  void _clearIssued() {
    final before = [for (final r in rows) r.iss];
    final same = rows;
    setState(() {
      for (final r in rows) {
        r.iss = 0;
      }
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: const Text('Issued quantities cleared'),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
              label: 'UNDO',
              onPressed: () {
                if (!mounted || !identical(rows, same)) return;
                setState(() {
                  for (var i = 0; i < rows.length && i < before.length; i++) {
                    rows[i].iss = before[i];
                  }
                });
              })));
  }

  /// Camera stays open; each barcode adds the Qty.
  Future<void> _scanMany() => scanContinuous(context, (code) async {
        scan.text = code;
        await scanEntered();
        final r = rows.where((x) => x.barcode == code || x.code == code).firstOrNull;
        return r == null ? code : '${r.name}: issued ${fmtQty(r.iss)} of ${fmtQty(r.req)}';
      });

  // ------------------------------------------------------------ phone layout
  void _fillAll() => setState(() {
        for (final r in rows) {
          if (!r.extra && (dept.isEmpty || r.dept == dept)) r.iss = r.req;
        }
      });

  /// Phone: compact header, one toolbar row, ~10 product rows, bottom bar Save / Validate.
  Widget _detailPhone() {
    final c = cur!;
    final runs = (app.cfg['vehicle_runs'] as num?)?.toInt() ?? 3;
    final done = rows.where((r) => r.iss > 0).length;
    final vis = _visible;
    final depts = (rows.map((r) => r.dept).toSet().toList()..sort());
    String dl(String d) {
      final rs = rows.where((r) => d.isEmpty || r.dept == d);
      return '${d.isEmpty ? 'All depts' : d} (${rs.where((r) => r.iss > 0).length}/${rs.length})';
    }

    final title = c.p == null ? '${c.outlet} · without request' : '${c.outlet} · ${c.p!.rootName.split('/').last} · trip ${c.p!.tripNo}';
    final sub = c.p == null
        ? '$done/${rows.length} products issued'
        : 'Required ${fmtDt(c.p!.scheduledDate, time: false)} · $done/${rows.length} products issued${c.p!.urgent ? ' · URGENT today' : ''}${c.p!.late ? ' · LATE' : ''}${c.isNew ? ' · NEW' : ''}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // header
      Container(
        color: Colors.white,
        padding: const EdgeInsets.fromLTRB(0, 2, 8, 6),
        child: Row(children: [
          IconButton(
              icon: const Icon(Icons.arrow_back, color: Brand.blue),
              onPressed: () async {
                if (_hasTyped && !await confirm(context, 'Back', 'Issued quantities are not saved and will be lost.')) return;
                setState(() {
                  cur = null;
                  sel = null;
                  rows = [];
                });
              }),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            Text(sub, style: TextStyle(fontSize: 12, color: c.p?.late == true ? Brand.cta : Brand.muted)),
          ])),
        ]),
      ),
      if (c.p != null && c.p!.note.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: noteBanner(c.p!.note)),
      // search / scan / qty
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: scan,
              focusNode: scanFocus,
              decoration: InputDecoration(
                  hintText: 'Find line / scan',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: filter.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => setState(() {
                                scan.clear();
                                filter = '';
                              }))),
              onChanged: (v) => setState(() => filter = v.trim()),
              onSubmitted: (_) => scanEntered(),
            ),
          ),
          if (plat.isAndroid) ...[
            const SizedBox(width: 6),
            FilledButton.icon(
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12)),
                onPressed: _scanMany,
                icon: const Icon(Icons.qr_code_scanner, size: 20),
                label: const Text('Scan')),
          ],
          const SizedBox(width: 6),
          SizedBox(
              width: 54,
              child: TextField(
                  decoration: const InputDecoration(hintText: 'Qty'),
                  textAlign: TextAlign.center,
                  controller: _qtyCtl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (v) => qty = parseQty(v) ?? 1)),
        ]),
      ),
      // toolbar chips
      SizedBox(
        height: 44,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(10, 4, 10, 4), children: [
          if (depts.length > 1)
            PopupMenuButton<String>(
              onSelected: (v) => setState(() => dept = v),
              itemBuilder: (_) => [for (final d in ['', ...depts]) PopupMenuItem(value: d, child: Text(dl(d)))],
              child: IgnorePointer(child: PillChip(dl(depts.contains(dept) ? dept : ''), selected: true, dropdown: true)),
            ),
          const SizedBox(width: 6),
          PopupMenuButton<int>(
            onSelected: (v) => setState(() => vRun = v),
            itemBuilder: (_) => [for (var i = 1; i <= runs; i++) PopupMenuItem(value: i, child: Text('Vehicle run $i'))],
            child: IgnorePointer(child: PillChip('Run $vRun', icon: Icons.local_shipping_outlined, dropdown: true)),
          ),
          const SizedBox(width: 6),
          PillChip(setMode ? '= set qty' : '+ add qty', onTap: () => setState(() => setMode = !setMode)),
          const SizedBox(width: 6),
          PillChip('Product', icon: Icons.add, onTap: () => findProduct()),
        ]),
      ),
      // column heads
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: Brand.border), bottom: BorderSide(color: Brand.border))),
        child: const Row(children: [
          Expanded(child: Text('Product', style: TextStyle(fontSize: 12, color: Brand.muted))),
          SizedBox(width: 56, child: Text('Deliver', textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: Brand.muted))),
          SizedBox(width: 72, child: Text('Issued', textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: Brand.muted))),
        ]),
      ),
      // rows
      Expanded(
        child: Container(
          color: Colors.white,
          child: ListView.separated(
            itemCount: vis.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (_, j) {
              final i = vis[j];
              final r = rows[i];
              final v = variantOf(r.product);
              return Material(
                color: i == selRow ? Brand.blueTint : (_rowColor(r) ?? Colors.white),
                child: InkWell(
                  onTap: () => tapRow(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    child: Row(children: [
                      Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(r.name + (r.extra ? '  (extra)' : ''), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                        Text([if (v.isNotEmpty) v, r.dept, r.uom].where((e) => e.isNotEmpty).join(' · '),
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: subStyle),
                      ])),
                      SizedBox(width: 50, child: Text(fmtQty(r.req), textAlign: TextAlign.right, style: const TextStyle(fontSize: 14, fontFeatures: tabular))),
                      const SizedBox(width: 10),
                      Container(
                        width: 76,
                        height: 42,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        alignment: Alignment.centerRight,
                        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Brand.border), borderRadius: BorderRadius.circular(8)),
                        child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                          // status as icon too, not only colour: ✓ full, ! short, ↑ more
                          if (r.iss > 0)
                            Icon(r.iss >= r.req && r.iss == r.req ? Icons.check : (r.iss < r.req ? Icons.priority_high : Icons.arrow_upward),
                                size: 16,
                                color: r.iss == r.req ? const Color(0xFF2E7D32) : (r.iss < r.req ? const Color(0xFF9A6700) : const Color(0xFFB4441C))),
                          const SizedBox(width: 2),
                          Text(fmtQty(r.iss), style: TextStyle(fontSize: 14, fontFeatures: tabular, fontWeight: r.iss > 0 ? FontWeight.bold : FontWeight.normal)),
                        ]),
                      ),
                    ]),
                  ),
                ),
              );
            },
          ),
        ),
      ),
      Container(
        color: Colors.white,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
        child: Text('To deliver ${fmtQty(rows.fold<double>(0.0, (a, r) => a + r.req))}  ·  issued ${fmtQty(rows.fold<double>(0.0, (a, r) => a + r.iss))}',
            style: const TextStyle(fontSize: 12, color: Brand.muted)),
      ),
      bottomBar([
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_horiz),
          onSelected: (v) {
            switch (v) {
              case 'fill':
                _fillAll();
              case 'clear':
                _clearIssued();
              case 'view':
                printSheet(view: true);
              case 'print':
                printSheet();
              case 'close':
                closeBalance();
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: 'fill', child: Text('Issued = To deliver (${dept.isEmpty ? 'all' : dept})')),
            const PopupMenuItem(value: 'clear', child: Text('Clear issued')),
            const PopupMenuItem(value: 'view', child: Text('View issue sheet')),
            const PopupMenuItem(value: 'print', child: Text('Print issue sheet')),
            if (!c.isNew) const PopupMenuItem(value: 'close', child: Text('Close balance')),
          ],
        ),
        const SizedBox(width: 6),
        if (c.isNew)
          Expanded(child: FilledButton.icon(style: ctaStyle(), onPressed: markSelectedTodo, icon: const Icon(Icons.check), label: const Text('Accept')))
        else ...[
          if (c.p != null) ...[
            Expanded(child: OutlinedButton.icon(onPressed: saveNow, icon: const Icon(Icons.save_outlined), label: const Text('Save'))),
            const SizedBox(width: 8),
          ],
          Expanded(flex: 2, child: FilledButton(style: ctaStyle(), onPressed: validate, child: const Text('Validate issue'))),
        ],
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (cur != null && !isWide(context)) return _detailPhone();
    if (cur == null && isWide(context)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _filters(),
        const SizedBox(height: 8),
        Expanded(child: _list()),
        Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
                onPressed: () => findProduct(), icon: const Icon(Icons.add), label: Text(sendLabel))),
      ]);
    }
    if (cur == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(color: Colors.white, child: ExpansionTile(title: const Text('Filters'), initiallyExpanded: false, children: [Padding(padding: const EdgeInsets.all(8), child: _filters())])),
        Expanded(child: RefreshIndicator(onRefresh: () => load(ask: false), child: _phoneCards())),
        bottomBar([
          Expanded(child: OutlinedButton.icon(onPressed: () => findProduct(), icon: const Icon(Icons.add), label: Text(sendLabel))),
        ]),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
              onPressed: () async {
                if (_hasTyped && !await confirm(context, 'Back', 'Issued quantities are not saved and will be lost.')) return;
                setState(() {
                  cur = null;
                  sel = null;
                  rows = [];
                });
              },
              icon: const Icon(Icons.arrow_back),
              label: const Text('Requests'))),
      Expanded(child: isWide(context) ? Panel(child: _detail()) : _detail()),
    ]);
  }
}
