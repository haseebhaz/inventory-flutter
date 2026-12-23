// Settings: Odoo workflow (mode, locations, outlets, product filter, cut-off) and printers.
import 'package:flutter/material.dart';

import '../core/util.dart';
import '../print/printer.dart' as prn;
import '../print/reports.dart';
import 'app_state.dart';
import 'common.dart';
import 'theme.dart';

class SettingsPage extends StatefulWidget {
  final AppState app;
  const SettingsPage(this.app, {super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final Map<String, dynamic> c = Map<String, dynamic>.from(widget.app.cfg.data);
  late final Map<String, dynamic> pc = Map<String, dynamic>.from(widget.app.cfg.print);
  List<Map<String, dynamic>> locs = [], ptypes = [], scrapLocs = [];
  /// Expired report: scrap location(s) and extra source locations (vans, central store...)
  late final Set<int> scrapIds = {for (final e in (c['scrap_location_ids'] as List?) ?? []) (e as num).toInt()};
  late final Map<int, String> scrapSrc = {
    for (final e in (c['scrap_sources'] as List?) ?? []) (e as Map)['location_id'] as int: str(e['name'])
  };
  List<String> printers = [];
  List<(String, String)> bt = [];
  late final Map<int, String> chosen = {for (final o in widget.app.cfg.outlets) o['location_id'] as int: str(o['name'])};
  late final Map<int, int?> otype = {for (final o in widget.app.cfg.outlets) o['location_id'] as int: o['picking_type_id'] as int?};
  bool get direct => c['flow'] == 'direct';

  /// The shop's own request type: one that delivers into this shop, preferring a name with "Req".
  int? _guessType(int loc) {
    // delivers into this shop and does not take stock from a shop (its own or another)
    final into = ptypes.where((p) {
      final src = m2oId(p['default_location_src_id']);
      return m2oId(p['default_location_dest_id']) == loc && src != null && src != loc && !chosen.containsKey(src);
    }).toList();
    final req = into.where((p) => str(p['display_name']).toLowerCase().contains('req')).toList();
    return (req.isNotEmpty ? req : into).firstOrNull?['id'] as int?;
  }
  /// Problem with a shop's request operation type, or null when it is fine: requests must come from the
  /// store / production, never from the shop itself or another shop (the store would not see them).
  String? _typeProblem(int loc) {
    final id = otype[loc];
    if (id == null) return null;
    final dup = [
      for (final e in otype.entries)
        if (e.key != loc && e.value == id && chosen.containsKey(e.key)) chosen[e.key] ?? 'another shop'
    ];
    if (dup.isNotEmpty) {
      return 'Same request type as ${dup.join(', ')}. Each shop needs its own request type, '
          'otherwise its orders show under the wrong shop.';
    }
    final t = ptypes.where((p) => p['id'] == id).firstOrNull;
    if (t == null) return null;
    final src = m2oId(t['default_location_src_id']);
    final srcName = m2oName(t['default_location_src_id']);
    if (src == null) return 'This operation type has no default source location in Odoo, so requests cannot be made.';
    if (src == loc) {
      return 'This operation type takes stock from this shop itself ($srcName). The store would never see its requests. '
          "Choose the shop's request type (from Virtual Locations/Production), or change its default source location in Odoo.";
    }
    if (chosen.containsKey(src)) {
      return 'This operation type takes stock from another shop ($srcName). The store would never see its requests. '
          "Choose the shop's request type (from Virtual Locations/Production), or change its default source location in Odoo.";
    }
    return null;
  }

  late final company = TextEditingController(text: str(c['company_name']));
  late final flabel = TextEditingController(text: str(c['product_filter_label']));
  late final ffield = TextEditingController(text: str(c['product_filter_field']));
  late final cutoff = TextEditingController(text: str(c['cutoff_time']));
  late final shortNames = TextEditingController(text: (c['shop_short_names'] as String?) ?? defaultShopShortNames);
  late final quiet = TextEditingController(text: '${(c['odoo_quiet_minutes'] as num?)?.toInt() ?? 30}');
  bool loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final s = widget.app.service!;
    await run(context, () async {
      locs = await s.listLocations();
      ptypes = await s.listPickingTypes();
      try {
        scrapLocs = await s.listScrapLocations();
      } catch (_) {}
      printers = await prn.windowsPrinters();
      if (prn.isAndroid) bt = await prn.bluetoothPrinters();
    });
    if (mounted) setState(() => loading = false);
  }

  String _friendly(Map<String, dynamic> l) {
    final full = str(l['complete_name']);
    if (l['warehouse_id'] is List && full.endsWith('/Stock')) return m2oName(l['warehouse_id']);
    return full;
  }

  DropdownButtonFormField<T> _dd<T>(String label, T? value, List<(T, String)> items, ValueChanged<T?>? on) =>
      DropdownButtonFormField<T>(
        key: ValueKey('$label|$value'),
        initialValue: items.any((e) => e.$1 == value) ? value : null,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [for (final (v, t) in items) DropdownMenuItem(value: v, child: Text(t, overflow: TextOverflow.ellipsis))],
        onChanged: on,
      );

  List<(int, String)> _locItems(List<String> usages) =>
      [for (final l in locs) if (usages.contains(l['usage'])) (l['id'] as int, str(l['complete_name']))];

  Future<void> _save({bool share = false}) async {
    c['company_name'] = company.text.trim();
    c['product_filter_label'] = flabel.text.trim();
    c['product_filter_field'] = ffield.text.trim();
    c['shop_short_names'] = shortNames.text.trim();
    c['odoo_quiet_minutes'] = (int.tryParse(quiet.text.trim()) ?? 30).clamp(0, 1440);
    c['cutoff_time'] = RegExp(r'^\d{1,2}:\d\d$').hasMatch(cutoff.text.trim()) ? cutoff.text.trim() : '21:00';
    c['outlets'] = [
      for (final e in chosen.entries) {'location_id': e.key, 'name': e.value, if (otype[e.key] != null) 'picking_type_id': otype[e.key]}
    ];
    c['print'] = pc;
    c['scrap_location_ids'] = scrapIds.toList();
    c['scrap_sources'] = [for (final e in scrapSrc.entries) if (!chosen.containsKey(e.key)) {'location_id': e.key, 'name': e.value}];
    final missing = <String>[];
    if (direct) {
      for (final e in chosen.entries) {
        if (otype[e.key] == null) missing.add('the request operation type of ${e.value}');
        if (_typeProblem(e.key) != null) missing.add('a request operation type of ${e.value} that comes from the store / production (see the red note under it)');
      }
    } else {
      if (c['picking_type_id'] == null) missing.add('operation type');
      if (c['store_location_id'] == null) missing.add('store location');
      if (c['transit_location_id'] == null) missing.add('transit location');
      if (c['store_location_id'] != null && c['store_location_id'] == c['transit_location_id']) missing.add('transit must differ from the store');
    }
    if (chosen.isEmpty) missing.add('at least one outlet');
    if (c['mode'] == 'outlet' && !chosen.containsKey(c['outlet_location_id'])) missing.add("'This shop' must be one of the ticked outlets");
    final names = chosen.values.toList();
    if (names.toSet().length != names.length) missing.add('each outlet needs its own name');
    if (missing.isNotEmpty) {
      await message(context, 'Settings', 'Please set: ${missing.join(', ')}');
      return;
    }
    widget.app.cfg.data
      ..clear()
      ..addAll(c);
    await widget.app.cfg.save();
    await widget.app.saveUser(); // this user's mode / shop / text size follow them to every device
    if (share) {
      final ok = await run(context, () async {
        await widget.app.service!.saveShared(widget.app.cfg.data);
        return true;
      }, title: 'Save for all devices');
      if (ok == true) {
        await widget.app.syncShared();
        if (mounted) toast(context, 'Saved in Odoo - every device uses these settings at its next sign-in / start.');
      }
    }
    widget.app.refresh();
    if (mounted) Navigator.pop(context);
  }

  /// Network receipt printer: IP, port 9100, and a connection check (prints nothing).
  Widget _netFields() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            flex: 2,
            child: TextFormField(
              initialValue: str(pc['net_ip']),
              decoration: const InputDecoration(labelText: 'Printer IP address', hintText: '192.168.1.50'),
              keyboardType: TextInputType.number,
              onChanged: (v) => pc['net_ip'] = v.trim(),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextFormField(
              initialValue: '${(pc['net_port'] as num?)?.toInt() ?? 9100}',
              decoration: const InputDecoration(labelText: 'Port'),
              keyboardType: TextInputType.number,
              onChanged: (v) => pc['net_port'] = int.tryParse(v.trim()) ?? 9100,
            ),
          ),
          const SizedBox(width: 10),
          OutlinedButton.icon(
            icon: const Icon(Icons.lan_outlined),
            label: const Text('Check connection'),
            onPressed: () async {
              final err = await prn.checkNetworkPrinter(pc);
              if (!mounted) return;
              toast(context, err ?? 'Printer found at ${str(pc['net_ip'])}:${(pc['net_port'] as num?)?.toInt() ?? 9100}.');
            },
          ),
        ]),
        const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
                'This device and the printer must be on the same network. Give the printer a fixed IP (router reservation). '
                'To see its IP: hold Feed while switching the printer on - it prints a status sheet. '
                'Arabic names: choose ESC/POS mode Image below.',
                style: TextStyle(color: Brand.muted, fontSize: 12))),
      ]);

  @override
  Widget build(BuildContext context) {
    final blocked = direct ? <dynamic>{} : {c['store_location_id'], c['transit_location_id']};
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Row(children: [CompanyLogo(height: 26), SizedBox(width: 8), Flexible(child: Text('Settings', overflow: TextOverflow.ellipsis))]),
          bottom: TabBar(labelPadding: const EdgeInsets.symmetric(horizontal: 4), tabs: [fitTab('Odoo & workflow'), fitTab('Printers')]),
          actions: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Center(
                child: FilledButton.icon(
                  onPressed: _save,
                  icon: const Icon(Icons.save_outlined, size: 18),
                  label: const Text('Save', maxLines: 1),
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12), minimumSize: const Size(0, 36), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                ),
              ),
            ),
          ],
        ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(children: [
                ListView(padding: const EdgeInsets.all(16), children: [
                  _dd<String>('This device is', str(c['mode']), const [('store', 'Central store (all screens)'), ('outlet', 'Outlet / shop (request + receive)')],
                      widget.app.lockedOutlet != null ? null : (v) => setState(() => c['mode'] = v)),
                  if (widget.app.lockedOutlet != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('🔒 Shop from your Odoo user (Default Warehouse): ${chosen[widget.app.lockedOutlet] ?? ''}. '
                          'To change it: Odoo -> Settings -> Users -> Default Warehouse.',
                          style: const TextStyle(fontSize: 12, color: Brand.muted)),
                    )
                  else if (!widget.app.userWarehouseSet)
                    const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text('Set this user\'s Default Warehouse in Odoo (Settings -> Users -> Inventory) - '
                          'then the device is locked to that shop.',
                          style: TextStyle(fontSize: 12, color: Color(0xFFB35A00))),
                    ),
                  const SizedBox(height: 12),
                  Panel(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      const Text('Company settings (everything below, except "This shop") are the same on every PC, phone and '
                          'browser. They are kept in Odoo and loaded at sign-in.', style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text(widget.app.sharedInfo, style: const TextStyle(color: Brand.muted)),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: () => _save(share: true),
                          icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                          label: const Text('Save for all devices (Odoo administrator)'),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  _dd<String>('How goods reach the shops', direct ? 'direct' : 'store', const [
                    ('direct', 'Production -> shop (each shop\'s own request type; the shop validates)'),
                    ('store', 'Central store -> transit -> shop (store stock is tracked)'),
                  ], (v) => setState(() {
                        c['flow'] = v;
                        if (v == 'direct') {
                          for (final id in chosen.keys) {
                            otype[id] ??= _guessType(id);
                          }
                        }
                      })),
                  if (!direct) ...[
                  const SizedBox(height: 12),
                  _dd<int>('Operation type (internal)', c['picking_type_id'] as int?,
                      [for (final p in ptypes) if (p['code'] == 'internal') (p['id'] as int, str(p['display_name']))], (v) {
                    setState(() {
                      c['picking_type_id'] = v;
                      final p = ptypes.firstWhere((e) => e['id'] == v);
                      c['store_location_id'] ??= m2oId(p['default_location_src_id']);
                    });
                  }),
                  const SizedBox(height: 12),
                  _dd<int>('Central store location', c['store_location_id'] as int?, _locItems(['internal']),
                      (v) => setState(() => c['store_location_id'] = v)),
                  const SizedBox(height: 12),
                  _dd<int>('Transit location (vehicle)', c['transit_location_id'] as int?, _locItems(['transit']),
                      (v) => setState(() => c['transit_location_id'] = v)),
                  if (_locItems(['transit']).isEmpty)
                    const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text("No Transit-type location in Odoo. Create one: Inventory > Configuration > Locations > New, "
                            "e.g. 'Vehicle Transit', Location Type = Transit Location.", style: TextStyle(color: Brand.red))),
                  ],
                  const SizedBox(height: 16),
                  const Text('Outlets - tick each shop. Tap the name to rename how it prints.',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  const Text('Use the same names as on the other PCs / phones (the name is part of the request).',
                      style: TextStyle(color: Brand.muted, fontSize: 12)),
                  for (final l in locs)
                    if (l['usage'] == 'internal')
                      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      CheckboxListTile(
                        dense: true,
                        enabled: !blocked.contains(l['id']),
                        value: chosen.containsKey(l['id']) && !blocked.contains(l['id']),
                        onChanged: (v) => setState(() {
                          final id = l['id'] as int;
                          if (v == true) {
                            chosen[id] = _friendly(l);
                            otype[id] ??= _guessType(id);
                          } else {
                            chosen.remove(id);
                          }
                        }),
                        title: InkWell(
                          onTap: !chosen.containsKey(l['id'])
                              ? null
                              : () async {
                                  final t = TextEditingController(text: chosen[l['id']]);
                                  final n = await showDialog<String>(
                                      context: context,
                                      builder: (d) => AlertDialog(
                                            title: const Text('Name on prints'),
                                            content: TextField(controller: t, autofocus: true),
                                            actions: [FilledButton(onPressed: () => Navigator.pop(d, t.text.trim()), child: const Text('OK'))],
                                          ));
                                  if (n != null && n.isNotEmpty) setState(() => chosen[l['id'] as int] = n);
                                },
                          child: Text(chosen[l['id']] ?? _friendly(l)),
                        ),
                        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(str(l['complete_name']) +
                              (direct ? '' : l['id'] == c['store_location_id'] ? '   (central store)' : l['id'] == c['transit_location_id'] ? '   (transit)' : '')),
                        ]),
                      ),
                          if (direct && chosen.containsKey(l['id']))
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 56, 0),
                              child: ptypes.isEmpty
                                  ? const Text('No operation types found in Odoo for this user - it needs Inventory rights in this company. '
                                      'Or set the shops once on the main store PC and press "Save for all devices".',
                                      style: TextStyle(color: Brand.red, fontSize: 12.5))
                                  : DropdownButton<int>(
                              isExpanded: true,
                              hint: const Text('Choose this shop\'s request operation type', style: TextStyle(color: Brand.red)),
                              value: ptypes.any((p) => p['id'] == otype[l['id']]) ? otype[l['id']] : null,
                              items: [
                                for (final p in ptypes)
                                  DropdownMenuItem(value: p['id'] as int, child: Text(str(p['display_name']), overflow: TextOverflow.ellipsis)),
                              ],
                              onChanged: (v) => setState(() => otype[l['id'] as int] = v),
                            )),
                          if (direct && chosen.containsKey(l['id']) && _typeProblem(l['id'] as int) != null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 2, 56, 4),
                              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                const Icon(Icons.warning_amber_rounded, color: Brand.red, size: 18),
                                const SizedBox(width: 4),
                                Expanded(child: Text(_typeProblem(l['id'] as int)!, style: const TextStyle(color: Brand.red, fontSize: 12.5))),
                              ]),
                            ),
                      ]),
                  const SizedBox(height: 16),
                  const Text('Expired report (scrap)', style: TextStyle(fontWeight: FontWeight.w600)),
                  const Text('Expired products are moved to the scrap location by the other app; the Expired page reports those moves.',
                      style: TextStyle(color: Brand.muted, fontSize: 12)),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text('Scrap location(s): ${scrapIds.isEmpty ? 'not set' : scrapLocs.where((l) => scrapIds.contains(l['id'])).map((l) => str(l['complete_name'])).join(', ')}',
                        style: TextStyle(color: scrapIds.isEmpty ? Brand.red : null)),
                    children: [
                      if (scrapLocs.isEmpty)
                        const Text('No "Inventory loss" locations found in Odoo (e.g. Virtual Locations/Scrap).', style: TextStyle(color: Brand.red)),
                      for (final l in scrapLocs)
                        CheckboxListTile(
                            dense: true,
                            value: scrapIds.contains(l['id']),
                            title: Text(str(l['complete_name'])),
                            onChanged: (v) => setState(() => v == true ? scrapIds.add(l['id'] as int) : scrapIds.remove(l['id'] as int))),
                    ],
                  ),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text('Also include (vans, central store, production): '
                        '${scrapSrc.isEmpty ? 'none' : scrapSrc.values.join(', ')}  - the outlets above are always included'),
                    children: [
                      for (final l in locs)
                        if (!chosen.containsKey(l['id']))
                          CheckboxListTile(
                              dense: true,
                              value: scrapSrc.containsKey(l['id']),
                              title: Text(_friendly(l)),
                              subtitle: Text(str(l['complete_name'])),
                              onChanged: (v) => setState(() => v == true ? scrapSrc[l['id'] as int] = _friendly(l) : scrapSrc.remove(l['id']))),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (c['mode'] == 'outlet') ...[
                    _dd<int>("This shop (outlet mode)", c['outlet_location_id'] as int?,
                        [for (final e in chosen.entries) (e.key, e.value)],
                        widget.app.lockedOutlet != null ? null : (v) => setState(() => c['outlet_location_id'] = v)),
                    const SizedBox(height: 12),
                  ],
                  _dd<String>('Department from category', str(c['department_level']), const [
                    ('top', 'Top-level category (Bakery / Cakes → Bakery)'),
                    ('last', 'Last level (→ Cakes)'),
                    ('full', 'Full path (→ Bakery / Cakes)'),
                  ], (v) => setState(() => c['department_level'] = v)),
                  const SizedBox(height: 12),
                  TextField(controller: flabel, decoration: const InputDecoration(labelText: 'Only products with tick (label)')),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                        child: TextField(
                            controller: ffield,
                            decoration: const InputDecoration(labelText: 'Field technical name', hintText: 'auto-detect from label'))),
                    const SizedBox(width: 8),
                    OutlinedButton(
                        onPressed: () async {
                          final s = widget.app.service!;
                          final old = (s.cfg['product_filter_label'], s.cfg['product_filter_field']);
                          s.cfg['product_filter_label'] = flabel.text.trim();
                          s.cfg['product_filter_field'] = '';
                          s.resetFilterField();
                          final name = await run(context, () => s.productFilterField(), title: 'Detect field');
                          s.cfg['product_filter_label'] = old.$1;
                          s.cfg['product_filter_field'] = old.$2;
                          s.resetFilterField();
                          if (name != null) {
                            ffield.text = name;
                            if (context.mounted) toast(context, 'Field found: ${name.isEmpty ? '(no filter)' : name}');
                          }
                        },
                        child: const Text('Detect')),
                  ]),
                  const SizedBox(height: 12),
                  TextField(controller: company, decoration: const InputDecoration(labelText: 'Company name on prints')),
                  const SizedBox(height: 12),
                  TextField(controller: cutoff, decoration: const InputDecoration(labelText: 'Request cut-off time (HH:MM)')),
                  SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Allow urgent same-day requests'),
                      subtitle: const Text('Outlets may send an URGENT request for today; the store is alerted. Off: tomorrow or later only.'),
                      value: c['allow_urgent'] != false,
                      onChanged: (v) => setState(() => c['allow_urgent'] = v)),
                  const SizedBox(height: 12),
                  TextField(
                      controller: shortNames,
                      maxLines: 8,
                      minLines: 3,
                      decoration: const InputDecoration(
                          labelText: 'Short shop names (4 inch print columns)',
                          helperText: 'One per line: Shop name = code (max 5 letters), e.g. CB Quisais = CBq')),
                  const SizedBox(height: 12),
                  TextField(
                      controller: quiet,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                          labelText: 'Requests typed in Odoo: tell the store after (minutes)',
                          helperText: 'Counted from the shop\'s last change in Odoo. 0 = at once. Requests made in the app are sent with Send.')),
                  const SizedBox(height: 12),
                  _dd<int>('Vehicle runs per day', (c['vehicle_runs'] as num?)?.toInt() ?? 3, [for (var i = 1; i <= 9; i++) (i, '$i')],
                      (v) => setState(() => c['vehicle_runs'] = v)),
                  const SizedBox(height: 12),
                  Text('Text size: ${(((c['text_scale'] as num?) ?? 1) * 100).round()}%'),
                  Slider(
                      value: ((c['text_scale'] as num?) ?? 1).toDouble(),
                      min: 0.8,
                      max: 1.6,
                      divisions: 8,
                      onChanged: (v) => setState(() => c['text_scale'] = v)),
                ]),
                ListView(padding: const EdgeInsets.all(16), children: [
                  if (prn.isWeb)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text('Web app: every print opens the browser\'s print window. Choose the A4 or the 80mm thermal printer there '
                          '(the thermal printer must be installed in Windows). For direct / RAW 80mm printing use the Windows app.'),
                    ),
                  if (prn.isWindows) ...[
                    _dd<String>('A4 printer', str(pc['a4_printer']), [('', '(ask each time)'), for (final p in printers) (p, p)],
                        (v) => setState(() => pc['a4_printer'] = v ?? '')),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('A4: open the Windows print dialog'),
                      subtitle: const Text('Choose printer, one or two sided, copies, tray… each time. Off = straight to the A4 printer above.'),
                      value: pc['a4_dialog'] != false,
                      onChanged: (v) => setState(() => pc['a4_dialog'] = v),
                    ),
                    const SizedBox(height: 12),
                    _dd<String>('80mm thermal method', str(pc['thermal_method']) == 'bluetooth' ? 'windows' : str(pc['thermal_method']), const [
                      ('windows', 'Windows printer driver (graphics)'),
                      ('raw', 'ESC/POS RAW to Windows printer (USB, or Bluetooth on a COM port)'),
                      ('network', 'Network printer (IP) - ESC/POS, e.g. Epson TM-T20III'),
                    ], (v) => setState(() => pc['thermal_method'] = v)),
                    const SizedBox(height: 12),
                    if (str(pc['thermal_method']) == 'network')
                      _netFields()
                    else
                      _dd<String>('Thermal printer', str(pc['thermal_printer']), [('', ''), for (final p in printers) (p, p)],
                          (v) => setState(() => pc['thermal_printer'] = v ?? '')),
                    if (str(pc['thermal_method']) != 'raw' && str(pc['thermal_method']) != 'network')
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('80mm: open the Windows print dialog'),
                        subtitle: const Text('Off = straight to the thermal printer (faster for slips).'),
                        value: pc['thermal_dialog'] == true,
                        onChanged: (v) => setState(() => pc['thermal_dialog'] = v),
                      ),
                    const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text('Bluetooth printer on Windows: pair it, then add it in Windows as a printer on its outgoing COM port '
                            '(driver "Generic / Text Only") and choose RAW.', style: TextStyle(color: Brand.muted, fontSize: 12))),
                  ],
                  if (prn.isAndroid) ...[
                    _dd<String>('Thermal print method',
                        ['android_print', 'share_app', 'network'].contains(str(pc['thermal_method'])) ? str(pc['thermal_method']) : 'bluetooth', const [
                      ('bluetooth', 'Bluetooth direct (ESC/POS, fastest)'),
                      ('network', 'Network printer (IP) - ESC/POS, e.g. Epson TM-T20III'),
                      ('share_app', "Send to the printer's app (e.g. Bixolon mPrint)"),
                      ('android_print', "Phone's print service (printer's own Android plugin, e.g. Mopria)"),
                    ], (v) => setState(() => pc['thermal_method'] = v)),
                    if (str(pc['thermal_method']) == 'share_app')
                      const Padding(
                          padding: EdgeInsets.only(top: 6, bottom: 6),
                          child: Text(
                              'The slip is made as a PDF at the paper width below and handed to the app you choose (mPrint), which prints it. '
                              'Full-size text when Paper matches the printer.',
                              style: TextStyle(color: Brand.muted, fontSize: 12))),
                    if (str(pc['thermal_method']) == 'android_print')
                      const Padding(
                          padding: EdgeInsets.only(top: 6, bottom: 6),
                          child: Text(
                              'The slip is made at the paper width below and goes to Android\'s print screen: choose the printer there. '
                              'Install the printer maker\'s print service from Play Store (Bixolon: "BIXOLON Print Service").',
                              style: TextStyle(color: Brand.muted, fontSize: 12))),
                    if (str(pc['thermal_method']) == 'network') ...[const SizedBox(height: 12), _netFields()],
                    const SizedBox(height: 12),
                    if (str(pc['thermal_method']) != 'network')
                    _dd<String>('Bluetooth thermal printer', str(pc['bt_address']), [for (final (n, a) in bt) (a, '$n  ($a)')], (v) {
                      setState(() {
                        pc['bt_address'] = v ?? '';
                        pc['bt_name'] = bt.firstWhere((e) => e.$2 == v, orElse: () => ('', '')).$1;
                        pc['thermal_method'] = 'bluetooth';
                      });
                    }),
                    const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text('Pair the printer in Android Bluetooth settings first.', style: TextStyle(color: Brand.muted, fontSize: 12))),
                  ],
                  const SizedBox(height: 12),
                  _dd<String>('ESC/POS mode', str(pc['escpos_mode']), const [
                    ('text', 'Text (fast, English only)'),
                    ('image', 'Image (prints Arabic, slower over Bluetooth)'),
                  ], (v) => setState(() => pc['escpos_mode'] = v)),
                  const SizedBox(height: 12),
                  _dd<int>('Paper', (pc['paper_mm'] as num?)?.toInt() ?? 80, const [
                    (104, '4 inch / 112mm (69 chars / 832 dots) - e.g. Bixolon SPP-R410'),
                    (80, '80mm (48 chars / 576 dots)'),
                    (58, '58mm (32 chars / 384 dots)'),
                  ],
                      (v) => setState(() {
                            pc['paper_mm'] = v;
                            pc['chars_per_line'] = v == 58 ? 32 : (v == 104 ? 69 : 48);
                            pc['print_width_dots'] = v == 58 ? 384 : (v == 104 ? 832 : 576);
                          })),
                  SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: pc['cut_paper'] != false,
                      onChanged: (v) => setState(() => pc['cut_paper'] = v),
                      title: const Text('Auto-cut after each shop / department')),
                  _dd<int>('Characters per line (text mode)', (pc['chars_per_line'] as num?)?.toInt() ?? 48, const [
                    (32, '32 (58mm)'), (42, '42 (80mm, many printers)'), (48, '48 (80mm)'), (56, '56 (80mm, small font)'), (69, '69 (4 inch)'),
                  ], (v) => setState(() => pc['chars_per_line'] = v)),
                  const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text('Lines broken in two on the paper? Choose a smaller number. Test print shows the right one.',
                          style: TextStyle(color: Brand.muted, fontSize: 12))),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                      icon: const Icon(Icons.print),
                      onPressed: () => run(context,
                          () => prn.printThermal(printerTest(company.text, (pc['chars_per_line'] as num?)?.toInt() ?? 48), pc),
                          title: 'Test print'),
                      label: const Text('Test thermal print')),
                ]),
              ]),
      ),
    );
  }
}
