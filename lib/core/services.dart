// Business logic on top of native Odoo 18 internal transfers (stock.picking / stock.move).
// Same records and markers as the Python Windows app, so both apps work on the same data.
//
// 1. REQUEST  (outlet): transfer Store -> Transit, origin "SR/<outlet_loc_id>/<outlet name>".
//                       Draft = saved; "|SENT@<utc>" at the end = sent, still editable.
// 2. MARK TO DO (store): Odoo action_confirm - shop can't edit any more.
// 3. ISSUE    (store): one TRIP = the open transfer validated with the loaded qty. Short -> Odoo
//                       backorder (balance for the next trip) or cancelled (closed short).
// 4. RECEIPT  (auto):  per trip, Transit -> Outlet, origin "SRR/<outlet>/<issue ref>/R<run>".
// 5. RECEIVE  (outlet): validated when the shop accepts.
// A request "chain" = the original transfer + its backorders = one outlet request.
import 'dart:convert';
import 'odoo_client.dart';
import 'config.dart';
import 'util.dart';

const reqPrefix = 'SR/';
const rcvPrefix = 'SRR/';
const openStates = ['confirmed', 'waiting', 'assigned'];
const noRequestNote = 'Issued by store without request';
const stDraft = 'Draft';
const stSent = 'Sent - waiting store';
const stToDo = 'Accepted by store';

const stateLabel = {
  'draft': 'Draft', 'confirmed': 'Accepted', 'waiting': 'Accepted', 'assigned': 'Accepted',
  'done': 'Issued', 'cancel': 'Cancelled',
};
const rcvStateLabel = {
  'draft': 'Draft', 'confirmed': 'Pending', 'waiting': 'Pending', 'assigned': 'Pending',
  'done': 'Received', 'cancel': 'Cancelled',
};

const productFields = ['id', 'display_name', 'name', 'default_code', 'barcode', 'uom_id', 'categ_id', 'tracking', 'type', 'product_tmpl_id'];

/// A request typed in Odoo itself has no Send button: it counts as sent once nobody has changed
/// it for this long (the shop is still adding products before that).
/// Set in Settings ("Requests typed in Odoo reach the store after ... minutes"), default 30.
Config? _liveCfg;
int get odooQuietMinutes => ((_liveCfg?.data['odoo_quiet_minutes'] as num?)?.toInt() ?? 30).clamp(0, 1440);

/// Draft made in Odoo, changed less than [odooQuietMinutes] ago: still being entered.
bool odooEntering(Rec raw) {
  if (str(raw['state']) != 'draft' || str(raw['origin']).startsWith(reqPrefix)) return false;
  final w = utcToLocal(raw['write_date']) ?? utcToLocal(raw['create_date']);
  return w != null && DateTime.now().difference(w).inMinutes < odooQuietMinutes;
}

/// Minutes left before an Odoo draft counts as sent.
int odooMinutesLeft(Rec raw) {
  final w = utcToLocal(raw['write_date']) ?? utcToLocal(raw['create_date']);
  return w == null ? 0 : (odooQuietMinutes - DateTime.now().difference(w).inMinutes).clamp(1, odooQuietMinutes < 1 ? 1 : odooQuietMinutes);
}

const pickFields = ['id', 'name', 'origin', 'state', 'scheduled_date', 'date_done', 'create_date', 'write_date', 'note',
  'location_id', 'location_dest_id', 'create_uid', 'move_ids', 'backorder_id', 'partner_id', 'picking_type_id'];

/// Settings every device must share (kept once in Odoo); the rest stays per device.
const sharedKeys = ['flow', 'picking_type_id', 'store_location_id', 'transit_location_id', 'outlets', 'department_level',
  'product_filter_label', 'product_filter_field', 'company_name', 'cutoff_time', 'vehicle_runs',
  'scrap_location_ids', 'scrap_sources', 'odoo_quiet_minutes', 'shop_short_names', 'allow_urgent'];
const sharedFileName = 'carawan_inventory_settings.json';

/// One expired / scrapped quantity (a done move into the scrap location).
class ScrapLine {
  final DateTime date;
  final String ref;
  final int locationId;
  final String location;
  final Rec product;
  final double qty;
  final String uom, category;
  final double unitCost;
  ScrapLine(this.date, this.ref, this.locationId, this.location, this.product, this.qty, this.uom, this.category, this.unitCost);
  int get productId => product['id'] as int;
  double get value => qty * unitCost;
}

class AppError implements Exception {
  final String message;
  AppError(this.message);
  @override
  String toString() => message;
}

class PendingRequestExists extends AppError {
  final Map<String, dynamic> pending;
  PendingRequestExists(this.pending)
      : super('This shop already has a pending request ${pending['name']}. Only one request can be '
            'pending until the store accepts it.');
}

typedef Rec = Map<String, dynamic>;

/// Urgent same-day request from an outlet: "|URGENT" after the base of the origin.
const urgentMark = '|URGENT';
bool isUrgentOrigin(dynamic origin) => str(origin).contains(urgentMark);
bool allowUrgent(Config cfg) => cfg['allow_urgent'] != false;

final _sentRe = RegExp(r'\|SENT@(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)');
final _issRe = RegExp(r'\|ISSUED@(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)');
final _runRe = RegExp(r'\|RUN=(\d+)');

/// ('SR/12/Shop A', '2026-11-29 16:05:00') or (origin, null). Markers after '|' are not part of the base.
(String, String?) splitSent(dynamic origin) {
  final o = str(origin);
  final base = o.split('|').first;
  return (base, _sentRe.firstMatch(o)?.group(1));
}

// Direct flow (Production -> shop): the store's issue is written on the request itself, and the
// shop's Accept validates it. Markers: |ISSUED@<utc>|RUN=<n>|BAL=keep|close
String? issuedAtOf(dynamic origin) => _issRe.firstMatch(str(origin))?.group(1);
int? issuedRunOf(dynamic origin) => int.tryParse(_runRe.firstMatch(str(origin))?.group(1) ?? '');
bool keepBalanceOf(dynamic origin) => !str(origin).contains('|BAL=close');
final _closeRe = RegExp(r'\|CLOSE=([0-9.]*)');
/// Products closed short on this trip (their balance is not kept), from "|CLOSE=12.45".
Set<int> closedOf(dynamic origin) =>
    {for (final x in (_closeRe.firstMatch(str(origin))?.group(1) ?? '').split('.')) if (int.tryParse(x) != null) int.parse(x)};
String stripIssue(dynamic origin) => str(origin)
    .replaceAll(_issRe, '')
    .replaceAll(_runRe, '')
    .replaceAll(RegExp(r'\|BAL=(keep|close)'), '')
    .replaceAll(_closeRe, '');

/// 'SR/12/Shop A' -> (12, 'Shop A', null); 'SRR/12/WH/INT/00005/R2' -> (12, 'WH/INT/00005', 2)
(int?, String, int?) parseOrigin(dynamic origin) {
  final o = splitSent(origin).$1;
  final m = RegExp(r'^SRR?/(\d+)/(.*)$').firstMatch(o);
  if (m == null) return (null, '', null);
  var ref = m.group(2)!;
  int? run;
  if (o.startsWith(rcvPrefix)) {
    final r = RegExp(r'^(.*)/R(\d+)$').firstMatch(ref);
    if (r != null) {
      ref = r.group(1)!;
      run = int.parse(r.group(2)!);
    }
  }
  return (int.parse(m.group(1)!), ref, run);
}

(int, int) _cutoff(Config cfg) {
  final p = str(cfg['cutoff_time']).isEmpty ? '21:00' : str(cfg['cutoff_time']);
  final parts = p.split(':');
  return (int.tryParse(parts[0]) ?? 21, int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0);
}

/// Earliest required date: tomorrow before the cut-off, the day after tomorrow after it.
(DateTime, bool) cutoffInfo(Config cfg, [DateTime? now]) {
  now ??= DateTime.now();
  final (hh, mm) = _cutoff(cfg);
  final after = now.hour > hh || (now.hour == hh && now.minute >= mm);
  return (dateOnly(now).add(Duration(days: after ? 2 : 1)), after);
}

/// Sent / created after the cut-off of the evening before the required date.
bool isLate(Config cfg, dynamic sentUtc, dynamic requiredUtc) {
  final c = utcToLocal(sentUtc), r = utcToLocal(requiredUtc);
  if (c == null || r == null) return false;
  final (hh, mm) = _cutoff(cfg);
  final d = dateOnly(r).subtract(const Duration(days: 1));
  return c.isAfter(DateTime(d.year, d.month, d.day, hh, mm));
}

/// One product inside a transfer / request.
/// One notification: key is unique and stable (used to know what was already seen).
class Activity {
  final String key, kind, title, body, outlet;
  final int pickingId;
  final Chain? chain;
  Activity(this.key, this.kind, this.title, this.body, this.pickingId, this.outlet, this.chain);
}

class Line {
  final int productId;
  final Rec product;
  final String code, barcode, name, uom, department;
  double requested = 0, issued = 0, allDemand = 0, pending = 0, short = 0, over = 0;
  /// Receiving: what the shop asked for on this delivery (before [requested] is set to the issued qty)
  double asked = 0;
  double received = 0, inTransit = 0;
  /// Issue saved in Odoo but not validated yet (quantity on picked moves of an open transfer)
  double saved = 0;
  final List<Rec> moves = [];
  final List<(String, double)> trips = [];
  Line(this.productId, this.product, this.code, this.barcode, this.name, this.uom, this.department);

  Line copyEmpty() => Line(productId, product, code, barcode, name, uom, department);
  String get variant => variantOf(product);
}

/// One stock.picking with its lines (request, balance, or receipt).
class Picking {
  final Rec raw;
  int? outletId;
  String outlet = '', ref = '';
  int? run;
  List<Line> lines = [];
  int tripNo = 1;
  String rootName = '';
  bool late = false, sent = false;
  String? sentAt;
  String receiptName = '';
  /// false: only the heading was read (Issue list) - read the lines with request(id) before use
  bool linesLoaded = false;
  Picking(this.raw);
  /// line count shown in lists: the app's lines when read, else Odoo's own move count
  int get lineCount => linesLoaded ? lines.length : ((raw['move_ids'] as List?)?.length ?? 0);
  int get id => raw['id'] as int;
  String get name => str(raw['name']);
  String get state => str(raw['state']);
  String get scheduledDate => str(raw['scheduled_date']);
  String get dateDone => str(raw['date_done']);
  String get note => str(raw['note']).replaceAll(RegExp(r'<[^>]*>'), ' ').trim();
  String get origin => str(raw['origin']);
  /// The transfer's Contact in Odoo = the user who made the request.
  String get requestedBy => m2oName(raw['partner_id']);
  /// Direct flow: issued by the store, waiting for the shop to accept.
  String? get issuedAt => issuedAtOf(raw['origin']);
  bool get awaitingShop => issuedAt != null && openStates.contains(state);
  /// outlet's urgent request for the same day
  bool get urgent => isUrgentOrigin(raw['origin']);
  /// made in Odoo and changed in the last 30 minutes: the shop may still be adding products
  bool get entering => odooEntering(raw);
}

/// One outlet request = original transfer + backorders.
class Chain {
  final Picking root;
  final List<Picking> members, deliveries;
  final Picking? open;
  final String state;
  final List<Line> lines;
  final bool late;
  final int? outletId;
  final String outlet;
  Chain(this.root, this.members, this.deliveries, this.open, this.state, this.lines, this.late, this.outletId,
      this.outlet);
  int get id => root.id;
  String get name => root.name;
  String get scheduledDate => root.scheduledDate;
  String get note => root.note;
  String? get sentAt => splitSent(root.origin).$2;
  bool get urgent => root.urgent;
  String? get dateDone => deliveries.isEmpty ? null : deliveries.last.dateDone;
  String get requestedBy => root.requestedBy;
}

class Service {
  final OdooClient c;
  final Config cfg;
  final Map<int, String> _categCache = {};
  String? _filterField;
  List<Rec>? _all;
  DateTime _allAt = DateTime.fromMillisecondsSinceEpoch(0);
  Map<int, int>? _uomDec;

  Service(this.c, this.cfg) {
    _liveCfg = cfg;
    shopShortSource = () => (cfg.data['shop_short_names'] as String?) ?? defaultShopShortNames;
  }

  // ------------------------------------------------------------ signed-in user
  Rec? _me;
  /// The signed-in user's shop from Odoo (Settings -> Users -> Default Warehouse).
  /// (has a default warehouse, that warehouse's shop location or null when it is not a shop)
  Future<(bool, int?)> userShop() async {
    final uid = c.uid ?? await c.authenticate();
    Rec u;
    try {
      u = (await c.read('res.users', [uid], ['property_warehouse_id'])).first;
    } catch (_) {
      return (false, null);
    }
    final wid = m2oId(u['property_warehouse_id']);
    if (wid == null) return (false, null);
    // never lock the main store (company's first warehouse) or an Inventory Administrator
    if (wid == await _mainWarehouse()) return (true, null);
    try {
      if (await c.execute('res.users', 'has_group', [[uid], 'stock.group_stock_manager']) == true) return (true, null);
    } catch (_) {}
    final w = await c.read('stock.warehouse', [wid], ['lot_stock_id']);
    final loc = w.isEmpty ? null : m2oId(w.first['lot_stock_id']);
    for (final o in cfg.outlets) {
      if (o['location_id'] == loc) return (true, loc);
    }
    return (true, null);
  }

  Future<Rec> _user() async =>
      _me ??= (await c.read('res.users', [c.uid ?? await c.authenticate()], ['name', 'partner_id', 'company_id'])).first;

  /// The signed-in user's own contact (goes into the request's Contact field).
  Future<int?> myPartnerId() async => m2oId((await _user())['partner_id']);
  Future<String> myName() async => str((await _user())['name']);

  /// Direct flow: a trip on the way with "keep balance" still owes requested - issued. That part as
  /// a separate open request (for the production sheet and picking list), or null.
  Picking? owedPart(Picking p) {
    if (!p.awaitingShop || !keepBalanceOf(p.origin)) return null;
    final lines = <Line>[];
    final closed = closedOf(p.origin);
    for (final l in p.lines) {
      if (closed.contains(l.productId)) continue; // closed short: not owed
      final owed = l.requested - l.issued;
      if (owed > 0) lines.add(l.copyEmpty()..requested = owed..allDemand = owed);
    }
    if (lines.isEmpty) return null;
    final q = Picking(Map<String, dynamic>.from(p.raw)..['origin'] = stripIssue(p.origin))
      ..outletId = p.outletId
      ..outlet = p.outlet
      ..ref = p.ref
      ..tripNo = p.tripNo + 1
      ..rootName = p.rootName
      ..late = p.late
      ..sent = true
      ..lines = lines;
    return q;
  }

  /// Requests for production / picking: accepted and still to deliver; trips on the way count with
  /// what they still owe, or in full when [includeIssued].
  List<Picking> forProduction(List<Picking> r, {bool includeIssued = false}) => [
        for (final p in r)
          if (p.state != 'draft')
            if (!p.awaitingShop)
              p
            else if (includeIssued)
              p
            else if (owedPart(p) case final o?)
              o
      ];

  /// State of one transfer ('draft' = request still waiting for the store to accept it).
  Future<String> pickingState(int id) async {
    final r = await c.read('stock.picking', [id], ['state']);
    return r.isEmpty ? 'cancel' : str(r.first['state']);
  }

  /// All shop variants of the same product (same template), the given one first.
  Future<List<Rec>> variantsOf(Rec p) async {
    final t = m2oId(p['product_tmpl_id']);
    if (t == null) return [p];
    final all = (await allProducts()).where((x) => m2oId(x['product_tmpl_id']) == t).toList();
    return all.length < 2 ? [p] : all;
  }

  // ------------------------------------------------------------ user's own settings kept in Odoo
  // A private file of the signed-in user (not linked to any record: only its creator and the
  // administrator can read it). Holds device mode, This shop, text size and favourites.
  String get _userFileName => 'carawan_inventory_user_${c.uid}.json';

  Future<List<Rec>> _userFile() async {
    await _user();
    return c.searchRead('ir.attachment',
        [['name', '=', _userFileName], ['res_model', '=', false], ['create_uid', '=', c.uid]], ['id', 'datas'], limit: 1);
  }

  Future<Map<String, dynamic>?> loadUserSettings() async {
    final f = await _userFile();
    if (f.isEmpty || f.first['datas'] is! String) return null;
    final j = jsonDecode(utf8.decode(base64.decode(f.first['datas'] as String)));
    return j is Map<String, dynamic> ? j : null;
  }

  Future<void> saveUserSettings(Map<String, dynamic> data) async {
    final datas = base64.encode(utf8.encode(jsonEncode(data)));
    final f = await _userFile();
    if (f.isNotEmpty) {
      await c.write('ir.attachment', [f.first['id'] as int], {'datas': datas});
    } else {
      await c.create('ir.attachment', {'name': _userFileName, 'mimetype': 'application/json', 'datas': datas});
    }
  }

  // ------------------------------------------------------------ activity (bell / popups)
  /// Events about recent requests that concern this user: store -> new requests and shops'
  /// "received"; shop -> accepted, issued, closed short. Each has a stable key.
  Future<List<Activity>> activity({required bool store, int? myOutlet}) async {
    final since = DateTime.now().subtract(const Duration(days: 3));
    final out = <Activity>[];
    final outs = store ? [for (final o in outlets()) o['location_id'] as int] : [if (myOutlet != null) myOutlet];
    if (outs.isEmpty) return out;
    final chs = await chains(outletIds: outs, from: since, includeCancelled: true);
    // outlet users: requests other outlets made from this outlet ring like the store's
    if (!store && direct && myOutlet != null) {
      final others = [for (final o in outlets()) if (o['location_id'] != myOutlet) o['location_id'] as int];
      if (others.isNotEmpty) {
        for (final ch in await chains(outletIds: others, from: since, includeCancelled: false)) {
          if (supplierOf(ch.root) == myOutlet && ch.state == stSent) {
            out.add(Activity('new:${ch.id}', 'new', '${ch.urgent ? 'URGENT for today' : 'New request'} from ${ch.outlet}',
                '${ch.root.name}  ·  ${ch.lines.length} products  ·  required ${fmtDt(ch.root.scheduledDate, time: false)}', ch.root.id, ch.outlet, ch));
          }
        }
      }
    }
    String req(Chain ch) => '${ch.root.name}  ·  ${ch.lines.length} products  ·  required ${fmtDt(ch.root.scheduledDate, time: false)}'
        '${ch.note.isNotEmpty ? '\nNote: ${ch.note}' : ''}';
    for (final ch in chs) {
      final sup = supplierOf(ch.root);
      if (store && sup != null) continue; // outlet to outlet: not the main store's business
      if (store) {
        if (ch.state == stSent) {
          out.add(Activity('new:${ch.id}', 'new', '${ch.urgent ? 'URGENT for today' : 'New request'} - ${ch.outlet}', req(ch), ch.root.id, ch.outlet, ch));
        }
        if (direct) {
          for (final p in ch.members.where((p) => p.state == 'done' && p.issuedAt != null)) {
            out.add(Activity('rcv:${p.id}', 'received', '${ch.outlet} received ${p.name}', 'Confirmed received by the shop', p.id, ch.outlet, ch));
          }
        }
      } else {
        if (ch.state != stDraft && ch.state != stSent && ch.state != 'Cancelled') {
          out.add(Activity('acc:${ch.id}', 'accepted', sup != null ? 'Opened by ${outletName(sup)}' : 'Accepted by the store', req(ch), ch.root.id, ch.outlet, ch));
        }
        for (final p in ch.members) {
          if (p.awaitingShop || (!direct && p.state == 'done')) {
            out.add(Activity('iss:${p.id}', 'issued', 'Issued - on the way', '${p.name}  ·  confirm it in Receiving when it arrives', p.id, ch.outlet, ch));
          }
        }
        if (ch.state == 'Closed short') {
          out.add(Activity('short:${ch.id}', 'short', 'Closed short by the store', '${ch.root.name}: some items will not be delivered', ch.root.id, ch.outlet, ch));
        }
      }
    }
    if (store && !direct) {
      for (final r in await receipts(outletIds: outs, states: ['done'], from: since)) {
        out.add(Activity('rcv:${r.id}', 'received', '${r.outlet} received ${r.name}', 'Confirmed received by the shop', r.id, r.outlet, null));
      }
    }
    return out;
  }

  // ------------------------------------------------------------ company settings kept in Odoo
  // One small JSON file attached to the company's main (first) warehouse in Odoo. Every user can
  // read it; an Inventory Administrator (who may change warehouses) can save it. Older versions
  // kept it on the company record: still read from there when the warehouse has none yet.
  Future<int?> _mainWarehouse() async {
    final cid = m2oId((await _user())['company_id']);
    final r = await c.searchRead('stock.warehouse', [['company_id', '=', cid]], ['id'], order: 'id asc', limit: 1);
    return r.isEmpty ? null : r.first['id'] as int;
  }

  Future<List<Rec>> _fileOn(String model, int? id) async => id == null
      ? <Rec>[]
      : c.searchRead('ir.attachment', [['res_model', '=', model], ['res_id', '=', id], ['name', '=', sharedFileName]],
          ['id', 'datas'], limit: 1);

  Future<List<Rec>> _sharedFile() async {
    final w = await _fileOn('stock.warehouse', await _mainWarehouse());
    if (w.isNotEmpty) return w;
    return _fileOn('res.company', m2oId((await _user())['company_id']));
  }

  /// {'settings': {...}, 'saved_by': ..., 'saved_at': ...} or null when nothing was saved yet.
  Future<Map<String, dynamic>?> loadShared() async {
    final f = await _sharedFile();
    if (f.isEmpty || f.first['datas'] is! String) return null;
    final j = jsonDecode(utf8.decode(base64.decode(f.first['datas'] as String)));
    return j is Map<String, dynamic> && j['settings'] is Map ? j : null;
  }

  Future<void> saveShared(Map<String, dynamic> all) async {
    final payload = {
      'settings': {for (final k in sharedKeys) k: all[k]},
      'saved_by': await myName(),
      'saved_at': nowUtc(),
    };
    final datas = base64.encode(utf8.encode(jsonEncode(payload)));
    try {
      final wid = await _mainWarehouse();
      if (wid == null) throw AppError('No warehouse found in Odoo for your company.');
      final f = await _fileOn('stock.warehouse', wid);
      if (f.isNotEmpty) {
        await c.write('ir.attachment', [f.first['id'] as int], {'datas': datas});
      } else {
        await c.create('ir.attachment', {
          'name': sharedFileName, 'res_model': 'stock.warehouse', 'res_id': wid,
          'mimetype': 'application/json', 'datas': datas,
        });
      }
    } on OdooError catch (e) {
      throw AppError('Saved on this device only. Saving for all devices needs Inventory Administrator rights '
          'in Odoo (Settings -> Users -> Inventory: Administrator).\n\nOdoo said: $e');
    }
  }

  // ------------------------------------------------------------ settings
  List<Map<String, dynamic>> outlets() =>
      _visible == null ? cfg.outlets : [for (final o in cfg.outlets) if (_visible!.contains(o['location_id'])) o];

  String outletName(int? locId) {
    for (final o in outlets()) {
      if (o['location_id'] == locId) return str(o['name']);
    }
    return 'Location $locId';
  }

  /// 'direct' = Production -> shop (each shop's own request operation type, the shop validates);
  /// otherwise central store -> transit -> shop.
  bool get direct => cfg['flow'] == 'direct';

  int? typeOf(int? outletId) {
    for (final o in outlets()) {
      if (o['location_id'] == outletId) return o['picking_type_id'] as int?;
    }
    return null;
  }

  List<int> get _outletTypes => [for (final o in outlets()) if (o['picking_type_id'] is int) o['picking_type_id'] as int];

  /// The outlet of a transfer: from the app's origin, or (direct flow) from where it goes.
  int? outletOf(Picking p) {
    final oid = parseOrigin(p.origin).$1;
    if (oid != null || !direct) return oid;
    // Direct flow. 1) Where the goods go: the shop's location (or a sub-location of it) - this stays
    // right even if a device has the request types set wrongly.
    final dest = m2oId(p.raw['location_dest_id']);
    if (cfg.outlets.any((o) => o['location_id'] == dest)) return dest;
    final dn = m2oName(p.raw['location_dest_id']);
    if (dn.isNotEmpty) {
      for (final e in _outletLocNames.entries) {
        if (e.value.isNotEmpty && dn.startsWith('${e.value}/')) return e.key;
      }
    }
    // 2) The shop's own request operation type - only when exactly one shop uses that type.
    final t = m2oId(p.raw['picking_type_id']);
    final same = [for (final o in cfg.outlets) if (o['picking_type_id'] == t) o['location_id'] as int];
    return same.length == 1 ? same.first : null;
  }

  /// Full names of the shops' locations ("YWH/Stock"), to recognise transfers to their sub-locations.
  final Map<int, String> _outletLocNames = {};
  Future<void> _loadOutletLocNames() async {
    final ids = [for (final o in cfg.outlets) if (o['location_id'] is int) o['location_id'] as int];
    if (ids.isEmpty || ids.every(_outletLocNames.containsKey)) return;
    try {
      for (final r in await c.read('stock.location', ids, ['complete_name'])) {
        _outletLocNames[r['id'] as int] = str(r['complete_name']);
      }
    } catch (_) {}
  }

  void checkSetup() {
    if (outlets().isEmpty) throw AppError('No outlets configured. Add outlets in Settings.');
    if (direct) {
      if (_outletTypes.length != outlets().length) {
        throw AppError("Settings incomplete: choose each shop's request operation type in Settings.");
      }
      return;
    }
    if (cfg['picking_type_id'] == null || cfg['store_location_id'] == null || cfg['transit_location_id'] == null) {
      throw AppError('Settings incomplete: choose Operation type, Store location and Transit location in Settings.');
    }
  }

  /// Requests of one shop.
  // ------------------------------------------------------------ outlet to outlet
  /// Stock locations of the outlets (a request whose SOURCE is one of them is outlet-to-outlet).
  Set<int> get outletLocIds => {for (final o in outlets()) o['location_id'] as int};

  /// The outlet that supplies this transfer, or null when it comes from the main store / production.
  int? supplierOf(Picking p) {
    if (!direct) return null;
    final src = m2oId(p.raw['location_id']);
    return src != null && outletLocIds.contains(src) && src != outletOf(p) ? src : null;
  }

  /// Domain part: only main-store requests (supplier null) or only those supplied by [supplier].
  List _sourceDom(int? supplier) {
    if (!direct) return [];
    final locs = outletLocIds.toList();
    if (supplier != null) return [['location_id', '=', supplier]];
    return locs.isEmpty ? [] : [['location_id', 'not in', locs]];
  }

  List _outletDom(int outletId) =>
      direct ? [['picking_type_id', '=', typeOf(outletId)]] : [['origin', '=like', '$reqPrefix$outletId/%']];

  /// (operation type, from, to) for a new request of this shop.
  Future<(int, int, int)> _route(int outletId) async {
    if (!direct) return (cfg['picking_type_id'] as int, cfg['store_location_id'] as int, cfg['transit_location_id'] as int);
    final t = typeOf(outletId);
    if (t == null) throw AppError("No request operation type is set for ${outletName(outletId)} in Settings.");
    final r = (await c.read('stock.picking.type', [t], ['default_location_src_id'])).first;
    final src = m2oId(r['default_location_src_id']);
    if (src == null) throw AppError('The operation type of ${outletName(outletId)} has no default source location in Odoo.');
    // A request must come from the store / production. From the shop itself (or another shop) the store's
    // Issue and Production screens would never show it, so it could not be accepted.
    if (src == outletId || outletLocIds.contains(src)) {
      final from = src == outletId ? '${outletName(outletId)} itself' : 'another shop (${outletName(src)})';
      throw AppError("This request was not sent: ${outletName(outletId)}'s request operation type takes stock from $from "
          "(${m2oName(r['default_location_src_id'])}), so the store would never see it.\n\n"
          'Please ask the administrator to fix it: in Odoo set that operation type\'s default source location to '
          "Virtual Locations/Production, or choose the shop's own request operation type in Settings.");
    }
    return (t, src, outletId);
  }

  /// Shops whose requests this Odoo user may see (Odoo's own access rules decide).
  Set<int>? _visible;
  Future<void> loadAccess() async {
    try {
      if (direct) {
        final ok = (await c.searchRead('stock.picking.type', [['id', 'in', _outletTypes]], ['id'])).map((r) => r['id']).toSet();
        _visible = {for (final o in cfg.outlets) if (ok.contains(o['picking_type_id'])) o['location_id'] as int};
      } else {
        final ids = [for (final o in cfg.outlets) o['location_id'] as int];
        _visible = (await c.searchRead('stock.location', [['id', 'in', ids]], ['id'])).map((r) => r['id'] as int).toSet();
      }
    } catch (_) {
      _visible = null;
    }
  }

  Future<List<Rec>> listLocations() => c.searchRead(
      'stock.location', [['usage', 'in', ['internal', 'transit']]], ['id', 'complete_name', 'usage', 'warehouse_id'],
      order: 'complete_name');

  /// Scrap / loss locations (Location type "Inventory loss") for the Expired report.
  Future<List<Rec>> listScrapLocations() =>
      c.searchRead('stock.location', [['usage', '=', 'inventory']], ['id', 'complete_name'], order: 'complete_name');

  /// Locations whose scrap the Expired report covers: the outlets + extra ones from Settings (vans, store...).
  List<(int, String)> scrapSources() {
    final out = <int, String>{for (final o in outlets()) o['location_id'] as int: str(o['name'])};
    for (final e in (cfg['scrap_sources'] as List?) ?? []) {
      final m = Map<String, dynamic>.from(e as Map);
      out.putIfAbsent(m['location_id'] as int, () => str(m['name']));
    }
    return [for (final e in out.entries) (e.key, e.value)]..sort((a, b) => a.$2.compareTo(b.$2));
  }

  List<int> get scrapLocationIds => [for (final e in (cfg['scrap_location_ids'] as List?) ?? []) (e as num).toInt()];

  /// Expired / scrapped stock: done transfers from [sources] into the scrap location(s), by move date.
  Future<List<ScrapLine>> scrapData(DateTime from, DateTime to, List<int> sources) async {
    final scrap = scrapLocationIds;
    if (scrap.isEmpty) throw AppError('Choose the scrap location in Settings > Expired report first (admin).');
    if (sources.isEmpty) return [];
    final moves = await c.searchRead('stock.move', [
      ['state', '=', 'done'],
      ['location_dest_id', 'in', scrap],
      ['location_id', 'in', sources],
      ['date', '>=', dayStartUtc(from)],
      ['date', '<', dayStartUtc(to.add(const Duration(days: 1)))],
    ], ['id', 'date', 'reference', 'origin', 'location_id', 'product_id', 'quantity', 'product_uom'], order: 'date');
    if (moves.isEmpty) return [];
    final pids = moves.map((m) => m2oId(m['product_id'])).whereType<int>().toSet().toList();
    List<Rec> prods;
    try {
      prods = await c.read('product.product', pids, [...productFields, 'standard_price']);
    } catch (_) {
      prods = await c.read('product.product', pids, productFields); // no right to read cost
    }
    final pm = {for (final p in prods) p['id'] as int: p};
    final names = {for (final s in scrapSources()) s.$1: s.$2};
    return [
      for (final m in moves)
        if (pm[m2oId(m['product_id'])] != null)
          ScrapLine(
            utcToLocal(m['date']) ?? DateTime.now(),
            str(m['reference']).isNotEmpty ? str(m['reference']) : str(m['origin']),
            m2oId(m['location_id'])!,
            names[m2oId(m['location_id'])] ?? m2oName(m['location_id']),
            pm[m2oId(m['product_id'])]!,
            numOf(m['quantity']),
            m2oName(m['product_uom']),
            departmentOf(pm[m2oId(m['product_id'])]!['categ_id']),
            numOf(pm[m2oId(m['product_id'])]!['standard_price']),
          )
    ];
  }

  Future<List<Rec>> listPickingTypes() => c.searchRead('stock.picking.type', [],
      ['id', 'display_name', 'code', 'warehouse_id', 'default_location_src_id', 'default_location_dest_id']);

  // ------------------------------------------------------- product filter
  /// Technical name of the 'Shop Product' boolean (auto-detected by its label).
  Future<String> productFilterField() async {
    if (_filterField != null) return _filterField!;
    var name = str(cfg['product_filter_field']).trim();
    final label = str(cfg['product_filter_label']).trim();
    if (name.isEmpty && label.isNotEmpty) {
      final fields = Map<String, dynamic>.from(
          await c.execute('product.product', 'fields_get', [], {'attributes': ['string', 'type']}) as Map);
      final hits = fields.entries
          .where((e) => e.value['type'] == 'boolean' && str(e.value['string']).trim().toLowerCase() == label.toLowerCase())
          .map((e) => e.key)
          .toList();
      if (hits.length > 1) {
        throw AppError("More than one field is labelled '$label': ${hits.join(', ')}. Set the technical name in Settings.");
      }
      if (hits.isEmpty) {
        throw AppError("No product field labelled '$label' was found. Check the label in Settings, "
            'or clear it to allow all products.');
      }
      name = hits.first;
    }
    _filterField = name;
    return name;
  }

  void resetFilterField() => _filterField = null;

  Future<List> _productDomain() async {
    final dom = <List>[['type', '=', 'consu']];
    final f = await productFilterField();
    if (f.isNotEmpty) dom.add([f, '=', true]);
    return dom;
  }

  Future<Rec?> findProductExact(String code) async {
    code = code.trim();
    if (code.isEmpty) return null;
    final base = await _productDomain();
    for (final field in ['barcode', 'default_code']) {
      final res = await c.searchRead('product.product', [...base, [field, '=', code]], productFields, limit: 2);
      if (res.isNotEmpty) return res.first;
    }
    return null;
  }

  Future<List<Rec>> allProducts({bool force = false}) async {
    if (force || _all == null || DateTime.now().difference(_allAt).inSeconds > 600) {
      _all = await c.searchRead('product.product', await _productDomain(), productFields, order: 'name');
      _allAt = DateTime.now();
    }
    return _all!;
  }

  /// Instant local search: name starts with text, then a word starts with it, then contains.
  Future<List<Rec>> filterProducts(String text, {int limit = 300}) async {
    final prods = await allProducts();
    final t = text.trim().toLowerCase();
    if (t.isEmpty) return prods.take(limit).toList();
    final ranked = <(int, String, Rec)>[];
    for (final p in prods) {
      final name = str(p['name']).toLowerCase();
      final code = str(p['default_code']).toLowerCase();
      final bc = str(p['barcode']).toLowerCase();
      int rank;
      if (code == t || bc == t) {
        rank = -1;
      } else if (name.startsWith(t) || code.startsWith(t) || (t.length >= 3 && bc.startsWith(t))) {
        rank = 0;
      } else if (name.split(RegExp(r'[\s\-/(),.]+')).any((w) => w.startsWith(t))) {
        rank = 1;
      } else if (name.contains(t) || code.contains(t) || (t.length >= 4 && bc.contains(t))) {
        rank = 2;
      } else {
        continue;
      }
      ranked.add((rank, name, p));
    }
    ranked.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
    return ranked.take(limit).map((e) => e.$3).toList();
  }

  Future<Map<int, Rec>> productsByIds(Iterable<int> ids) async {
    if (ids.isEmpty) return {};
    final res = await c.searchRead('product.product', [...await _productDomain(), ['id', 'in', ids.toList()]], productFields);
    return {for (final p in res) p['id'] as int: p};
  }

  Future<int> uomDecimals(int? uomId) async {
    if (_uomDec == null) {
      _uomDec = {};
      try {
        for (final u in await c.searchRead('uom.uom', [], ['id', 'rounding'])) {
          var r = numOf(u['rounding']);
          if (r <= 0) r = 0.001;
          var d = 0;
          while (r < 0.999 && d < 4) {
            r *= 10;
            d++;
          }
          _uomDec![u['id'] as int] = d;
        }
      } catch (_) {}
    }
    return _uomDec![uomId] ?? 3;
  }

  // ----------------------------------------------------------- department
  String departmentOf(dynamic categ) {
    if (categ is! List) return 'No department';
    final full = _categCache[m2oId(categ)] ?? m2oName(categ);
    var parts = full.split('/').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    if (parts.length > 1 && parts.first.toLowerCase() == 'all') parts = parts.sublist(1);
    if (parts.isEmpty) return 'No department';
    switch (cfg['department_level']) {
      case 'last':
        return parts.last;
      case 'full':
        return parts.join(' / ');
      default:
        return parts.first;
    }
  }

  Future<void> _loadCategories(Iterable<int> ids) async {
    final need = ids.where((i) => !_categCache.containsKey(i)).toList();
    if (need.isEmpty) return;
    for (final r in await c.read('product.category', need, ['complete_name'])) {
      _categCache[r['id'] as int] = str(r['complete_name']);
    }
  }

  // -------------------------------------------------------------- REQUEST
  Rec _moveVals(Rec product, double qty, int src, int dest) => {
        'name': str(product['display_name']).isNotEmpty ? product['display_name'] : product['name'],
        'product_id': product['id'],
        'product_uom_qty': qty,
        'product_uom': m2oId(product['uom_id']),
        'location_id': src,
        'location_dest_id': dest,
      };

  void _checkLines(List<(Rec, double)> lines) {
    if (lines.isEmpty) throw AppError('Add at least one product.');
    for (final (p, q) in lines) {
      if (q <= 0) throw AppError('Quantity must be more than 0 for ${p['name']}.');
      final t = p['tracking'];
      if (t != null && t != false && t != 'none') {
        throw AppError('${p['name']} is lot/serial tracked; the app supports only untracked shop products.');
      }
    }
  }

  List _reqDomain() {
    checkSetup();
    // Direct flow: every transfer of the shops' request operation types, also the ones made in Odoo.
    if (direct) return [['picking_type_id', 'in', _outletTypes]];
    return [
      ['picking_type_id', '=', cfg['picking_type_id']],
      ['origin', '=like', '$reqPrefix%'],
      ['location_dest_id', '=', cfg['transit_location_id']],
    ];
  }

  /// The shop's request that is still Draft / Sent (not To Do yet), or null.
  Future<Rec?> pendingRequest(int outletId, {int? from}) async {
    final res = await c.searchRead('stock.picking', [
      ..._reqDomain(),
      ['backorder_id', '=', false],
      ['state', '=', 'draft'],
      // only recent ones block a new request: old forgotten drafts (over 30 days) are ignored
      ['create_date', '>=', toOdoo(DateTime.now().subtract(const Duration(days: 30)))],
      ..._outletDom(outletId),
      ..._sourceDom(from),
    ], ['id', 'name', 'origin', 'scheduled_date'], order: 'id desc', limit: 10);
    // an urgent same-day request never blocks the normal one (and the other way round)
    final normal = res.where((r) => !isUrgentOrigin(r['origin']));
    return normal.isEmpty ? null : normal.first;
  }

  /// Refused while the shop has another pending request (unless allowPending: store's own issue).
  Future<int> createRequest(int outletId, String scheduledUtc, String note, List<(Rec, double)> lines,
      {required bool submit, bool allowPending = false, int? from, bool urgent = false}) async {
    checkSetup();
    _checkLines(lines);
    if (from != null && (!direct || from == outletId)) throw AppError('Choose another outlet to request from.');
    if (!allowPending && !urgent) {
      final pend = await pendingRequest(outletId, from: from);
      if (pend != null) throw PendingRequestExists(pend);
    }
    // outlet to outlet: the shop's own request type, only the source is the supplying outlet
    final (ptype, defSrc, dest) = await _route(outletId);
    final src = from ?? defSrc;
    final me = await myPartnerId();
    return c.create('stock.picking', {
      if (me != null) 'partner_id': me, // Contact = who made the request
      'picking_type_id': ptype,
      'location_id': src,
      'location_dest_id': dest,
      'origin': '$reqPrefix$outletId/${outletName(outletId)}${urgent ? urgentMark : ''}${submit ? '|SENT@${nowUtc()}' : ''}',
      'scheduled_date': scheduledUtc,
      'note': note.isEmpty ? false : note,
      'move_ids': [for (final (p, q) in lines) [0, 0, _moveVals(p, q, src, dest)]],
    });
  }

  Future<void> updateDraftRequest(int pickingId, String scheduledUtc, String note, List<(Rec, double)> lines,
      {required bool submit, bool? urgent}) async {
    _checkLines(lines);
    final pk = (await c.read('stock.picking', [pickingId], ['state', 'move_ids', 'origin', 'location_id', 'location_dest_id'])).first;
    if (pk['state'] != 'draft') {
      throw AppError("The store has already accepted this request, so it can't be changed any "
          'more. Call the store, or send a new request for extra items.');
    }
    final src = m2oId(pk['location_id'])!, dest = m2oId(pk['location_dest_id'])!;
    final cmds = <List>[
      for (final mid in (pk['move_ids'] as List)) [2, mid],
      for (final (p, q) in lines) [0, 0, _moveVals(p, q, src, dest)],
    ];
    final base = splitSent(pk['origin']).$1;
    final keepUrgent = urgent ?? isUrgentOrigin(pk['origin']);
    await c.write('stock.picking', [pickingId], {
      'scheduled_date': scheduledUtc,
      'note': note.isEmpty ? false : note,
      'move_ids': cmds,
      'origin': base + (keepUrgent ? urgentMark : '') + (submit ? '|SENT@${nowUtc()}' : ''),
    });
  }

  /// Store accepts sent requests (Odoo "Mark as To Do"): the outlet can't edit them any more.
  Future<int> markTodo(List<int> ids) async {
    var done = 0;
    for (final pk in await c.read('stock.picking', ids, ['state', 'origin', 'write_date', 'create_date', 'name'])) {
      if (pk['state'] != 'draft') continue;
      if (odooEntering(pk)) {
        throw AppError('${pk['name']} is still being entered in Odoo (changed less than $odooQuietMinutes minutes ago). '
            'It can be accepted in about ${odooMinutesLeft(pk)} min, when the shop has finished.');
      }
      // App requests must be sent first; requests made in Odoo itself (direct flow) can be accepted as they are.
      final fromApp = str(pk['origin']).startsWith(reqPrefix);
      if (fromApp && splitSent(pk['origin']).$2 == null) throw AppError('This request was not sent by the outlet yet (still a draft).');
      await c.execute('stock.picking', 'action_confirm', [[pk['id']]]);
      done++;
    }
    return done;
  }

  /// Outlet cancel: only while nothing has been delivered yet.
  Future<void> cancelRequest(Chain ch, {bool store = true}) async {
    if (!store && ch.state != stDraft && ch.state != stSent) {
      throw AppError('The store has already accepted this request - only the store can cancel or close it now. Call the store.');
    }
    if (ch.deliveries.isNotEmpty) throw AppError('Part of this request is already delivered. Ask the store to close the balance.');
    if (ch.members.any((p) => p.awaitingShop)) throw AppError('The store has already sent this request. Accept it in Receiving, or call the store.');
    if (ch.open == null && ch.state != stDraft && ch.state != stSent) throw AppError('This request is already closed or cancelled.');
    await c.execute('stock.picking', 'action_cancel', [[ch.open?.id ?? ch.id]]);
  }

  /// Store: no more trips -> cancel the open balance.
  Future<void> closeBalance(int pickingId) async {
    final pk = (await c.read('stock.picking', [pickingId], ['state'])).first;
    if (!openStates.contains(pk['state'])) throw AppError('Only an open balance can be closed.');
    if (issuedAtOf((await c.read('stock.picking', [pickingId], ['origin'])).first['origin']) != null) {
      throw AppError('This trip is already on the way to the shop. The shop accepts it first.');
    }
    await c.execute('stock.picking', 'action_cancel', [[pickingId]]);
  }

  // ------------------------------------------------------- reading data
  Future<List<Picking>> _pickings(List domain, {String order = 'scheduled_date asc, id asc'}) async {
    if (direct) await _loadOutletLocNames();
    return (await c.searchRead('stock.picking', domain, pickFields, order: order)).map(Picking.new).toList();
  }

  static (double, double) _reqIss(String state, List<Rec> moves, {bool issuedOpen = false}) {
    if (issuedOpen) {
      final live = moves.where((m) => m['state'] != 'cancel');
      return (
        live.fold(0.0, (a, m) => a + numOf(m['product_uom_qty'])),
        live.where((m) => m['picked'] == true).fold(0.0, (a, m) => a + numOf(m['quantity'])),
      );
    }
    if (state == 'done') {
      return (
        moves.fold(0.0, (a, m) => a + numOf(m['product_uom_qty'])),
        moves.where((m) => m['state'] == 'done').fold(0.0, (a, m) => a + numOf(m['quantity'])),
      );
    }
    if (state == 'cancel') return (moves.fold(0.0, (a, m) => a + numOf(m['product_uom_qty'])), 0.0);
    // open: Odoo pre-fills 'quantity' with the reserved qty - that is not an issue
    return (moves.where((m) => m['state'] != 'cancel').fold(0.0, (a, m) => a + numOf(m['product_uom_qty'])), 0.0);
  }

  /// Direct flow: when "Confirm received" lost its connection after Odoo validated, the balance
  /// (backorder) keeps the trip markers Odoo copied from the delivered trip and looks "on the way".
  /// A balance whose ISSUED time equals its parent's is such a copy: clean it.
  Future<void> _healCopiedMarkers(List<Picking> pickings) async {
    final sus = [for (final p in pickings) if (p.issuedAt != null && m2oId(p.raw['backorder_id']) != null) p];
    if (sus.isEmpty) return;
    final parents = {
      for (final r in await c.read('stock.picking', sus.map((p) => m2oId(p.raw['backorder_id'])!).toSet().toList(), ['origin']))
        r['id'] as int: issuedAtOf(r['origin'])
    };
    for (final p in sus) {
      final par = parents[m2oId(p.raw['backorder_id'])];
      if (par != null && par == p.issuedAt) {
        final clean = stripIssue(p.origin);
        try {
          await c.write('stock.picking', [p.id], {'origin': clean});
        } catch (_) {}
        p.raw['origin'] = clean;
      }
    }
  }

  void _setHeader(Picking p) {
    final (_, ref, run) = parseOrigin(p.origin);
    final oid = outletOf(p);
    p.outletId = oid;
    p.ref = ref;
    p.run = run ?? issuedRunOf(p.origin);
    p.outlet = oid != null ? outletName(oid) : '';
  }

  /// Headings only (shop, dates, state, trip) - no lines: fast lists.
  Future<List<Picking>> _headers(List<Picking> pickings) async {
    if (pickings.isEmpty) return pickings;
    if (direct) await _healCopiedMarkers(pickings);
    pickings.forEach(_setHeader);
    return pickings;
  }

  Future<List<Picking>> _attachMoves(List<Picking> pickings) async {
    if (pickings.isEmpty) return pickings;
    if (direct) await _healCopiedMarkers(pickings);
    final moves = await c.searchRead('stock.move', [['picking_id', 'in', pickings.map((p) => p.id).toList()]],
        ['id', 'picking_id', 'product_id', 'product_uom_qty', 'quantity', 'product_uom', 'state', 'picked'],
        order: 'id');
    final pids = moves.map((m) => m2oId(m['product_id'])!).toSet().toList();
    final prods = {
      for (final p in await c.read('product.product', pids,
          ['default_code', 'barcode', 'categ_id', 'display_name', 'name', 'uom_id', 'tracking']))
        p['id'] as int: p
    };
    await _loadCategories(prods.values.map((p) => m2oId(p['categ_id'])).whereType<int>());
    final byPick = <int, List<Rec>>{};
    for (final m in moves) {
      byPick.putIfAbsent(m2oId(m['picking_id'])!, () => []).add(m);
    }
    for (final p in pickings) {
      _setHeader(p);
      p.linesLoaded = true;
      final agg = <int, Line>{};
      for (final m in byPick[p.id] ?? <Rec>[]) {
        final prod = prods[m2oId(m['product_id'])]!;
        final ln = agg.putIfAbsent(
            prod['id'] as int,
            () => Line(prod['id'] as int, prod, str(prod['default_code']), str(prod['barcode']), str(prod['name']),
                m2oName(m['product_uom']), departmentOf(prod['categ_id'])));
        ln.moves.add(m);
      }
      for (final ln in agg.values) {
        final (r, i) = _reqIss(p.state, ln.moves, issuedOpen: p.awaitingShop);
        ln.requested = r;
        ln.issued = i;
        ln.allDemand = ln.moves.fold(0.0, (a, m) => a + numOf(m['product_uom_qty']));
        ln.saved = ln.moves
            .where((m) => m['picked'] == true && m['state'] != 'cancel' && m['state'] != 'done')
            .fold(0.0, (a, m) => a + numOf(m['quantity']));
      }
      // lines with nothing requested and nothing issued (Odoo templates with 0 qty) are hidden
      p.lines = agg.values.where((l) => l.allDemand > 0 || l.issued > 0).toList();
    }
    return pickings;
  }

  /// tripNo = 1 + number of earlier transfers in its chain; rootName.
  Future<void> _tripNumbers(List<Picking> pickings) async {
    final names = <int, String>{for (final p in pickings) p.id: p.name};
    final parents = <int, int?>{for (final p in pickings) p.id: m2oId(p.raw['backorder_id'])};
    var todo = parents.values.whereType<int>().where((v) => !parents.containsKey(v)).toSet();
    while (todo.isNotEmpty) {
      for (final r in await c.read('stock.picking', todo.toList(), ['name', 'backorder_id'])) {
        parents[r['id'] as int] = m2oId(r['backorder_id']);
        names[r['id'] as int] = str(r['name']);
      }
      todo = parents.values.whereType<int>().where((v) => !parents.containsKey(v)).toSet();
    }
    for (final p in pickings) {
      var n = 1, cur = p.id;
      while (parents[cur] != null) {
        n++;
        cur = parents[cur]!;
      }
      p.tripNo = n;
      p.rootName = names[cur] ?? p.name;
    }
  }

  /// Individual transfers (an open one = what is still to deliver for a request).
  /// [supplier]: requests other outlets made from this outlet; null = main-store requests only.
  Future<List<Picking>> requests({List<int>? outletIds, DateTime? from, DateTime? to, List<String>? states,
      String dateField = 'scheduled_date', bool withLines = true, int? supplier}) async {
    final dom = [..._reqDomain(), ..._sourceDom(supplier)];
    if (direct && outletIds != null && outletIds.isNotEmpty) {
      // ask Odoo only for the ticked shops (not every shop's transfers, hidden afterwards)
      final types = [for (final o in outletIds) typeOf(o)].whereType<int>().toSet().toList();
      if (types.isNotEmpty) dom.add(['picking_type_id', 'in', types]);
    }
    if (states != null) dom.add(['state', 'in', states]);
    if (from != null) dom.add([dateField, '>=', dayStartUtc(from)]);
    if (to != null) dom.add([dateField, '<=', dayEndUtc(to)]);
    var res = withLines ? await _attachMoves(await _pickings(dom)) : await _headers(await _pickings(dom));
    if (outletIds != null && outletIds.isNotEmpty) res = res.where((p) => outletIds.contains(p.outletId)).toList();
    await _tripNumbers(res);
    for (final p in res) {
      p.sentAt = splitSent(p.origin).$2;
      p.sent = p.sentAt != null || p.state != 'draft' || (!p.origin.startsWith(reqPrefix) && !p.entering);
      p.late = p.tripNo == 1 && !p.urgent && !p.note.contains(noRequestNote) && isLate(cfg, p.sentAt ?? p.raw['create_date'], p.scheduledDate);
    }
    return res;
  }

  Future<Picking?> request(int id) async {
    final res = await _attachMoves(await _pickings([['id', '=', id]]));
    if (res.isEmpty) return null;
    await _tripNumbers(res);
    return res.first;
  }

  // --------------------------------------------------------------- chains
  /// One entry per outlet request (original + backorders), filtered by REQUIRED date.
  Future<List<Chain>> chains({List<int>? outletIds, DateTime? from, DateTime? to, List<int>? rootIds,
      bool includeCancelled = true}) async {
    final dom = [..._reqDomain(), ['backorder_id', '=', false]];
    if (rootIds != null) dom.add(['id', 'in', rootIds]);
    if (from != null) dom.add(['scheduled_date', '>=', dayStartUtc(from)]);
    if (to != null) dom.add(['scheduled_date', '<=', dayEndUtc(to)]);
    var roots = await _pickings(dom);
    if (outletIds != null && outletIds.isNotEmpty) {
      roots = roots.where((r) => outletIds.contains(outletOf(r))).toList();
    }
    final members = <int, Picking>{for (final r in roots) r.id: r};
    final parentOf = <int, int?>{for (final r in roots) r.id: null};
    var frontier = members.keys.toList();
    while (frontier.isNotEmpty) {
      final kids = await _pickings([['backorder_id', 'in', frontier]]);
      frontier = [];
      for (final k in kids) {
        if (!members.containsKey(k.id)) {
          members[k.id] = k;
          parentOf[k.id] = m2oId(k.raw['backorder_id']);
          frontier.add(k.id);
        }
      }
    }
    await _attachMoves(members.values.toList());
    int rootOf(int id) {
      while (parentOf[id] != null) {
        id = parentOf[id]!;
      }
      return id;
    }

    final groups = <int, List<Picking>>{};
    for (final id in members.keys) {
      groups.putIfAbsent(rootOf(id), () => []).add(members[id]!);
    }
    final out = <Chain>[];
    for (final root in roots) {
      final mem = (groups[root.id] ?? [root])..sort((a, b) => a.id.compareTo(b.id));
      final ch = _makeChain(root, mem);
      if (includeCancelled || ch.state != 'Cancelled') out.add(ch);
    }
    return out;
  }

  Chain _makeChain(Picking root, List<Picking> mem) {
    final deliveries = mem.where((p) => p.state == 'done').toList();
    final open = mem.where((p) => openStates.contains(p.state)).firstOrNull;
    final onTheWay = mem.any((p) => p.awaitingShop);
    final lines = <int, Line>{};
    for (final p in mem) {
      for (final ln in p.lines) {
        final c = lines.putIfAbsent(ln.productId, () => ln.copyEmpty());
        if (p.awaitingShop) {
          // direct flow: issued by the store, not accepted by the shop yet
          c.requested += ln.requested;
          c.issued += ln.issued;
          if (ln.issued > 0) c.trips.add((p.name, ln.issued));
          if (keepBalanceOf(p.origin) && !closedOf(p.origin).contains(ln.productId)) {
            c.pending += (ln.requested - ln.issued).clamp(0, double.infinity).toDouble();
          }
        } else if (openStates.contains(p.state) || p.state == 'draft') {
          c.requested += ln.requested;
          c.pending += ln.requested; // draft / sent / open: not delivered yet, not short
        } else {
          c.requested += ln.allDemand;
          c.issued += ln.issued;
          if (ln.issued > 0) c.trips.add((p.name, ln.issued));
        }
      }
    }
    for (final c in lines.values) {
      c.short = (c.requested - c.issued - c.pending).clamp(0, double.infinity).toDouble();
      c.over = (c.issued - c.requested).clamp(0, double.infinity).toDouble();
    }
    String state;
    if (root.state == 'draft') {
      state = splitSent(root.origin).$2 != null || (!root.origin.startsWith(reqPrefix) && !root.entering) ? stSent : stDraft;
    } else if (onTheWay) {
      state = 'On the way';
    } else if (deliveries.isEmpty && open == null) {
      state = 'Cancelled';
    } else if (open != null && deliveries.isNotEmpty) {
      state = 'Partly delivered';
    } else if (open != null) {
      state = stToDo;
    } else {
      state = lines.values.any((c) => c.short > 0) ? 'Closed short' : 'Delivered';
    }
    final oid = outletOf(root);
    final late = !root.urgent && !root.note.contains(noRequestNote) &&
        isLate(cfg, splitSent(root.origin).$2 ?? root.raw['create_date'], root.scheduledDate);
    return Chain(root, mem, deliveries, open, state, lines.values.toList(), late, oid, outletName(oid));
  }

  /// Lines of the shop's latest request, for "Repeat last request".
  Future<(Chain?, List<(Rec, double)>)> lastRequestLines(int outletId) async {
    final last = await c.searchRead('stock.picking', [
      ..._reqDomain(),
      ['backorder_id', '=', false],
      ['state', '!=', 'cancel'],
      ..._outletDom(outletId),
    ], ['id'], order: 'scheduled_date desc, id desc', limit: 1);
    if (last.isEmpty) return (null, <(Rec, double)>[]);
    final ch = (await chains(rootIds: [last.first['id'] as int])).first;
    final allowed = await productsByIds(ch.lines.map((l) => l.productId));
    return (ch, [for (final l in ch.lines) if (allowed.containsKey(l.productId) && l.requested > 0) (allowed[l.productId]!, l.requested)]);
  }

  /// Products this shop requested most often in the last [days] days.
  Future<List<({int productId, int count, double qty})>> fastMovers(int outletId, {int days = 30, int limit = 60}) async {
    final since = toOdoo(DateTime.now().subtract(Duration(days: days)));
    final roots = await c.searchRead('stock.picking', [
      ..._reqDomain(),
      ['backorder_id', '=', false],
      ['state', 'not in', ['draft', 'cancel']],
      ..._outletDom(outletId),
      ['create_date', '>=', since],
    ], ['id']);
    if (roots.isEmpty) return [];
    final chs = await chains(rootIds: roots.map((r) => r['id'] as int).toList());
    final count = <int, int>{}, qty = <int, double>{};
    for (final ch in chs) {
      for (final l in ch.lines) {
        count[l.productId] = (count[l.productId] ?? 0) + 1;
        qty[l.productId] = (qty[l.productId] ?? 0) + l.requested;
      }
    }
    final out = [for (final k in count.keys) (productId: k, count: count[k]!, qty: qty[k]!)];
    out.sort((a, b) => a.count != b.count ? b.count.compareTo(a.count) : b.qty.compareTo(a.qty));
    return out.take(limit).toList();
  }

  // ---------------------------------------------------------------- ISSUE
  /// button_validate + answer Odoo's backorder question (keep balance or cancel it).
  Future<void> _runValidate(int pickingId, {bool keepBalance = false, Set<int> closeProducts = const {}}) async {
    dynamic res = await c.execute('stock.picking', 'button_validate', [[pickingId]]);
    var guard = 0;
    while (res is Map && res['res_model'] != null && guard < 4) {
      guard++;
      final model = res['res_model'] as String;
      final ctx = Map<String, dynamic>.from((res['context'] as Map?) ?? {});
      if (model == 'stock.backorder.confirmation') {
        final wiz = await c.create(model, {'pick_ids': [[4, pickingId]]}, context: ctx);
        res = await c.execute(model, keepBalance ? 'process' : 'process_cancel_backorder', [[wiz]], {'context': ctx});
      } else {
        throw AppError('Odoo asked for extra confirmation ($model). Please validate this transfer in Odoo.');
      }
    }
    final st = (await c.read('stock.picking', [pickingId], ['state'])).first['state'];
    if (st != 'done') throw AppError('Odoo did not complete the transfer (state: $st).');
    if (keepBalance && closeProducts.isNotEmpty) await _closeInBackorder(pickingId, closeProducts);
  }

  /// Balance kept for some products only: the closed products' remaining lines leave the balance
  /// (next trip) and are cancelled in a separate transfer, so their shortage stays on record.
  Future<void> _closeInBackorder(int pickingId, Set<int> closeProducts) async {
    final bo = await c.searchRead('stock.picking', [['backorder_id', '=', pickingId], ['state', 'in', openStates]], ['id'], limit: 1);
    if (bo.isEmpty) return;
    final boId = bo.first['id'] as int;
    final moves = await c.searchRead('stock.move', [['picking_id', '=', boId], ['state', 'not in', ['done', 'cancel']]], ['id', 'product_id']);
    final close = [for (final m in moves) if (closeProducts.contains(m2oId(m['product_id']))) m['id'] as int];
    if (close.isEmpty) return;
    if (close.length == moves.length) {
      await c.execute('stock.picking', 'action_cancel', [[boId]]);
      return;
    }
    final cid = await c.execute('stock.picking', 'copy', [boId], {'default': {'move_ids': [], 'backorder_id': pickingId}}) as int;
    await c.write('stock.move', close, {'picking_id': cid});
    await c.execute('stock.picking', 'action_cancel', [[cid]]);
  }

  /// One trip. issued = {productId: qty}; extra = products not on the request.
  /// Returns (receipt id, open balance id or null).
  Future<(int?, int?)> issue(int pickingId, Map<int, double> issued,
      {List<(Rec, double)> extra = const [], bool keepBalance = true, int run = 1, Set<int> closeProducts = const {}}) async {
    final pk = await request(pickingId);
    if (pk == null) throw AppError('Request not found.');
    if (pk.state == 'draft') throw AppError('This request is still a draft at the outlet (not accepted yet).');
    if (!openStates.contains(pk.state)) throw AppError('This request is already issued or cancelled.');
    if (pk.awaitingShop) throw AppError('This request is already on the way. The shop accepts it in Receiving first.');
    final total = issued.values.fold(0.0, (a, b) => a + b) + extra.fold(0.0, (a, e) => a + e.$2);
    if (total <= 0) throw AppError('Nothing to issue: all issued quantities are 0.');
    await _writeIssued(pk, issued, extra);
    if (direct) {
      // The shop validates when the goods arrive (Receiving -> Accept); remember this trip on the request.
      final o = stripIssue((await c.read('stock.picking', [pickingId], ['origin'])).first['origin']);
      await c.write('stock.picking', [pickingId],
          {'origin': '$o|ISSUED@${nowUtc()}|RUN=$run|BAL=${keepBalance ? 'keep' : 'close'}'
              '${keepBalance && closeProducts.isNotEmpty ? '|CLOSE=${closeProducts.join('.')}' : ''}'});
      return (null, null);
    }
    await _runValidate(pickingId, keepBalance: keepBalance, closeProducts: closeProducts);
    final rid = await ensureReceipt(pickingId, run: run);
    final bo = await c.searchRead('stock.picking', [['backorder_id', '=', pickingId], ['state', 'in', openStates]], ['id'], limit: 1);
    return (rid, bo.isEmpty ? null : bo.first['id'] as int);
  }

  /// Save the issued quantities on the transfer WITHOUT issuing (like Save in Odoo): they are
  /// there again when the request is opened later, on any device.
  Future<void> saveIssue(int pickingId, Map<int, double> issued, {List<(Rec, double)> extra = const []}) async {
    final pk = await request(pickingId);
    if (pk == null) throw AppError('Request not found.');
    if (pk.state == 'draft') throw AppError('Accept this NEW request first, then save.');
    if (!openStates.contains(pk.state) || pk.awaitingShop) throw AppError('This request is already issued or cancelled.');
    await _writeIssued(pk, issued, extra);
  }

  /// Issued quantities onto the open transfer's moves (extra products become new lines).
  Future<void> _writeIssued(Picking pk, Map<int, double> issued, List<(Rec, double)> extra) async {
    final pickingId = pk.id;
    final src = m2oId(pk.raw['location_id'])!, dest = m2oId(pk.raw['location_dest_id'])!;
    issued = Map.of(issued);
    if (extra.isNotEmpty) {
      _checkLines(extra);
      await c.write('stock.picking', [pickingId], {
        'move_ids': [for (final (p, q) in extra) [0, 0, _moveVals(p, q, src, dest)]]
      });
      final drafts = await c.searchRead('stock.move', [['picking_id', '=', pickingId], ['state', '=', 'draft']], ['id']);
      if (drafts.isNotEmpty) await c.execute('stock.picking', 'action_confirm', [[pickingId]]);
      for (final (p, q) in extra) {
        issued[p['id'] as int] = (issued[p['id'] as int] ?? 0) + q;
      }
      pk = (await request(pickingId))!;
    }
    for (final ln in pk.lines) {
      final want = issued[ln.productId] ?? 0.0;
      final live = ln.moves.where((m) => m['state'] != 'cancel' && m['state'] != 'done').toList();
      for (var i = 0; i < live.length; i++) {
        final q = i == 0 ? want : 0.0;
        await c.write('stock.move', [live[i]['id'] as int], {'quantity': q, 'picked': q > 0});
      }
    }
  }

  // ------------------------------------------------------------- RECEIPT
  List _receiptDomain() => [
        ['picking_type_id', '=', cfg['picking_type_id']],
        ['origin', '=like', '$rcvPrefix%'],
        ['location_id', '=', cfg['transit_location_id']],
      ];

  /// Creates the Transit -> Outlet transfer for one trip (if not there yet).
  Future<int?> ensureReceipt(int issuePickingId, {int? run}) async {
    final pk = await request(issuePickingId);
    if (pk == null || pk.state != 'done') return null;
    final base = '$rcvPrefix${pk.outletId}/${pk.name}';
    final found = await c.searchRead('stock.picking', ['|', ['origin', '=', base], ['origin', '=like', '$base/R%']], ['id'], limit: 1);
    if (found.isNotEmpty) return found.first['id'] as int;
    final lines = pk.lines.where((l) => l.issued > 0).toList();
    if (lines.isEmpty) return null;
    final src = cfg['transit_location_id'] as int, dest = pk.outletId!;
    final rid = await c.create('stock.picking', {
      'picking_type_id': cfg['picking_type_id'],
      'location_id': src,
      'location_dest_id': dest,
      'origin': base + (run != null ? '/R$run' : ''),
      'scheduled_date': pk.dateDone,
      'move_ids': [
        for (final l in lines)
          [0, 0, {
            'name': l.name, 'product_id': l.productId, 'product_uom_qty': l.issued,
            'product_uom': m2oId(l.product['uom_id']), 'location_id': src, 'location_dest_id': dest,
          }]
      ],
    });
    await c.execute('stock.picking', 'action_confirm', [[rid]]);
    return rid;
  }

  Future<List<Picking>> receipts({List<int>? outletIds, List<String>? states, DateTime? from, DateTime? to, int? run,
      Set<String>? refs}) async {
    if (direct) return _directReceipts(outletIds: outletIds, states: states, from: from, to: to, run: run);
    final dom = [..._receiptDomain()];
    if (outletIds != null && outletIds.isNotEmpty) dom.add(['location_dest_id', 'in', outletIds]);
    if (states != null) dom.add(['state', 'in', states]);
    if (from != null) dom.add(['scheduled_date', '>=', dayStartUtc(from)]);
    if (to != null) dom.add(['scheduled_date', '<=', dayEndUtc(to)]);
    var res = await _attachMoves(await _pickings(dom, order: 'scheduled_date desc, id desc'));
    if (run != null) res = res.where((p) => p.run == run).toList();
    if (refs != null) res = res.where((p) => refs.contains(p.ref)).toList();
    return res;
  }

  /// Direct flow: requests the store has issued (on the way / accepted), shaped like receipts.
  Future<List<Picking>> _directReceipts({List<int>? outletIds, List<String>? states, DateTime? from, DateTime? to, int? run}) async {
    final dom = [..._reqDomain(), ['origin', 'ilike', '|ISSUED@']];
    // everything sent INTO the shop (its location or one inside it), from production or another shop
    if (outletIds != null && outletIds.isNotEmpty) dom.add(['location_dest_id', 'child_of', outletIds]);
    if (states != null) dom.add(['state', 'in', states]);
    if (from != null) dom.add(['write_date', '>=', dayStartUtc(from)]); // issuing writes the transfer
    var res = await _attachMoves(await _pickings(dom, order: 'id desc'));
    if (from != null || to != null) {
      res = res.where((p) {
        final d = utcToLocal(p.issuedAt);
        if (d == null) return false;
        if (from != null && d.isBefore(dateOnly(from))) return false;
        if (to != null && !d.isBefore(dateOnly(to).add(const Duration(days: 1)))) return false;
        return true;
      }).toList();
    }
    if (run != null) res = res.where((p) => p.run == run).toList();
    // only this shop's deliveries (several shops may share a request type on a wrongly set device)
    if (outletIds != null && outletIds.isNotEmpty) res = res.where((p) => outletIds.contains(p.outletId)).toList();
    for (final p in res) {
      p.ref = p.name;
      p.receiptName = p.name;
      for (final l in p.lines) {
        l.asked = l.requested;
        l.requested = l.issued; // what the shop must find in the delivery
      }
    }
    return res;
  }

  /// Deliveries a shop sent to other shops (outlet-to-outlet), waiting or received - view only.
  Future<List<Picking>> sentToShops(int outletId, {bool showDone = false}) async {
    if (!direct) return [];
    final dom = [..._reqDomain(), ['origin', 'ilike', '|ISSUED@'], ['location_id', 'child_of', [outletId]],
      ['state', 'in', showDone ? ['confirmed', 'waiting', 'assigned', 'done'] : ['confirmed', 'waiting', 'assigned']]];
    final res = await _attachMoves(await _pickings(dom, order: 'id desc'));
    final out = res.where((p) => p.outletId != outletId).take(50).toList();
    for (final p in out) {
      for (final l in p.lines) {
        l.asked = l.requested;
        l.requested = l.issued;
      }
    }
    return out;
  }

  /// Where a delivery comes from: a shop's name, or the location (e.g. "Production").
  String sourceOf(Picking p) {
    final src = m2oId(p.raw['location_id']);
    for (final o in cfg.outlets) {
      if (o['location_id'] == src) return str(o['name']);
    }
    final n = m2oName(p.raw['location_id']);
    return n.startsWith('Virtual Locations/') ? n.substring('Virtual Locations/'.length) : n;
  }

  /// Only the receiving shop may confirm: [forOutlet] is the shop of the device confirming.
  Future<void> acceptReceipt(int receiptId, {int? forOutlet}) async {
    if (forOutlet != null) {
      final p = (await _pickings([['id', '=', receiptId]])).first;
      _setHeader(p);
      if (p.outletId != forOutlet) {
        throw AppError('This delivery is for ${p.outlet.isEmpty ? 'another shop' : p.outlet}. Only that shop can confirm it.');
      }
    }
    if (direct) {
      final pk = (await c.read('stock.picking', [receiptId], ['state', 'origin'])).first;
      if (pk['state'] == 'done') throw AppError('Already received.');
      if (issuedAtOf(pk['origin']) == null) throw AppError('The store has not sent this request yet.');
      await _runValidate(receiptId, keepBalance: keepBalanceOf(pk['origin']), closeProducts: closedOf(pk['origin']));
      // The balance (next trip) is a fresh request again: drop the trip markers Odoo copied onto it.
      for (final bo in await c.searchRead('stock.picking', [['backorder_id', '=', receiptId]], ['id', 'origin'])) {
        await c.write('stock.picking', [bo['id'] as int], {'origin': stripIssue(bo['origin'])});
      }
      return;
    }
    final rc = (await _attachMoves(await _pickings([['id', '=', receiptId]]))).firstOrNull;
    if (rc == null) throw AppError('Receipt not found.');
    if (rc.state == 'done') throw AppError('Already received.');
    for (final ln in rc.lines) {
      for (final m in ln.moves) {
        if (m['state'] != 'done' && m['state'] != 'cancel') {
          await c.write('stock.move', [m['id'] as int], {'quantity': numOf(m['product_uom_qty']), 'picked': true});
        }
      }
    }
    await _runValidate(receiptId);
  }

  // --------------------------------------------------------- dispatch data
  /// Trips loaded on the vehicle (one receipt per trip), shaped like issued pickings.
  Future<List<Picking>> dispatchData(DateTime from, DateTime to, {List<int>? outletIds, int? run}) async {
    if (direct) {
      final ps = await _directReceipts(outletIds: outletIds, from: from, to: to, run: run);
      await _tripNumbers(ps);
      for (final p in ps) {
        for (final l in p.lines) {
          l.issued = l.requested;
        }
        p.raw['date_done'] = p.issuedAt;
      }
      ps.sort((a, b) => a.outlet != b.outlet ? a.outlet.compareTo(b.outlet) : a.id.compareTo(b.id));
      return ps;
    }
    final rcs = await receipts(outletIds: outletIds, from: from, to: to, run: run);
    final names = rcs.map((r) => r.ref).toSet().toList();
    final issues = <String, Picking>{};
    if (names.isNotEmpty) {
      final ps = (await c.searchRead('stock.picking', [['name', 'in', names]], ['id', 'name', 'backorder_id', 'date_done']))
          .map(Picking.new)
          .toList();
      await _tripNumbers(ps);
      for (final p in ps) {
        issues[p.name] = p;
      }
    }
    rcs.sort((a, b) => a.outlet != b.outlet ? a.outlet.compareTo(b.outlet) : a.id.compareTo(b.id));
    final out = <Picking>[];
    for (final r in rcs) {
      final ip = issues[r.ref];
      final d = Picking({
        'id': r.id, 'name': r.ref, 'state': 'done',
        'date_done': ip?.dateDone.isNotEmpty == true ? ip!.dateDone : r.scheduledDate,
        'scheduled_date': r.scheduledDate, 'origin': r.origin,
      })
        ..outletId = r.outletId
        ..outlet = r.outlet
        ..run = r.run
        ..receiptName = r.name
        ..tripNo = ip?.tripNo ?? 1
        ..rootName = ip?.rootName ?? r.ref
        ..lines = [for (final l in r.lines) l..issued = l.requested];
      out.add(d);
    }
    return out;
  }

  // ----------------------------------------------------- shortage report
  Future<List<Chain>> shortageData(DateTime? from, DateTime? to, {List<int>? outletIds}) async {
    var chs = await chains(outletIds: outletIds, from: from, to: to, includeCancelled: false);
    chs = chs.where((c) => c.state != stDraft && c.state != stSent).toList();
    if (direct) {
      // the shop validates: a done trip is received, an issued one is on the way
      for (final ch in chs) {
        final rec = <int, double>{}, way = <int, double>{};
        for (final p in ch.members) {
          for (final l in p.lines) {
            if (p.state == 'done') rec[l.productId] = (rec[l.productId] ?? 0) + l.issued;
            if (p.awaitingShop) way[l.productId] = (way[l.productId] ?? 0) + l.issued;
          }
        }
        for (final l in ch.lines) {
          l.received = rec[l.productId] ?? 0;
          l.inTransit = way[l.productId] ?? 0;
        }
      }
      return chs;
    }
    final names = <String, Chain>{for (final c in chs) for (final p in c.deliveries) p.name: c};
    final received = <String, double>{}, transit = <String, double>{};
    if (names.isNotEmpty) {
      for (final r in await receipts(outletIds: outletIds, refs: names.keys.toSet())) {
        final ch = names[r.ref]!;
        for (final l in r.lines) {
          final k = '${ch.id}/${l.productId}';
          final m = r.state == 'done' ? received : transit;
          m[k] = (m[k] ?? 0) + l.requested;
        }
      }
    }
    for (final ch in chs) {
      for (final l in ch.lines) {
        l.received = received['${ch.id}/${l.productId}'] ?? 0;
        l.inTransit = transit['${ch.id}/${l.productId}'] ?? 0;
      }
    }
    return chs;
  }
}
