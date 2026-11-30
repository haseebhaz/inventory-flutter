// Shared app state: settings, signed-in Odoo client, service.
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/config.dart';
import '../core/odoo_client.dart';
import '../core/services.dart';
import '../core/util.dart';

class AppState extends ChangeNotifier {
  final Config cfg;
  OdooClient? client;
  Service? service;
  int pageIndex = 0;

  /// Set by the Request page: open a request there (used by My requests).
  void Function(Chain chain)? openInRequest;

  AppState(this.cfg);

  bool get signedIn => service != null;
  bool get isStore => cfg.isStore;
  int? get myOutlet => cfg['outlet_location_id'] as int?;

  /// Where the company settings came from, for the Settings screen.
  String sharedInfo = '';

  void setClient(OdooClient c) {
    client = c;
    service = Service(c, cfg);
    notifyListeners();
    syncShared();
  }

  /// Load the company settings kept in Odoo and use them on this device (device-only choices stay).
  Future<void> syncShared() async {
    final s = service;
    if (s == null) return;
    try {
      final j = await s.loadShared();
      if (j == null) {
        sharedInfo = 'Company settings are not saved in Odoo yet - this device uses its own.';
        notifyListeners();
        return;
      }
      final shared = Map<String, dynamic>.from(j['settings'] as Map);
      var changed = false;
      for (final k in sharedKeys) {
        if (!shared.containsKey(k)) continue;
        if (jsonEncode(cfg.data[k]) != jsonEncode(shared[k])) {
          cfg.data[k] = shared[k];
          changed = true;
        }
      }
      sharedInfo = 'Company settings from Odoo, saved by ${j['saved_by'] ?? '?'} on ${fmtDt(str(j['saved_at']))}.';
      if (changed) {
        await cfg.save();
        service = Service(client!, cfg);
      }
      notifyListeners();
    } catch (e) {
      sharedInfo = 'Could not read the company settings from Odoo ($e) - this device uses its own.';
      notifyListeners();
    }
  }

  /// Settings changed: new service (clears caches), rebuild screens.
  void refresh() {
    if (client != null) service = Service(client!, cfg);
    notifyListeners();
  }

  Future<void> signOut() async {
    await cfg.forgetPassword();
    await cfg.save();
    client?.close();
    client = null;
    service = null;
    pageIndex = 0;
    notifyListeners();
  }

  void go(int i) {
    pageIndex = i;
    notifyListeners();
  }

  /// Saved password -> client, or null + reason.
  Future<(OdooClient?, String?)> autoSignIn() async {
    final pw = await cfg.getPassword();
    if (pw.isEmpty) return (null, null);
    final c = OdooClient(cfg['url'] as String, cfg['db'] as String, cfg['login'] as String, pw,
        verifySsl: cfg['verify_ssl'] != false, timeout: const Duration(seconds: 20));
    try {
      await c.authenticate();
      return (c, null);
    } catch (e) {
      return (null, 'Automatic sign-in failed: $e');
    }
  }
}
