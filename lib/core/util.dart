// Small helpers shared by the whole app: Odoo values, dates, quantities.
import 'package:intl/intl.dart';

/// Odoo many2one value [id, "name"] or false -> id
int? m2oId(dynamic v) => (v is List && v.isNotEmpty) ? (v[0] as num).toInt() : null;

/// Odoo many2one value -> display name
String m2oName(dynamic v) => (v is List && v.length > 1) ? '${v[1]}' : '';

/// Odoo char/text field: false -> ''
String str(dynamic v) => (v == null || v == false) ? '' : '$v';

double numOf(dynamic v) => (v is num) ? v.toDouble() : 0.0;

/// Odoo UTC string 'YYYY-MM-DD HH:MM:SS' -> local DateTime
DateTime? utcToLocal(dynamic s) {
  final t = str(s);
  if (t.isEmpty) return null;
  return DateTime.tryParse('${t.replaceFirst(' ', 'T')}Z')?.toLocal();
}

String _two(int v) => v.toString().padLeft(2, '0');

/// local DateTime -> Odoo UTC string
String toOdoo(DateTime local) {
  final u = local.toUtc();
  return '${u.year}-${_two(u.month)}-${_two(u.day)} ${_two(u.hour)}:${_two(u.minute)}:${_two(u.second)}';
}

String nowUtc() => toOdoo(DateTime.now());

/// start / end of a local day as Odoo UTC string
String dayStartUtc(DateTime d) => toOdoo(DateTime(d.year, d.month, d.day));
String dayEndUtc(DateTime d) => toOdoo(DateTime(d.year, d.month, d.day, 23, 59, 59));

String fmtDt(dynamic s, {bool time = true}) {
  final d = utcToLocal(s);
  if (d == null) return '';
  return DateFormat(time ? 'dd-MM-yyyy HH:mm' : 'dd-MM-yyyy').format(d);
}

String fmtDate(DateTime d) => DateFormat('dd-MM-yyyy').format(d);

/// 10 -> "10", 2.5 -> "2.5", 0.125 -> "0.125"
String fmtQty(num? q) {
  final v = ((q ?? 0) * 1000).round() / 1000;
  if (v == v.roundToDouble()) return v.toInt().toString();
  var s = v.toStringAsFixed(3);
  while (s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  return s;
}

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Variant text of a product ("Black" for "Sponge 60x40 (Black)"), or ''.
String variantOf(Map p) {
  final dn = str(p['display_name']), n = str(p['name']);
  final i = dn.lastIndexOf('(');
  if (n.isEmpty || i < 0 || !dn.endsWith(')')) return '';
  if (!dn.substring(0, i).trim().endsWith(n)) return '';
  return dn.substring(i + 1, dn.length - 1).trim();
}

/// Product name with its variant: "Sponge 60x40 - Black".
String pname(Map p) {
  final v = variantOf(p);
  return v.isEmpty ? str(p['name']) : '${str(p['name'])} - $v';
}


/// A typed quantity: "0,5" and "0.5" both work; empty, 0 or minus -> null.
double? parseQty(String v) {
  final q = double.tryParse(v.trim().replaceAll(',', '.'));
  return q == null || q <= 0 ? null : q;
}


/// Short shop codes for narrow print columns, from Settings ("CB Quisais = CBq", one per line).
const defaultShopShortNames = 'CB Quisais = CBq\nCB Sharjah = Cbs\nManazir Store = Mnsr\nNoud Store = Noud\nTown Store = Town\nYahar Store = Yahr\nDHAX = DHA';
String Function()? shopShortSource;
Map<String, String> shopShortNameMap() {
  final out = <String, String>{};
  for (final line in (shopShortSource?.call() ?? defaultShopShortNames).split(RegExp(r'[\n;]'))) {
    final i = line.indexOf('=');
    if (i <= 0) continue;
    final k = line.substring(0, i).trim().toLowerCase(), v = line.substring(i + 1).trim();
    if (k.isNotEmpty && v.isNotEmpty) out[k] = v.length > 5 ? v.substring(0, 5) : v;
  }
  return out;
}
