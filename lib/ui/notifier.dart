// Notifications: checks Odoo about every minute for events that concern this user, keeps a
// list for the bell, and queues ringing pop-ups for new shop requests (store users).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/services.dart';
import '../core/util.dart';

class Note {
  final String key, kind, title, body;
  final int pickingId;
  final String at;
  bool read;
  Note(this.key, this.kind, this.title, this.body, this.pickingId, this.at, {this.read = false});
  Map<String, dynamic> toJson() => {'k': key, 'kind': kind, 't': title, 'b': body, 'p': pickingId, 'at': at, 'r': read};
  static Note fromJson(Map j) =>
      Note('${j['k']}', '${j['kind']}', '${j['t']}', '${j['b']}', (j['p'] as num?)?.toInt() ?? 0, '${j['at']}', read: j['r'] == true);
}

class Notifier extends ChangeNotifier {
  Service Function() service;
  bool Function() isStore;
  int? Function() myOutlet;
  String user = '';

  List<Note> notes = [];
  Set<String> _seen = {};
  bool _hasHistory = false;
  final List<Note> popups = []; // new requests waiting for the ringing pop-up
  Timer? _timer;
  bool _busy = false;

  Notifier(this.service, this.isStore, this.myOutlet);

  int get unread => notes.where((n) => !n.read).length;
  String get _key => 'notes_v1|$user';

  Future<void> start(String userKey) async {
    stop();
    user = userKey;
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    notes = [];
    _seen = {};
    _hasHistory = raw != null;
    if (raw != null) {
      try {
        final j = jsonDecode(raw) as Map;
        notes = [for (final n in (j['notes'] as List? ?? [])) Note.fromJson(n as Map)];
        _seen = {for (final s in (j['seen'] as List? ?? [])) '$s'};
      } catch (_) {}
    }
    notifyListeners();
    unawaited(poll());
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => poll());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    popups.clear();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    if (notes.length > 60) notes = notes.take(60).toList();
    final seen = _seen.toList();
    await p.setString(_key, jsonEncode({
      'notes': [for (final n in notes) n.toJson()],
      'seen': seen.length > 800 ? seen.sublist(seen.length - 800) : seen,
    }));
  }

  Future<void> poll() async {
    if (_busy) return;
    _busy = true;
    try {
      final acts = await service().activity(store: isStore(), myOutlet: myOutlet());
      var changed = false;
      for (final a in acts) {
        if (!_seen.add(a.key)) continue;
        changed = true;
        // first run for this user: what already exists counts as seen (no flood of old news)
        if (!_hasHistory) continue;
        final n = Note(a.key, a.kind, a.title, a.body, a.pickingId, nowUtc());
        notes.insert(0, n);
        if (a.kind == 'new') popups.add(n);
      }
      _hasHistory = true;
      if (changed) {
        await _save();
        notifyListeners();
      }
    } catch (_) {
      // offline / Odoo busy: try again next minute
    } finally {
      _busy = false;
    }
  }

  Future<void> markAllRead() async {
    for (final n in notes) {
      n.read = true;
    }
    await _save();
    notifyListeners();
  }

  Future<void> clearAll() async {
    notes.clear();
    await _save();
    notifyListeners();
  }
}
