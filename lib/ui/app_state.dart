// Shared app state: settings, signed-in Odoo client, service.
import 'package:flutter/foundation.dart';

import '../core/config.dart';
import '../core/odoo_client.dart';
import '../core/services.dart';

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

  void setClient(OdooClient c) {
    client = c;
    service = Service(c, cfg);
    notifyListeners();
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
