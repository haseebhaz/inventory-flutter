// JSON-RPC client for Odoo 18 Community (standard /jsonrpc endpoint).
// No server module needed: each user signs in with their own Odoo login / API key,
// so Odoo's access rights apply.
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

class OdooError implements Exception {
  final String message;
  OdooError(this.message);
  @override
  String toString() => message;
}

class OdooClient {
  final String url;
  final String db;
  final String login;
  final String password;
  final Duration timeout;
  int? uid;
  int _id = 0;
  late final http.Client _http;

  OdooClient(String url, this.db, this.login, this.password,
      {this.timeout = const Duration(seconds: 60), bool verifySsl = true})
      : url = url.trim().replaceAll(RegExp(r'/+$'), '') {
    if (verifySsl) {
      _http = http.Client();
    } else {
      final hc = HttpClient()..badCertificateCallback = (cert, host, port) => true;
      _http = IOClient(hc);
    }
  }

  Future<dynamic> _call(String service, String method, List args) async {
    final payload = jsonEncode({
      'jsonrpc': '2.0',
      'method': 'call',
      'params': {'service': service, 'method': method, 'args': args},
      'id': ++_id,
    });
    http.Response r;
    try {
      r = await _http
          .post(Uri.parse('$url/jsonrpc'), headers: {'Content-Type': 'application/json'}, body: payload)
          .timeout(timeout);
    } catch (e) {
      throw OdooError('Cannot reach Odoo at $url: $e');
    }
    if (r.statusCode != 200) throw OdooError('Odoo answered HTTP ${r.statusCode}');
    final data = jsonDecode(utf8.decode(r.bodyBytes));
    if (data is Map && data['error'] != null) {
      final err = data['error'];
      final msg = (err['data'] is Map ? err['data']['message'] : null) ?? err['message'];
      throw OdooError('$msg');
    }
    return data['result'];
  }

  Future<int> authenticate() async {
    final res = await _call('common', 'login', [db, login, password]);
    if (res == null || res == false) {
      throw OdooError('Sign-in failed: wrong database, user or password / API key.');
    }
    uid = (res as num).toInt();
    return uid!;
  }

  Future<dynamic> execute(String model, String method, List args, [Map<String, dynamic>? kw]) async {
    if (uid == null) await authenticate();
    return _call('object', 'execute_kw', [db, uid, password, model, method, args, kw ?? {}]);
  }

  Future<List<Map<String, dynamic>>> searchRead(String model, List domain, List<String> fields,
      {String? order, int? limit, Map<String, dynamic>? context}) async {
    final kw = <String, dynamic>{'fields': fields};
    if (order != null) kw['order'] = order;
    if (limit != null) kw['limit'] = limit;
    if (context != null) kw['context'] = context;
    final res = await execute(model, 'search_read', [domain], kw);
    return (res as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<List<Map<String, dynamic>>> read(String model, List<int> ids, List<String> fields) async {
    if (ids.isEmpty) return [];
    final res = await execute(model, 'read', [ids], {'fields': fields});
    return (res as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<int> create(String model, Map<String, dynamic> vals, {Map<String, dynamic>? context}) async {
    final res = await execute(model, 'create', [vals], context != null ? {'context': context} : null);
    if (res is List) return (res.first as num).toInt();
    return (res as num).toInt();
  }

  Future<void> write(String model, List<int> ids, Map<String, dynamic> vals) async {
    await execute(model, 'write', [ids, vals]);
  }

  Future<Map<String, dynamic>> serverVersion() async {
    final r = await _call('common', 'version', []);
    return Map<String, dynamic>.from(r as Map);
  }

  void close() => _http.close();
}
