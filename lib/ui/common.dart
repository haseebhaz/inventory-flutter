// Shared widgets: error handling, quantity pop-up, product search, print chooser, tables.
import 'dart:async';
import 'dart:ui' show FontFeature;
import '../platform/platform.dart' as plat;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:printing/printing.dart';

import '../core/services.dart';
import '../core/util.dart';
import '../print/printer.dart' as prn;
import '../print/render.dart';
import '../print/reports.dart';
import 'theme.dart';

bool isWide(BuildContext c) => MediaQuery.sizeOf(c).width >= 900;

/// Runs an action with a progress indicator; shows any error in a dialog. Returns null on error.
/// Each call removes only its OWN spinner (never another dialog such as the new-request pop-up).
Future<T?> run<T>(BuildContext context, Future<T> Function() fn, {String? title}) async {
  final nav = Navigator.of(context, rootNavigator: true);
  Route<void>? spinner;
  final timer = Timer(const Duration(milliseconds: 350), () {
    if (!context.mounted) return;
    spinner = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(canPop: false, child: Center(child: CircularProgressIndicator())));
    nav.push(spinner!);
  });
  void close() {
    timer.cancel();
    final r = spinner;
    spinner = null;
    if (r != null && r.isActive) nav.removeRoute(r);
  }

  try {
    final r = await fn();
    close();
    return r;
  } catch (e) {
    close();
    if (context.mounted) await message(context, title ?? 'Problem', '$e');
    return null;
  }
}

Future<void> message(BuildContext context, String title, String text) => showDialog(
    context: context,
    builder: (c) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: SelectableText(text)),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ));

Future<bool> confirm(BuildContext context, String title, String text, {String yes = 'Yes', String no = 'No'}) async =>
    await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: Text(title),
              content: SingleChildScrollView(child: Text(text)),
              actions: [
                OutlinedButton(onPressed: () => Navigator.pop(c, false), child: Text(no)),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
              ],
            )) ??
    false;

/// Two choices + Cancel -> 0, 1 or null
Future<int?> choose(BuildContext context, String title, String text, String first, String second) =>
    showDialog<int>(
        context: context,
        builder: (c) => AlertDialog(
              title: Text(title),
              content: SingleChildScrollView(child: Text(text)),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                OutlinedButton(onPressed: () => Navigator.pop(c, 1), child: Text(second)),
                FilledButton(onPressed: () => Navigator.pop(c, 0), child: Text(first)),
              ],
            ));

void toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));

// ------------------------------------------------------------------ chips / status
Widget statusChip(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(12)),
      child: Text(text, style: const TextStyle(fontSize: 12, color: Colors.black87, fontWeight: FontWeight.w600)),
    );

Color chainColor(String state) {
  switch (state) {
    case stDraft:
    case stSent:
      return Brand.newBlue;
    case 'Closed short':
      return Brand.yellow;
    case 'Delivered':
      return Brand.green;
    case 'Partly delivered':
      return Brand.orange;
    case 'Cancelled':
      return Brand.grey;
  }
  return const Color(0xFFE8EEF8);
}

// ------------------------------------------------------------------ simple table
class TCol {
  final String label;
  final int flex;
  final bool right;
  const TCol(this.label, {this.flex = 1, this.right = false});
}

/// Light table: header + rows; rows can be tapped and coloured.
class SimpleTable extends StatelessWidget {
  final List<TCol> cols;
  final List<List<String>> rows;
  final List<Color?>? colors;
  final void Function(int)? onTap;
  final void Function(int)? onLongPress;
  final int? selected;
  final bool shrink;
  const SimpleTable(this.cols, this.rows,
      {super.key, this.colors, this.onTap, this.onLongPress, this.selected, this.shrink = false});

  Widget _cells(List<String> v, {bool head = false}) => Row(children: [
        for (var i = 0; i < cols.length; i++)
          Expanded(
              flex: cols[i].flex,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Text(i < v.length ? v[i] : '',
                    textAlign: cols[i].right ? TextAlign.right : TextAlign.left,
                    style: head
                        ? const TextStyle(fontWeight: FontWeight.w600, color: Brand.muted, fontSize: 12.5)
                        : const TextStyle(color: Colors.black87)),
              )),
      ]);

  @override
  Widget build(BuildContext context) {
    final list = ListView.separated(
      shrinkWrap: shrink,
      physics: shrink ? const NeverScrollableScrollPhysics() : null,
      itemCount: rows.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (c, i) => Material(
        color: i == selected ? const Color(0xFFE3EEFF) : (colors != null && i < colors!.length ? colors![i] : null) ?? Colors.white,
        child: InkWell(
            onTap: onTap == null ? null : () => onTap!(i),
            onLongPress: onLongPress == null ? null : () => onLongPress!(i),
            child: _cells(rows[i])),
      ),
    );
    return Container(
      decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Brand.border), borderRadius: BorderRadius.circular(6)),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: shrink ? MainAxisSize.min : MainAxisSize.max, children: [
        Container(color: const Color(0xFFF3F5F9), child: _cells([for (final c in cols) c.label], head: true)),
        const Divider(height: 1),
        if (rows.isEmpty)
          const Padding(padding: EdgeInsets.all(16), child: Text('Nothing to show', style: TextStyle(color: Brand.muted)))
        else if (shrink)
          list
        else
          Expanded(child: list),
      ]),
    );
  }
}

// ------------------------------------------------------------------ quantity pop-up
class QtyResult {
  final double qty;
  final bool fav;
  QtyResult(this.qty, this.fav);
}

/// Product, code, category, UoM and qty; optional favourite tick.
Future<QtyResult?> askQty(BuildContext context, Map<String, dynamic> p,
    {double start = 1, int decimals = 3, bool? isFav, String title = 'Quantity', String note = ''}) {
  final ctrl = TextEditingController(text: fmtQty(start));
  ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
  var fav = isFav ?? false;
  final cat = m2oName(p['categ_id']).split('/').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  return showDialog<QtyResult>(
      context: context,
      builder: (c) => StatefulBuilder(
          builder: (c, setS) {
            void ok() {
              final q = double.tryParse(ctrl.text.replaceAll(',', '.'));
              if (q == null || q < 0) return;
              Navigator.pop(c, QtyResult(q, fav));
            }

            return AlertDialog(
              title: Text(title),
              content: SizedBox(
                width: 380,
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(pname(p), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text([if (cat.isNotEmpty) cat.last].where((e) => e.isNotEmpty).join(' · '),
                      style: const TextStyle(color: Brand.muted)),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: ctrl,
                        autofocus: true,
                        style: const TextStyle(fontSize: 20),
                        keyboardType: TextInputType.numberWithOptions(decimal: decimals > 0),
                        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                        decoration: const InputDecoration(labelText: 'Quantity'),
                        onSubmitted: (_) => ok(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(m2oName(p['uom_id']), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  ]),
                  const SizedBox(height: 6),
                  Text(note.isNotEmpty ? note : '0 = remove from this list', style: const TextStyle(color: Brand.muted, fontSize: 12)),
                  if (isFav != null)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: fav,
                      onChanged: (v) => setS(() => fav = v ?? false),
                      title: const Text('★ Favourite (fast-moving item)'),
                    ),
                ]),
              ),
              actions: [
                OutlinedButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                FilledButton(onPressed: ok, child: const Text('OK')),
              ],
            );
          }));
}

// ------------------------------------------------------------------ product search
/// Search shop products as you type; returns the chosen product.
Future<Map<String, dynamic>?> pickProduct(BuildContext context, Service s, {String text = ''}) =>
    showDialog<Map<String, dynamic>>(context: context, builder: (c) => _ProductPicker(s, text));

class _ProductPicker extends StatefulWidget {
  final Service s;
  final String text;
  const _ProductPicker(this.s, this.text);
  @override
  State<_ProductPicker> createState() => _ProductPickerState();
}

class _ProductPickerState extends State<_ProductPicker> {
  late final ctrl = TextEditingController(text: widget.text);
  List<Map<String, dynamic>> items = [];
  int sel = 0;

  @override
  void initState() {
    super.initState();
    _filter();
  }

  Future<void> _filter() async {
    final r = await widget.s.filterProducts(ctrl.text);
    if (mounted) setState(() {
      items = r;
      sel = 0;
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Find product'),
        content: SizedBox(
          width: 620,
          height: 460,
          child: Column(children: [
            Row(children: [
              Expanded(
                child: TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: const InputDecoration(hintText: 'Start typing a name, item code or barcode', prefixIcon: Icon(Icons.search)),
                  onChanged: (_) => _filter(),
                  onSubmitted: (_) {
                    if (items.isNotEmpty) Navigator.pop(context, items[sel]);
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
              child: SimpleTable(const [TCol('Product', flex: 6), TCol('UoM', flex: 2)],
                  [for (final p in items) [pname(p), m2oName(p['uom_id'])]],
                  selected: sel, onTap: (i) => Navigator.pop(context, items[i])),
            ),
          ]),
        ),
        actions: [OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
      );
}

// ------------------------------------------------------------------ camera scan (Android)
Future<String?> scanWithCamera(BuildContext context) => Navigator.push<String>(
    context,
    MaterialPageRoute(
        builder: (c) => Scaffold(
              appBar: AppBar(title: const Text('Scan barcode')),
              body: MobileScanner(onDetect: (cap) {
                final v = cap.barcodes.isNotEmpty ? cap.barcodes.first.rawValue : null;
                if (v != null && v.isNotEmpty && Navigator.canPop(c)) Navigator.pop(c, v);
              }),
            )));

// ------------------------------------------------------------------ printing
/// Print chooser: 80mm thermal / A4 / PDF / preview / share text.
Future<void> printDialog(BuildContext context, Report Function(String fmt) build, Map<String, dynamic> pc) =>
    showModalBottomSheet(
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(
              child: Wrap(children: [
                ListTile(
                    leading: const Icon(Icons.visibility),
                    title: const Text('View (how it will print)'),
                    onTap: () {
                      Navigator.pop(c);
                      viewReport(context, build);
                    }),
                ListTile(
                    leading: const Icon(Icons.receipt_long),
                    title: const Text('Print 80mm thermal'),
                    subtitle: Text(prn.isAndroid ? 'Bluetooth ${pc['bt_name'] ?? ''}' : '${pc['thermal_printer'] ?? ''}'),
                    onTap: () async {
                      Navigator.pop(c);
                      await run(context, () => prn.printThermal(build(((pc['chars_per_line'] as num?)?.toInt() ?? 48) >= 64 ? 'thermal_wide' : 'thermal'), pc), title: 'Print');
                    }),
                ListTile(
                    leading: const Icon(Icons.print),
                    title: const Text('Print A4'),
                    subtitle: Text(prn.isWindows && '${pc['a4_printer'] ?? ''}'.isNotEmpty ? '${pc['a4_printer']}' : 'choose printer'),
                    onTap: () async {
                      Navigator.pop(c);
                      await run(context, () => prn.printA4(build('a4'), pc), title: 'Print');
                    }),
                ListTile(
                    leading: const Icon(Icons.picture_as_pdf),
                    title: const Text('Save / share PDF (A4)'),
                    onTap: () async {
                      Navigator.pop(c);
                      await run(context, () => prn.savePdf(build('a4'), a4: true), title: 'PDF');
                    }),
                ListTile(
                    leading: const Icon(Icons.picture_as_pdf_outlined),
                    title: const Text('Save / share PDF (80mm)'),
                    onTap: () async {
                      Navigator.pop(c);
                      await run(context, () => prn.savePdf(build('thermal'), a4: false, pc: pc), title: 'PDF');
                    }),
                ListTile(
                    leading: const Icon(Icons.copy),
                    title: const Text('Copy as text (WhatsApp…)'),
                    onTap: () async {
                      Navigator.pop(c);
                      await Clipboard.setData(ClipboardData(text: plainText(build('thermal'))));
                      if (context.mounted) toast(context, 'Copied - paste it in WhatsApp or e-mail');
                    }),
              ]),
            ));

/// See a report exactly as it prints (A4), with Print / Share in the viewer.
Future<void> viewReport(BuildContext context, Report Function(String fmt) build) => Navigator.push(
    context,
    MaterialPageRoute(
        builder: (_) => Scaffold(
            appBar: AppBar(title: Text(build('a4').title)),
            body: PdfPreview(build: (_) => pdfA4(build('a4')), canChangePageFormat: false, canDebug: false))));

/// "Done" message with direct Print 80mm / Print A4 / more options.
Future<void> doneDialog(BuildContext context, String title, String text, Report Function(String) build,
        Map<String, dynamic> pc) =>
    showDialog(
        context: context,
        builder: (c) => AlertDialog(
              title: Text(title),
              content: Text(text),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
                OutlinedButton(onPressed: () => viewReport(context, build), child: const Text('View')),
                OutlinedButton(
                    onPressed: () {
                      Navigator.pop(c);
                      printDialog(context, build, pc);
                    },
                    child: const Text('More…')),
                OutlinedButton(
                    onPressed: () => run(context, () => prn.printA4(build('a4'), pc), title: 'Print'),
                    child: const Text('🖨 A4')),
                FilledButton(
                    onPressed: () => run(context,
                        () => prn.printThermal(build(((pc['chars_per_line'] as num?)?.toInt() ?? 48) >= 64 ? 'thermal_wide' : 'thermal'), pc),
                        title: 'Print'),
                    child: const Text('🖨 80mm')),
              ],
            ));

// ------------------------------------------------------------------ date + shops
class DateField extends StatelessWidget {
  final String label;
  final DateTime value;
  final ValueChanged<DateTime> onChanged;
  final DateTime? first;
  const DateField(this.label, this.value, this.onChanged, {super.key, this.first});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () async {
          final d = await showDatePicker(
              context: context,
              initialDate: value,
              firstDate: first ?? DateTime(2024),
              lastDate: DateTime.now().add(const Duration(days: 365)));
          if (d != null) onChanged(d);
        },
        child: InputDecorator(
          decoration: InputDecoration(labelText: label, suffixIcon: const Icon(Icons.calendar_today, size: 18)),
          child: Text(fmtDate(value)),
        ),
      );
}

/// Shop filter chips (outlet mode: locked to own shop).
class ShopChips extends StatelessWidget {
  final List<Map<String, dynamic>> outlets;
  final Set<int> selected;
  final ValueChanged<Set<int>> onChanged;
  final int? locked;
  const ShopChips(this.outlets, this.selected, this.onChanged, {super.key, this.locked});
  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 4, children: [
        for (final o in outlets)
          if (locked == null || o['location_id'] == locked)
            FilterChip(
              label: Text('${o['name']}'),
              selected: selected.contains(o['location_id']),
              onSelected: locked != null
                  ? null
                  : (v) {
                      final s = {...selected};
                      v ? s.add(o['location_id'] as int) : s.remove(o['location_id']);
                      onChanged(s);
                    },
            ),
      ]);
}

class Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const Panel({super.key, required this.child, this.padding = const EdgeInsets.all(12)});
  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: padding, child: child));
}


/// Carawan company logo (assets/logo.png), shown on every screen.
class CompanyLogo extends StatelessWidget {
  final double height;
  const CompanyLogo({this.height = 32, super.key});
  @override
  Widget build(BuildContext context) =>
      Image.asset('assets/logo.png', height: height, fit: BoxFit.contain, filterQuality: FilterQuality.medium, semanticLabel: 'Carawan');
}


/// Tab label that shrinks instead of being cut off (phones, large system font).
Widget fitTab(String text) => Tab(child: FittedBox(fit: BoxFit.scaleDown, child: Text(text, maxLines: 1)));


/// Filters / buttons on top and a big area below (table or preview). On phones the whole page
/// scrolls and the big area gets most of the screen height, so nothing is cut off.
Widget topAndBody(BuildContext context, List<Widget> top, Widget body) {
  if (isWide(context)) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...top, Expanded(child: body)]);
  }
  final h = MediaQuery.sizeOf(context).height;
  return SingleChildScrollView(
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ...top,
      SizedBox(height: h * 0.75, child: body),
    ]),
  );
}

// ----------------------------------------------------------------- phone building blocks
/// equal-width digits: quantities line up in columns
const tabular = [FontFeature.tabularFigures()];

/// Second line under a name on phones (12.5 px, readable grey).
const subStyle = TextStyle(fontSize: 12.5, color: Brand.muted);

/// Continuous camera scanning: stays open, every barcode calls [onCode] (same code again after 1.5 s),
/// with a click and a short vibration. Returns when the user closes it.
Future<void> scanContinuous(BuildContext context, Future<String?> Function(String code) onCode) async {
  String? last;
  var lastAt = DateTime(2000);
  final log = ValueNotifier<List<String>>([]);
  var busy = false;
  await Navigator.push(
      context,
      MaterialPageRoute(
          builder: (c) => Scaffold(
                appBar: AppBar(title: const Text('Scan - camera stays open')),
                body: Column(children: [
                  Expanded(
                    child: MobileScanner(onDetect: (cap) async {
                      final v = cap.barcodes.isNotEmpty ? cap.barcodes.first.rawValue : null;
                      if (v == null || v.isEmpty || busy) return;
                      final now = DateTime.now();
                      if (v == last && now.difference(lastAt).inMilliseconds < 1500) return;
                      last = v;
                      lastAt = now;
                      busy = true;
                      try {
                        final msg = await onCode(v);
                        HapticFeedback.mediumImpact();
                        SystemSound.play(SystemSoundType.click);
                        log.value = ['${msg ?? v}', ...log.value].take(4).toList();
                      } finally {
                        busy = false;
                      }
                    }),
                  ),
                  ValueListenableBuilder<List<String>>(
                    valueListenable: log,
                    builder: (_, l, __) => Container(
                      width: double.infinity,
                      color: Colors.white,
                      padding: const EdgeInsets.all(12),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        if (l.isEmpty) const Text('Point the camera at a barcode. Each scan adds the Qty.', style: subStyle),
                        for (final x in l) Text(x, style: const TextStyle(fontSize: 14)),
                        const SizedBox(height: 8),
                        SizedBox(width: double.infinity, child: FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))),
                      ]),
                    ),
                  ),
                ]),
              )));
}
/// Small rounded chip; [selected] = blue tint. Used for filters and toolbars on phones.
class PillChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback? onTap;
  final bool dropdown;
  const PillChip(this.label, {super.key, this.icon, this.selected = false, this.onTap, this.dropdown = false});
  @override
  Widget build(BuildContext context) => Material(
        color: selected ? Brand.blueTint : Colors.white,
        shape: StadiumBorder(side: BorderSide(color: selected ? Brand.blue : Brand.border)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 16, color: selected ? Brand.blueDark : Brand.text), const SizedBox(width: 5)],
              Text(label,
                  style: TextStyle(fontSize: 13, color: selected ? Brand.blueDark : Brand.text, fontWeight: selected ? FontWeight.w600 : FontWeight.normal)),
              if (dropdown) Icon(Icons.arrow_drop_down, size: 18, color: selected ? Brand.blueDark : Brand.muted),
            ]),
          ),
        ),
      );
}

/// Chip that opens the date picker.
class DateChip extends StatelessWidget {
  final DateTime value;
  final ValueChanged<DateTime> onChanged;
  final String prefix;
  const DateChip(this.value, this.onChanged, {super.key, this.prefix = ''});
  @override
  Widget build(BuildContext context) => PillChip('$prefix${fmtDate(value)}', icon: Icons.calendar_today, onTap: () async {
        final d = await showDatePicker(
            context: context, initialDate: value, firstDate: DateTime(2024), lastDate: DateTime.now().add(const Duration(days: 365)));
        if (d != null) onChanged(d);
      });
}

/// − qty + ; tapping the number types a quantity.
class QtyStepper extends StatelessWidget {
  final double qty;
  final VoidCallback onMinus, onPlus, onTapQty;
  const QtyStepper(this.qty, {super.key, required this.onMinus, required this.onPlus, required this.onTapQty});
  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Brand.blue), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          InkWell(onTap: onMinus, child: const Padding(padding: EdgeInsets.all(11), child: Icon(Icons.remove, size: 20, color: Brand.blueDark))),
          InkWell(
              onTap: onTapQty,
              child: Container(
                  constraints: const BoxConstraints(minWidth: 38, minHeight: 42),
                  alignment: Alignment.center,
                  child: Text(fmtQty(qty), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Brand.text, fontFeatures: tabular)))),
          InkWell(onTap: onPlus, child: const Padding(padding: EdgeInsets.all(11), child: Icon(Icons.add, size: 20, color: Brand.blueDark))),
        ]),
      );
}

/// Round "+" add button.
Widget addButton(VoidCallback onTap) => Material(
      color: Brand.blueTint,
      shape: const CircleBorder(),
      child: InkWell(customBorder: const CircleBorder(), onTap: onTap, child: const Padding(padding: EdgeInsets.all(11), child: Icon(Icons.add, size: 22, color: Brand.blueDark))),
    );

/// Bottom action bar of a phone page (white, top border).
/// Kept above Android's own navigation buttons / gesture bar (SafeArea), also on full-screen pages.
Widget bottomBar(List<Widget> children) => Container(
      decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: Brand.border))),
      child: SafeArea(
        top: false,
        child: Padding(padding: const EdgeInsets.fromLTRB(10, 8, 10, 8), child: Row(children: children)),
      ),
    );


/// The shop's special message on a request, shown in yellow wherever the request is handled.
Widget noteBanner(String note, {String who = 'Note from the shop'}) => note.trim().isEmpty
    ? const SizedBox.shrink()
    : Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        decoration: BoxDecoration(color: const Color(0xFFFFF4D6), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFF0C24B))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.sticky_note_2_outlined, size: 18, color: Color(0xFF8A5A00)),
          const SizedBox(width: 8),
          Expanded(
              child: Text.rich(TextSpan(children: [
            TextSpan(text: '$who: ', style: const TextStyle(fontWeight: FontWeight.w600, color: Color(0xFF6B4500))),
            TextSpan(text: note.trim(), style: const TextStyle(color: Color(0xFF4A3000))),
          ]))),
        ]),
      );
