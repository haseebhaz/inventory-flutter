// App settings (per device / Windows user) and the saved sign-in password.
// Settings: shared_preferences (JSON). Password / API key: flutter_secure_storage
// (Windows Credential Manager on PC, Android Keystore on phones) - never plain text.
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'util.dart';

const appName = 'Inventory';
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '1.0.0-dev');

/// Internal build number (GitHub run number): what the updater compares. Grows with every build.
const appBuild = int.fromEnvironment('APP_BUILD');
const buildDate = String.fromEnvironment('BUILD_DATE', defaultValue: 'not built (development)');
const developer = 'HASEEB KAKKODI';
const companyDefault = 'Al Carawan Bakery and Sweets LLC';

Map<String, dynamic> defaults() => {
      'url': 'https://',
      'db': '',
      'login': '',
      'verify_ssl': true,
      'remember_password': true,
      'mode': 'store', // store | outlet
      'outlet_location_id': null,
      'picking_type_id': null,
      'store_location_id': null,
      'transit_location_id': null,
      'outlets': <Map<String, dynamic>>[], // [{location_id, name}]
      'department_level': 'top', // top | full | last
      'product_filter_label': 'Shop Product',
      'product_filter_field': '',
      'company_name': '',
      'cutoff_time': '21:00',
      'allow_urgent': true, // outlets may send an URGENT request for today
      'vehicle_runs': 3,
      'text_scale': 1.0,
      'print': {
        'a4_printer': '',
        'a4_dialog': true, // Windows: open the print dialog for A4 (two-sided, copies, tray…)
        'thermal_dialog': false, // Windows driver 80mm: straight to the printer
        'thermal_printer': '', // Windows printer name
        'thermal_method': 'windows', // windows (driver) | raw (ESC/POS to Windows queue) | bluetooth (Android)
        'bt_address': '',
        'bt_name': '',
        'escpos_mode': 'text', // text | image (Arabic)
        'chars_per_line': 48,
        'paper_mm': 80,
        'print_width_dots': 576,
        'cut_paper': true,
      },
    };

class Config {
  static const _key = 'config_v1';
  static const _secure = FlutterSecureStorage();
  Map<String, dynamic> data;
  Config(this.data);

  static Future<Config> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    final d = defaults();
    if (raw != null) {
      try {
        _merge(d, Map<String, dynamic>.from(jsonDecode(raw) as Map));
      } catch (_) {}
    }
    // Web app: Odoo is reached through the same address the page came from (the server passes /jsonrpc on).
    if (kIsWeb) d['url'] = Uri.base.origin;
    return Config(d);
  }

  static void _merge(Map<String, dynamic> base, Map<String, dynamic> over) {
    over.forEach((k, v) {
      if (v is Map && base[k] is Map) {
        _merge(base[k] as Map<String, dynamic>, Map<String, dynamic>.from(v));
      } else {
        base[k] = v;
      }
    });
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(data));
  }

  dynamic operator [](String k) => data[k];
  void operator []=(String k, dynamic v) => data[k] = v;
  Map<String, dynamic> get print => data['print'] as Map<String, dynamic>;
  bool get isStore => data['mode'] != 'outlet';

  List<Map<String, dynamic>> get outlets =>
      ((data['outlets'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  String get _pwKey => 'pw|${data['url']}|${data['db']}|${data['login']}';

  Future<String> getPassword() async {
    if (data['remember_password'] != true || str(data['login']).isEmpty) return '';
    try {
      return await _secure.read(key: _pwKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Saves (stay signed in) or deletes the password. Returns true when it was saved.
  Future<bool> setPassword(String pw) async {
    try {
      if (pw.isNotEmpty && data['remember_password'] == true) {
        await _secure.write(key: _pwKey, value: pw);
        return true;
      }
      await _secure.delete(key: _pwKey);
    } catch (_) {}
    return false;
  }

  Future<void> forgetPassword() async {
    try {
      await _secure.delete(key: _pwKey);
    } catch (_) {}
  }
}

// ---------------------------------------------------------------- favourites
/// Per-shop favourite products in the user's order, with a default qty.
class Favourites {
  static const _key = 'favourites_v1';

  /// Called after every change (the app saves the user's settings in Odoo).
  static void Function()? onChange;

  /// Everything (all shops), for the user's settings file.
  static Future<Map<String, dynamic>> all() => _all();

  /// Replace everything with what came from the user's settings file.
  static Future<void> replaceAll(Map<String, dynamic> data) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(data));
  }

  static Future<Map<String, dynamic>> _all() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    if (raw == null) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  static Future<List<Map<String, dynamic>>> get(int? outletId) async {
    if (outletId == null) return [];
    final a = await _all();
    return ((a['$outletId'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  static Future<void> save(int outletId, List<Map<String, dynamic>> items) async {
    final a = await _all();
    a['$outletId'] = items;
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(a));
    onChange?.call();
  }

  static Future<bool> add(int outletId, Map<String, dynamic> product, [double qty = 0]) async {
    final items = await get(outletId);
    if (items.any((i) => i['product_id'] == product['id'])) return false;
    items.add({
      'product_id': product['id'],
      'name': pname(product),
      'code': str(product['default_code']),
      'uom': (product['uom_id'] is List) ? product['uom_id'][1] : '',
      'qty': qty,
    });
    await save(outletId, items);
    return true;
  }

  static Future<void> remove(int outletId, int productId) async {
    final items = await get(outletId);
    items.removeWhere((i) => i['product_id'] == productId);
    await save(outletId, items);
  }

  static Future<String> exportJson(int outletId) async =>
      const JsonEncoder.withIndent(' ').convert({'outlet_id': outletId, 'items': await get(outletId)});

  static Future<void> importJson(int outletId, String json) async {
    final d = jsonDecode(json);
    final items = (d is Map ? d['items'] : d) as List;
    await save(outletId, items.map((e) => Map<String, dynamic>.from(e as Map)).toList());
  }
}
