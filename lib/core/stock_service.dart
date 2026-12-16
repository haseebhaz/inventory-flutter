// Stock section (read-only): live stock figures from Odoo 18 for users with Inventory rights.
// Current stock comes from stock.quant / product quantities, history from done stock.move.line,
// open receipts and transfers from stock.picking. Nothing here writes to Odoo.
import 'odoo_client.dart';
import 'util.dart';

typedef SRec = Map<String, dynamic>;

/// Where to count stock: one location (and its sub-locations), one warehouse, or everything.
class StockScope {
  final int? warehouseId;
  final int? locationId;
  final String label;
  const StockScope({this.warehouseId, this.locationId, this.label = 'All warehouses'});
  bool get all => warehouseId == null && locationId == null;
  Map<String, dynamic> get context => {
        if (locationId != null) 'location': locationId,
        if (locationId == null && warehouseId != null) 'warehouse': warehouseId,
      };
}

class StockProduct {
  final SRec r;
  StockProduct(this.r);
  int get id => r['id'] as int;
  String get name => pname(r);
  String get code => str(r['default_code']);
  String get barcode => str(r['barcode']);
  String get category => m2oName(r['categ_id']);
  String get uom => m2oName(r['uom_id']);
  double get onHand => numOf(r['qty_available']);
  double get available => numOf(r['free_qty']);
  double get reserved => (onHand - available) < 0 ? 0 : onHand - available;
  double get incoming => numOf(r['incoming_qty']);
  double get outgoing => numOf(r['outgoing_qty']);
  double get forecast => numOf(r['virtual_available']);
  double get cost => numOf(r['standard_price']);
  double get price => numOf(r['list_price']);
  double get value => onHand * cost;
  String get image => str(r['image_128']);

  /// Out / Negative / Low (forecast below zero or nothing free) / Reserved / In stock
  String get status {
    if (onHand < 0) return 'Negative';
    if (onHand == 0) return 'Out';
    if (available <= 0) return 'Reserved';
    if (forecast < 0) return 'Low';
    return 'In stock';
  }
}

class Quant {
  final String warehouse, location;
  final int locationId;
  final double qty, reserved;
  Quant(this.warehouse, this.location, this.locationId, this.qty, this.reserved);
  double get available => qty - reserved;
}

class LedgerLine {
  final String date, reference, type, from, to, user, lot, state;
  final double qtyIn, qtyOut;
  double balance = 0;
  LedgerLine(this.date, this.reference, this.type, this.from, this.to, this.user, this.lot, this.state, this.qtyIn, this.qtyOut);
}

class OpenTransfer {
  final SRec r;
  final int lines;
  OpenTransfer(this.r, this.lines);
  int get id => r['id'] as int;
  String get name => str(r['name']);
  String get code => str(r['picking_type_code']);
  String get typeLabel => switch (code) { 'incoming' => 'Receipt', 'outgoing' => 'Delivery', _ => 'Transfer' };
  String get partner => m2oName(r['partner_id']);
  String get from => m2oName(r['location_id']);
  String get to => m2oName(r['location_dest_id']);
  String get state => str(r['state']);
  DateTime? get scheduled => utcToLocal(r['scheduled_date']);
  bool get overdue => scheduled != null && scheduled!.isBefore(DateTime.now());
}

const pickingStateLabel = {
  'draft': 'Draft',
  'waiting': 'Waiting another',
  'confirmed': 'Waiting',
  'assigned': 'Ready',
  'done': 'Done',
  'cancel': 'Cancelled',
};

class StockService {
  final OdooClient c;
  StockService(this.c);

  // ------------------------------------------------------------ rights + field checks
  bool? _rights;

  /// Inventory / User (stock.group_stock_user) or higher: the Stock section is shown.
  Future<bool> hasInventoryRights() async {
    if (_rights != null) return _rights!;
    try {
      final r = await c.execute('res.users', 'has_group', [
        [c.uid ?? await c.authenticate()],
        'stock.group_stock_user'
      ]);
      _rights = r == true;
    } catch (_) {
      // older / restricted servers: can the user read stock at all?
      try {
        await c.searchRead('stock.quant', [], ['id'], limit: 1);
        _rights = true;
      } catch (_) {
        _rights = false;
      }
    }
    return _rights!;
  }

  final Map<String, Set<String>> _fields = {};

  /// Field names of a model on this Odoo server (checked once; fields differ between versions).
  Future<Set<String>> fieldsOf(String model) async {
    if (_fields[model] != null) return _fields[model]!;
    final f = await c.execute(model, 'fields_get', [], {'attributes': ['type']}) as Map;
    return _fields[model] = f.keys.map((k) => '$k').toSet();
  }

  Future<List> _storable() async {
    final f = await fieldsOf('product.product');
    if (f.contains('is_storable')) return [['is_storable', '=', true]]; // Odoo 18
    return [['type', '=', 'product']]; // Odoo 15 - 17
  }

  Future<String> _mlQtyField() async {
    final f = await fieldsOf('stock.move.line');
    if (f.contains('quantity_product_uom')) return 'quantity_product_uom';
    if (f.contains('quantity')) return 'quantity';
    return 'qty_done';
  }

  // ------------------------------------------------------------ lists for filters
  List<SRec>? _wh, _locs, _cats;
  List<SRec>? get cachedWarehouses => _wh;
  List<SRec>? get cachedLocations => _locs;
  List<SRec>? get cachedCategories => _cats;

  Future<List<SRec>> warehouses() async =>
      _wh ??= await c.searchRead('stock.warehouse', [], ['id', 'name', 'code', 'lot_stock_id', 'view_location_id'], order: 'name');

  Future<List<SRec>> internalLocations() async => _locs ??= await c.searchRead(
      'stock.location', [['usage', '=', 'internal']], ['id', 'complete_name', 'warehouse_id'],
      order: 'complete_name');

  Future<List<SRec>> categories() async =>
      _cats ??= await c.searchRead('product.category', [], ['id', 'complete_name'], order: 'complete_name');

  // ------------------------------------------------------------ stock count / adjustments
  bool? _invAdmin;

  /// Inventory / Administrator: may apply counted quantities (changes on hand).
  Future<bool> isInventoryAdmin() async {
    if (_invAdmin != null) return _invAdmin!;
    try {
      _invAdmin = await c.execute('res.users', 'has_group', [[c.uid ?? await c.authenticate()], 'stock.group_stock_manager']) == true;
    } catch (_) {
      _invAdmin = false;
    }
    return _invAdmin!;
  }

  /// Internal locations inside [roots] (a shop's or warehouse's stock location), for the location filter.
  Future<List<SRec>> locationsUnder(List<int> roots) async => roots.isEmpty
      ? []
      : c.searchRead('stock.location', [['id', 'child_of', roots], ['usage', '=', 'internal']], ['id', 'complete_name'],
          order: 'complete_name');

  static const _inv = {'inventory_mode': true};

  /// Products in [locationId] (and locations inside it) with on hand and the saved count.
  Future<List<CountLine>> countLines(int locationId, {int? categId, String search = '', bool includeZero = false}) async {
    final prodDom = <dynamic>[];
    if (categId != null) prodDom.add(['product_id.categ_id', 'child_of', categId]);
    final q = search.trim();
    if (q.isNotEmpty) {
      prodDom.addAll(['|', '|', ['product_id.name', 'ilike', q], ['product_id.default_code', 'ilike', q], ['product_id.barcode', '=', q]]);
    }
    final quants = await c.searchRead(
        'stock.quant',
        [['location_id', 'child_of', locationId], ['location_id.usage', '=', 'internal'], ...prodDom],
        ['id', 'product_id', 'location_id', 'quantity', 'inventory_quantity', 'inventory_quantity_set', 'product_uom_id'],
        limit: 800);
    final ids = {for (final r in quants) m2oId(r['product_id'])}.whereType<int>().toList();
    final out = <CountLine>[];
    final prods = <int, SRec>{};
    if (ids.isNotEmpty) {
      for (final r in await c.read('product.product', ids, ['id', 'display_name', 'default_code', 'barcode', 'standard_price', 'uom_id'])) {
        prods[r['id'] as int] = r;
      }
    }
    for (final r in quants) {
      final pid = m2oId(r['product_id']);
      if (pid == null) continue;
      if (!includeZero && numOf(r['quantity']) == 0 && r['inventory_quantity_set'] != true) continue;
      out.add(CountLine(prods[pid] ?? {'id': pid, 'display_name': m2oName(r['product_id'])}, m2oId(r['location_id'])!,
          m2oName(r['location_id']), numOf(r['quantity']),
          quantId: r['id'] as int, counted: r['inventory_quantity_set'] == true ? numOf(r['inventory_quantity']) : null));
    }
    if (includeZero) {
      // products with no stock record in this location yet (can still be counted)
      final pDom = [...await _storable(), if (categId != null) ['categ_id', 'child_of', categId],
        if (q.isNotEmpty) ...['|', '|', ['name', 'ilike', q], ['default_code', 'ilike', q], ['barcode', '=', q]],
        if (ids.isNotEmpty) ['id', 'not in', ids]];
      for (final r in await c.searchRead('product.product', pDom,
          ['id', 'display_name', 'default_code', 'barcode', 'standard_price', 'uom_id'], limit: 300, order: 'name')) {
        out.add(CountLine(r, locationId, '', 0));
      }
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  /// Save counted quantities in Odoo (not applied: on hand does not change yet). null = clear the count.
  Future<void> saveCounts(Map<CountLine, double?> counts) async {
    for (final e in counts.entries) {
      final l = e.key;
      if (e.value == null) {
        if (l.quantId != null) await c.execute('stock.quant', 'action_clear_inventory_quantity', [[l.quantId]], {'context': _inv});
        l.counted = null;
        continue;
      }
      if (l.quantId != null) {
        await c.execute('stock.quant', 'write', [[l.quantId], {'inventory_quantity': e.value}], {'context': _inv});
      } else {
        l.quantId = await c.create('stock.quant',
            {'product_id': l.productId, 'location_id': l.locationId, 'inventory_quantity': e.value}, context: _inv);
      }
      l.counted = e.value;
    }
  }

  /// Apply saved counts: Odoo makes the adjustment moves (with [reason] as their name).
  Future<void> applyCounts(List<CountLine> lines, String reason) async {
    final ids = [for (final l in lines) if (l.quantId != null && l.counted != null) l.quantId!];
    if (ids.isEmpty) return;
    await c.execute('stock.quant', 'action_apply_inventory', [ids],
        {'context': {..._inv, if (reason.trim().isNotEmpty) 'inventory_name': reason.trim()}});
  }

  // ------------------------------------------------------------ products
  static const _productFields = [
    'id', 'name', 'display_name', 'default_code', 'barcode', 'categ_id', 'uom_id', 'qty_available', 'free_qty',
    'incoming_qty', 'outgoing_qty', 'virtual_available', 'standard_price', 'list_price',
  ];

  /// Which products: name / item code / barcode text, category, stock filter.
  Future<List> productDomain({String text = '', int? categId, String show = 'all'}) async {
    final d = <dynamic>[...await _storable()];
    final t = text.trim();
    if (t.isNotEmpty) {
      d.addAll(['|', '|', ['name', 'ilike', t], ['default_code', 'ilike', t], ['barcode', 'ilike', t]]);
    }
    if (categId != null) d.add(['categ_id', 'child_of', categId]);
    switch (show) {
      case 'zero':
        d.add(['qty_available', '=', 0]);
      case 'negative':
        d.add(['qty_available', '<', 0]);
      case 'instock':
        d.add(['qty_available', '>', 0]);
      case 'incoming':
        d.add(['incoming_qty', '>', 0]);
      case 'outgoing':
        d.add(['outgoing_qty', '>', 0]);
    }
    return d;
  }

  /// One page of products with stock figures for [scope].
  Future<(List<StockProduct>, int)> products(StockScope scope,
      {String text = '', int? categId, String show = 'all', String order = 'name', int offset = 0, int limit = 50, bool images = false}) async {
    final dom = await productDomain(text: text, categId: categId, show: show);
    final ctx = scope.context;
    final rows = await c.execute('product.product', 'search_read', [dom], {
      'fields': [..._productFields, if (images) 'image_128'],
      'order': order,
      'offset': offset,
      'limit': limit,
      'context': ctx,
    }) as List;
    final count = await c.execute('product.product', 'search_count', [dom], {'context': ctx}) as num;
    return ([for (final r in rows) StockProduct(Map<String, dynamic>.from(r as Map))], count.toInt());
  }

  /// Every matching product (no paging): for totals and Excel / PDF export.
  Future<List<StockProduct>> allProducts(StockScope scope, {String text = '', int? categId, String show = 'all', String order = 'name'}) async {
    final dom = await productDomain(text: text, categId: categId, show: show);
    final out = <StockProduct>[];
    const page = 2000;
    for (var off = 0;; off += page) {
      final rows = await c.execute('product.product', 'search_read', [dom],
          {'fields': _productFields, 'order': order, 'offset': off, 'limit': page, 'context': scope.context}) as List;
      out.addAll(rows.map((r) => StockProduct(Map<String, dynamic>.from(r as Map))));
      if (rows.length < page) break;
    }
    return out;
  }

  Future<StockProduct?> product(int id, {StockScope scope = const StockScope()}) async {
    final rows = await c.execute('product.product', 'read', [
      [id]
    ], {
      'fields': [..._productFields, 'image_128'],
      'context': scope.context
    }) as List;
    return rows.isEmpty ? null : StockProduct(Map<String, dynamic>.from(rows.first as Map));
  }

  /// Exact barcode / item code, also a packaging barcode (bag, outer, carton). Returns the product and
  /// the packaging found, if any.
  Future<(StockProduct?, SRec?)> findByCode(String code) async {
    final t = code.trim();
    if (t.isEmpty) return (null, null);
    final base = await _storable();
    for (final f in ['barcode', 'default_code']) {
      final ids = await c.execute('product.product', 'search', [
        [...base, [f, '=', t]]
      ], {'limit': 1}) as List;
      if (ids.isNotEmpty) return (await product((ids.first as num).toInt()), null);
    }
    try {
      final pk = await c.searchRead('product.packaging', [['barcode', '=', t]], ['id', 'name', 'qty', 'product_id'], limit: 1);
      if (pk.isNotEmpty) {
        final pid = m2oId(pk.first['product_id']);
        if (pid != null) return (await product(pid), pk.first);
      }
    } catch (_) {} // packagings not enabled
    return (null, null);
  }

  Future<List<SRec>> packagings(int productId) async {
    try {
      return await c.searchRead('product.packaging', [['product_id', '=', productId]], ['name', 'qty', 'barcode'], order: 'qty');
    } catch (_) {
      return [];
    }
  }

  /// Stock of one product in each internal location (where it is not zero).
  Future<List<Quant>> quants(int productId) async {
    final rows = await c.searchRead('stock.quant', [
      ['product_id', '=', productId],
      ['location_id.usage', '=', 'internal'],
    ], [
      'location_id', 'warehouse_id', 'quantity', 'reserved_quantity'
    ]);
    final by = <int, Quant>{};
    for (final r in rows) {
      final lid = m2oId(r['location_id']) ?? 0;
      final q = by[lid];
      final qty = numOf(r['quantity']) + (q?.qty ?? 0);
      final res = numOf(r['reserved_quantity']) + (q?.reserved ?? 0);
      by[lid] = Quant(m2oName(r['warehouse_id']), m2oName(r['location_id']), lid, qty, res);
    }
    final list = by.values.where((q) => q.qty != 0 || q.reserved != 0).toList()
      ..sort((a, b) => '${a.warehouse}${a.location}'.compareTo('${b.warehouse}${b.location}'));
    return list;
  }

  // ------------------------------------------------------------ ledger
  Future<List<int>> _subLocations(int locationId) async =>
      (await c.execute('stock.location', 'search', [
        [['id', 'child_of', locationId]]
      ]) as List)
          .map((e) => (e as num).toInt())
          .toList();

  /// Done stock movements of one product in [scope] from [from] to [to], with opening and running balance.
  /// Moves between two locations inside the scope are left out (they do not change its stock).
  Future<(double, List<LedgerLine>)> ledger(int productId, StockScope scope, DateTime from, DateTime to) async {
    final qf = await _mlQtyField();
    // locations inside the scope (null = every internal location)
    final List<int>? inside = await _scopeLocations(scope);
    bool isIn(SRec r) {
      final s = m2oId(r['location_id']), d = m2oId(r['location_dest_id']);
      final sIn = inside != null ? inside.contains(s) : _usage[s] == 'internal';
      final dIn = inside != null ? inside.contains(d) : _usage[d] == 'internal';
      return dIn && !sIn;
    }

    bool isOut(SRec r) {
      final s = m2oId(r['location_id']), d = m2oId(r['location_dest_id']);
      final sIn = inside != null ? inside.contains(s) : _usage[s] == 'internal';
      final dIn = inside != null ? inside.contains(d) : _usage[d] == 'internal';
      return sIn && !dIn;
    }

    final touch = inside != null
        ? ['|', ['location_id', 'in', inside], ['location_dest_id', 'in', inside]]
        : ['|', ['location_id.usage', '=', 'internal'], ['location_dest_id.usage', '=', 'internal']];
    final base = [['product_id', '=', productId], ['state', '=', 'done'], ...touch];
    final fields = ['date', 'reference', 'location_id', 'location_dest_id', 'picking_code', 'lot_id', 'write_uid', 'state', qf];
    if (inside == null) await _loadUsage();

    // opening: everything done before [from]
    var opening = 0.0;
    const page = 5000;
    for (var off = 0;; off += page) {
      final chunk = await c.execute('stock.move.line', 'search_read', [
        [...base, ['date', '<', dayStartUtc(from)]]
      ], {'fields': ['location_id', 'location_dest_id', qf], 'offset': off, 'limit': page}) as List;
      for (final x in chunk) {
        final r = Map<String, dynamic>.from(x as Map);
        if (isIn(r)) opening += numOf(r[qf]);
        if (isOut(r)) opening -= numOf(r[qf]);
      }
      if (chunk.length < page) break;
    }
    final rows = await c.searchRead('stock.move.line', [
      ...base,
      ['date', '>=', dayStartUtc(from)],
      ['date', '<=', dayEndUtc(to)]
    ], fields, order: 'date asc, id asc');
    final lines = <LedgerLine>[];
    var bal = opening;
    for (final r in rows) {
      final i = isIn(r), o = isOut(r);
      if (!i && !o) continue;
      final q = numOf(r[qf]);
      final l = LedgerLine(str(r['date']), str(r['reference']), _moveType(r), m2oName(r['location_id']), m2oName(r['location_dest_id']),
          m2oName(r['write_uid']), m2oName(r['lot_id']), str(r['state']), i ? q : 0, o ? q : 0);
      bal += l.qtyIn - l.qtyOut;
      l.balance = bal;
      lines.add(l);
    }
    return (opening, lines);
  }

  Future<List<int>?> _scopeLocations(StockScope scope) async {
    if (scope.locationId != null) return _subLocations(scope.locationId!);
    if (scope.warehouseId != null) {
      final wh = (await warehouses()).where((w) => w['id'] == scope.warehouseId).toList();
      final view = wh.isEmpty ? null : m2oId(wh.first['view_location_id']);
      return view == null ? <int>[] : _subLocations(view);
    }
    return null;
  }

  final Map<int?, String> _usage = {};
  Future<void> _loadUsage() async {
    if (_usage.isNotEmpty) return;
    for (final r in await c.searchRead('stock.location', [], ['id', 'usage'], context: {'active_test': false})) {
      _usage[r['id'] as int] = str(r['usage']);
    }
  }

  String _moveType(SRec r) {
    final code = str(r['picking_code']);
    if (code == 'incoming') return 'Receipt';
    if (code == 'outgoing') return 'Delivery';
    if (code == 'internal') return 'Transfer';
    final s = m2oName(r['location_id']).toLowerCase(), d = m2oName(r['location_dest_id']).toLowerCase();
    if (s.contains('inventory adjustment') || d.contains('inventory adjustment')) return 'Adjustment';
    if (s.contains('scrap') || d.contains('scrap')) return 'Scrap';
    if (s.contains('production') || d.contains('production')) return 'Production';
    return code.isEmpty ? 'Move' : code;
  }

  /// Last done movements of a product (any internal location), newest first: the product timeline.
  Future<List<LedgerLine>> recentMoves(int productId, {int limit = 15}) async {
    final qf = await _mlQtyField();
    await _loadUsage();
    final rows = await c.searchRead('stock.move.line', [
      ['product_id', '=', productId],
      ['state', '=', 'done'],
    ], ['date', 'reference', 'location_id', 'location_dest_id', 'picking_code', 'lot_id', 'write_uid', 'state', qf],
        order: 'date desc, id desc', limit: limit);
    return [
      for (final r in rows)
        LedgerLine(
            str(r['date']),
            str(r['reference']),
            _moveType(r),
            m2oName(r['location_id']),
            m2oName(r['location_dest_id']),
            m2oName(r['write_uid']),
            m2oName(r['lot_id']),
            str(r['state']),
            _usage[m2oId(r['location_dest_id'])] == 'internal' && _usage[m2oId(r['location_id'])] != 'internal' ? numOf(r[qf]) : 0,
            _usage[m2oId(r['location_id'])] == 'internal' && _usage[m2oId(r['location_dest_id'])] != 'internal' ? numOf(r[qf]) : 0)
    ];
  }

  // ------------------------------------------------------------ open receipts / transfers
  /// Not-done receipts, deliveries and transfers. [types]: incoming / internal / outgoing.
  Future<List<OpenTransfer>> openTransfers({Set<String> types = const {'incoming', 'internal', 'outgoing'}, int? warehouseId,
      DateTime? until, bool overdueOnly = false}) async {
    final d = <dynamic>[
      ['state', 'in', ['draft', 'waiting', 'confirmed', 'assigned']],
      ['picking_type_code', 'in', types.toList()],
    ];
    if (warehouseId != null) d.add(['picking_type_id.warehouse_id', '=', warehouseId]);
    if (overdueOnly) {
      d.add(['scheduled_date', '<', nowUtc()]);
    } else if (until != null) {
      d.add(['scheduled_date', '<=', dayEndUtc(until)]);
    }
    final rows = await c.searchRead('stock.picking', d,
        ['id', 'name', 'picking_type_code', 'partner_id', 'location_id', 'location_dest_id', 'scheduled_date', 'state', 'origin', 'move_ids'],
        order: 'scheduled_date asc, id asc', limit: 1000);
    return [for (final r in rows) OpenTransfer(r, (r['move_ids'] as List?)?.length ?? 0)];
  }

  /// Product lines of one transfer: demand and quantity done / reserved.
  Future<List<SRec>> transferLines(int pickingId) => c.searchRead('stock.move', [['picking_id', '=', pickingId]],
      ['product_id', 'product_uom_qty', 'quantity', 'product_uom', 'state'],
      order: 'id');

  // ================================================================ Phase 2: numbers (read-only)
  /// Locations counted for [scope] (the location / warehouse and everything under it).
  Future<List<int>> scopeLocations(StockScope scope) async => (await _scopeLocations(scope)) ?? <int>[];

  /// Current stock lines (stock.quant) in the scope: product, quantity, incoming date.
  Future<List<SRec>> quantsIn(StockScope scope) async {
    final locs = await scopeLocations(scope);
    if (locs.isEmpty) return [];
    final out = <SRec>[];
    const page = 5000;
    for (var off = 0;; off += page) {
      final rows = await c.execute('stock.quant', 'search_read', [
        [['location_id', 'in', locs]]
      ], {
        'fields': ['product_id', 'quantity', 'reserved_quantity', 'in_date', 'location_id'],
        'offset': off,
        'limit': page,
      }) as List;
      out.addAll(rows.map((r) => Map<String, dynamic>.from(r as Map)));
      if (rows.length < page) break;
    }
    return out;
  }

  /// Name, code, category, unit and cost of these products (archived ones too).
  Future<Map<int, SRec>> productInfo(Iterable<int> ids) async {
    final list = ids.toSet().toList();
    if (list.isEmpty) return {};
    final out = <int, SRec>{};
    for (var i = 0; i < list.length; i += 2000) {
      final part = list.sublist(i, i + 2000 > list.length ? list.length : i + 2000);
      final rows = await c.execute('product.product', 'read', [part], {
        'fields': ['id', 'name', 'display_name', 'default_code', 'categ_id', 'uom_id', 'standard_price'],
        'context': {'active_test': false},
      }) as List;
      for (final r in rows) {
        final m = Map<String, dynamic>.from(r as Map);
        out[m['id'] as int] = m;
      }
    }
    return out;
  }

  /// Unit value per product from Odoo's stock valuation (what accounting sees): total value / total qty.
  /// null when the user may not read valuation (then the product cost is used).
  Future<Map<int, double>?> valuationUnitCost(Iterable<int> ids) async {
    final list = ids.toSet().toList();
    if (list.isEmpty) return {};
    try {
      final rows = await c.execute('stock.valuation.layer', 'read_group', [
        [['product_id', 'in', list]],
        ['product_id', 'value:sum', 'quantity:sum'],
        ['product_id'],
      ], {'lazy': false}) as List;
      final out = <int, double>{};
      for (final r in rows) {
        final m = r as Map;
        final pid = m2oId(m['product_id']);
        final q = numOf(m['quantity']), v = numOf(m['value']);
        if (pid != null && q.abs() > 0.0001) out[pid] = v / q;
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Reordering rules (min / max) for locations in the scope.
  Future<List<SRec>> orderpoints(StockScope scope) async {
    final locs = await scopeLocations(scope);
    if (locs.isEmpty) return [];
    final f = await fieldsOf('stock.warehouse.orderpoint');
    final want = ['product_id', 'location_id', 'product_min_qty', 'product_max_qty', 'qty_on_hand', 'qty_forecast', 'qty_to_order', 'product_uom']
        .where(f.contains)
        .toList();
    try {
      return await c.searchRead('stock.warehouse.orderpoint', [['location_id', 'in', locs]], want, order: 'product_id');
    } catch (_) {
      return [];
    }
  }

  /// Quantity that left the scope per product (done moves to anywhere outside it) in the last [days].
  Future<Map<int, double>> outQty(StockScope scope, int days) async {
    final locs = await scopeLocations(scope);
    if (locs.isEmpty) return {};
    final rows = await c.execute('stock.move', 'read_group', [
      [
        ['state', '=', 'done'],
        ['location_id', 'in', locs],
        ['location_dest_id', 'not in', locs],
        ['date', '>=', dayStartUtc(DateTime.now().subtract(Duration(days: days)))],
      ],
      ['product_id', 'product_qty:sum'],
      ['product_id'],
    ], {'lazy': false}) as List;
    return {
      for (final r in rows)
        if (m2oId((r as Map)['product_id']) != null) m2oId(r['product_id'])!: numOf(r['product_qty'])
    };
  }

  /// Open receipts / transfers coming INTO the scope that are overdue.
  Future<int> overdueIncoming(StockScope scope) async {
    final locs = await scopeLocations(scope);
    if (locs.isEmpty) return 0;
    final n = await c.execute('stock.picking', 'search_count', [
      [
        ['state', 'in', ['draft', 'waiting', 'confirmed', 'assigned']],
        ['location_dest_id', 'in', locs],
        ['scheduled_date', '<', nowUtc()],
      ]
    ]) as num;
    return n.toInt();
  }
}

/// One product in one location for the stock count (Adjustments tab).
class CountLine {
  final SRec product;
  final int locationId;
  final String location;
  final double onHand;
  int? quantId;
  /// saved count in Odoo (inventory_quantity), null = not counted
  double? counted;
  CountLine(this.product, this.locationId, this.location, this.onHand, {this.quantId, this.counted});
  int get productId => product['id'] as int;
  String get name => str(product['display_name']);
  String get code => str(product['default_code']);
  String get barcode => str(product['barcode']);
  String get uom => m2oName(product['uom_id']);
  double get cost => numOf(product['standard_price']);
  double? get diff => counted == null ? null : counted! - onHand;
}
