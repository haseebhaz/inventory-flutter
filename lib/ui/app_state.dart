// Shared app state: settings, signed-in Odoo client, service.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/config.dart';
import '../core/odoo_client.dart';
import '../core/services.dart';
import '../core/stock_service.dart';
import '../core/util.dart';
import 'notifier.dart';

class AppState extends ChangeNotifier {
  final Config cfg;
  OdooClient? client;
  Service? service;
  int pageIndex = 0;

  /// Set by the Request page: open a request there (used by My requests).
  void Function(Chain chain)? openInRequest;

  /// Set by the Issue page: open a request there (pop-up / bell).
  Future<void> Function(int pickingId)? openInIssue;
  /// Switch to a page of the menu by its title (set by the shell; used by the Dashboard).
  void Function(String title)? goTo;

  /// Bell + pop-ups.
  late final Notifier notifier = Notifier(() => service!, () => isStore, () => myOutlet);

  /// Bumped when the user's own settings arrive from Odoo: screens are rebuilt.
  int userVersion = 0;

  /// The user's own settings (any device): kept in Odoo, per user.
  static const userKeys = ['mode', 'outlet_location_id', 'text_scale'];
  Timer? _userSave;

  AppState(this.cfg) {
    Favourites.onChange = saveUserSoon;
  }

  /// Stock section (read-only): shown to users with Inventory rights in Odoo.
  StockService? stock;
  bool stockRights = false;

  bool get signedIn => service != null;
  bool get isStore => cfg.isStore;
  int? get myOutlet => cfg['outlet_location_id'] as int?;

  /// Where the company settings came from, for the Settings screen.
  String sharedInfo = '';

  /// The shop this Odoo user belongs to (Default Warehouse in Odoo); the device is then locked to it.
  int? lockedOutlet;
  /// false: the user has no Default Warehouse in Odoo - the device setting is used (with a note).
  bool userWarehouseSet = true;

  /// Apply the user's shop from Odoo: a shop user's device is always in outlet mode for that shop.
  Future<void> applyUserShop() async {
    final s = service;
    if (s == null) return;
    try {
      final (has, loc) = await s.userShop();
      userWarehouseSet = has;
      lockedOutlet = loc;
      if (loc != null && (cfg.data['mode'] != 'outlet' || cfg.data['outlet_location_id'] != loc)) {
        // remember how the device was set, to give it back if the user is no longer locked
        cfg.data['before_lock'] ??= {'mode': cfg.data['mode'], 'outlet_location_id': cfg.data['outlet_location_id']};
        cfg.data['mode'] = 'outlet';
        cfg.data['outlet_location_id'] = loc;
        await cfg.save();
        _newService();
      } else if (loc == null && cfg.data['before_lock'] is Map) {
        final b = Map<String, dynamic>.from(cfg.data['before_lock'] as Map);
        cfg.data['mode'] = b['mode'] ?? 'store';
        cfg.data['outlet_location_id'] = b['outlet_location_id'];
        cfg.data.remove('before_lock');
        await cfg.save();
        _newService();
      }
      notifyListeners();
    } catch (_) {}
  }

  void setClient(OdooClient c) {
    client = c;
    stock = StockService(c);
    stockRights = false;
    stock!.hasInventoryRights().then((ok) {
      if (identical(client, c) && ok != stockRights) {
        stockRights = ok;
        notifyListeners();
      }
    });
    _newService();
    notifyListeners();
    _afterSignIn();
  }

  Future<void> _afterSignIn() async {
    await syncShared();
    await syncUser();
    await applyUserShop();
    if (service != null) await notifier.start('${cfg['login']}@${cfg['db']}');
  }

  /// Apply the signed-in user's own settings and favourites from Odoo (first time: store this
  /// device's ones for the user).
  Future<void> syncUser() async {
    final s = service;
    if (s == null) return;
    try {
      final j = await s.loadUserSettings();
      if (j == null) {
        await saveUser();
        return;
      }
      final st = Map<String, dynamic>.from((j['settings'] as Map?) ?? {});
      var changed = false;
      for (final k in userKeys) {
        if (st.containsKey(k) && jsonEncode(cfg.data[k]) != jsonEncode(st[k])) {
          cfg.data[k] = st[k];
          changed = true;
        }
      }
      if (j['favourites'] is Map) {
        final onCh = Favourites.onChange;
        Favourites.onChange = null; // don't upload what was just downloaded
        await Favourites.replaceAll(Map<String, dynamic>.from(j['favourites'] as Map));
        Favourites.onChange = onCh;
      }
      if (changed) {
        await cfg.save();
        _newService();
      }
      userVersion++;
      notifyListeners();
    } catch (_) {
      // keep this device's settings
    }
  }

  /// Save this user's settings + favourites in Odoo (used on every device they sign in on).
  Future<void> saveUser() async {
    final s = service;
    if (s == null) return;
    try {
      await s.saveUserSettings({
        'settings': {for (final k in userKeys) k: cfg.data[k]},
        'favourites': await Favourites.all(),
        'saved_at': nowUtc(),
      });
    } catch (_) {}
  }

  void saveUserSoon() {
    _userSave?.cancel();
    _userSave = Timer(const Duration(seconds: 3), saveUser);
  }

  /// New service (clears caches); then ask Odoo which shops this user may see.
  void _newService() {
    final s = Service(client!, cfg);
    service = s;
    s.loadAccess().then((_) {
      if (identical(service, s)) notifyListeners();
    });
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
        _newService();
      }
      notifyListeners();
    } catch (e) {
      sharedInfo = 'Could not read the company settings from Odoo ($e) - this device uses its own.';
      notifyListeners();
    }
  }

  /// Settings changed: new service (clears caches), rebuild screens.
  void refresh() {
    if (client != null) _newService();
    notifyListeners();
  }

  Future<void> signOut() async {
    notifier.stop();
    await cfg.forgetPassword();
    await cfg.save();
    client?.close();
    client = null;
    service = null;
    stock = null;
    stockRights = false;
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
        verifySsl: cfg['verify_ssl'] != false); // normal 60 s for the whole day
    try {
      await c.authenticate().timeout(const Duration(seconds: 20)); // short wait only for this start-up check
      return (c, null);
    } catch (e) {
      return (null, 'Automatic sign-in failed: $e');
    }
  }
}
