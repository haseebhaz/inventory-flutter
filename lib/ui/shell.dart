// Adaptive app shell: dark sidebar + header on PC / tablet, bottom tabs on phones.
import 'dart:async';
import 'dart:convert';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/config.dart';
import '../core/util.dart';
import 'app_state.dart';
import 'common.dart';
import 'issue_page.dart';
import 'my_requests_page.dart';
import 'notifier.dart';
import 'production_page.dart';
import 'receive_page.dart';
import 'dashboard_page.dart';
import 'expired_page.dart';
import 'reports_page.dart';
import 'request_page.dart';
import 'settings_page.dart';
import 'stock_pages.dart';
import 'theme.dart';
import 'update_ui.dart' if (dart.library.js_interop) 'update_ui_web.dart';

class PageDef {
  final String title;
  final IconData icon;
  final Widget Function() build;
  /// sidebar group heading shown above the first page of the group ('' = none)
  final String group;
  /// label on the phone's bottom tab (defaults to the title)
  final String? tab;
  const PageDef(this.title, this.icon, this.build, {this.group = '', this.tab});
}

class Shell extends StatefulWidget {
  final AppState app;
  const Shell(this.app, {super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  AppState get app => widget.app;
  final _keys = <String, GlobalKey>{};
  Timer? _updTimer;
  int _uv = -1;
  final Set<String> _visited = {};
  bool _popupOpen = false;
  final _player = AudioPlayer();

  @override
  void initState() {
    super.initState();
    app.goTo = _goTo;
    app.notifier.addListener(_onNotes);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) checkUpdates(context);
    });
    _updTimer = Timer.periodic(const Duration(hours: 6), (_) {
      if (mounted) checkUpdates(context);
    });
  }

  @override
  void dispose() {
    _updTimer?.cancel();
    app.notifier.removeListener(_onNotes);
    _player.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ notifications
  void _onNotes() {
    if (!mounted) return;
    setState(() {});
    if (!_popupOpen && app.notifier.popups.isNotEmpty) _popup(); // store, or an outlet asked by another outlet
  }

  int _pageIndex(String title) => _pages().indexWhere((p) => p.title == title);

  void _goTo(String title) {
    final i = _pageIndex(title);
    if (i >= 0 && mounted) setState(() => app.go(i));
  }

  Future<void> _openNote(Note n) async {
    if (n.kind == 'new') {
      final i = _pageIndex('Issue');
      if (i >= 0) setState(() => app.go(i));
      await WidgetsBinding.instance.endOfFrame; // the Issue screen may be built just now
      await app.openInIssue?.call(n.pickingId);
    } else if (n.kind == 'received') {
      final i = _pageIndex(app.isStore ? 'Reports' : 'Receiving');
      if (i >= 0) setState(() => app.go(i));
    } else {
      final i = _pageIndex(n.kind == 'issued' ? 'Receiving' : 'My requests');
      if (i >= 0) setState(() => app.go(i));
    }
  }

  /// New shop request: rings until someone presses Open or Later.
  Future<void> _popup() async {
    _popupOpen = true;
    while (mounted && app.notifier.popups.isNotEmpty) {
      final n = app.notifier.popups.removeAt(0);
      // already accepted (on another device / by a colleague)? then no ringing at all
      if (await _handledElsewhere(n.pickingId)) {
        n.read = true;
        continue;
      }
      try {
        await _player.setReleaseMode(ReleaseMode.loop);
        await _player.play(AssetSource('sounds/alert.wav'));
      } catch (_) {}
      if (!mounted) break;
      // while it rings, check Odoo every 10 s: accepted elsewhere -> stop here too
      BuildContext? dctx;
      var elsewhere = false;
      final watch = Timer.periodic(const Duration(seconds: 10), (_) async {
        if (dctx == null || elsewhere) return;
        if (await _handledElsewhere(n.pickingId) && dctx != null && dctx!.mounted) {
          elsewhere = true;
          Navigator.of(dctx!).pop();
        }
      });
      final open = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.notifications_active, color: Brand.blue, size: 40),
          title: Text(n.title),
          content: Builder(builder: (bc) {
            dctx = c;
            return Text('${n.body}\n\nOpen it to Accept and Print.', style: const TextStyle(fontSize: 16));
          }),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Later')),
            FilledButton.icon(onPressed: () => Navigator.pop(c, true), icon: const Icon(Icons.open_in_new), label: const Text('Open')),
          ],
        ),
      );
      watch.cancel();
      dctx = null;
      try {
        await _player.stop();
      } catch (_) {}
      n.read = true;
      if (elsewhere && mounted) toast(context, '${n.title}: already accepted on another device.');
      if (open == true) await _openNote(n);
    }
    _popupOpen = false;
  }

  Future<bool> _handledElsewhere(int pickingId) async {
    try {
      return await app.service!.pickingState(pickingId) != 'draft';
    } catch (_) {
      return false; // offline: keep ringing
    }
  }

  Widget _bell({Color? color}) {
    final u = app.notifier.unread;
    return IconButton(
      tooltip: 'Notifications',
      onPressed: _openBell,
      icon: Badge(isLabelVisible: u > 0, label: Text('$u'), child: Icon(Icons.notifications_outlined, color: color)),
    );
  }

  Future<void> _openBell() async {
    final notes = [...app.notifier.notes];
    final n = await showDialog<Note>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Notifications'),
        content: SizedBox(
          width: 480,
          height: 420,
          child: notes.isEmpty
              ? const Center(child: Text('Nothing new.', style: TextStyle(color: Brand.muted)))
              : ListView.separated(
                  itemCount: notes.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final x = notes[i];
                    return ListTile(
                      dense: true,
                      tileColor: x.read ? null : const Color(0xFFEFF5FF),
                      leading: Icon(switch (x.kind) {
                        'new' => Icons.add_box_outlined,
                        'accepted' => Icons.check_circle_outline,
                        'issued' => Icons.local_shipping_outlined,
                        'short' => Icons.warning_amber_outlined,
                        _ => Icons.move_to_inbox_outlined,
                      }),
                      title: Text(x.title, style: TextStyle(fontWeight: x.read ? FontWeight.normal : FontWeight.bold)),
                      subtitle: Text('${x.body}\n${fmtDt(x.at)}'),
                      isThreeLine: true,
                      onTap: () => Navigator.pop(c, x),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(onPressed: () => app.notifier.clearAll().then((_) => Navigator.pop(c)), child: const Text('Clear all')),
          FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
        ],
      ),
    );
    await app.notifier.markAllRead();
    if (n != null) await _openNote(n);
  }

  /// Phone side menu (☰ at top left).
  Widget _phoneMenu(List<PageDef> pages) {
    final mode = app.isStore ? 'Central store' : 'Outlet: ${app.service?.outletName(app.myOutlet) ?? ''}';
    const work = {'Dashboard', 'Request', 'My requests', 'Production', 'Issue', 'Receiving'};
    Widget item(int i) {
      final on = i == app.pageIndex;
      return Padding(
        padding: const EdgeInsets.only(right: 12),
        child: ListTile(
          dense: true,
          selected: on,
          selectedTileColor: const Color(0xFFE8EEFB),
          selectedColor: Brand.navy,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(22))),
          leading: Icon(pages[i].icon, size: 21),
          title: Text(pages[i].title, style: TextStyle(fontSize: 14.5, fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
          onTap: () {
            Navigator.pop(context);
            setState(() => app.go(i));
          },
        ),
      );
    }

    Widget head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Text(t, style: const TextStyle(fontSize: 11.5, color: Brand.muted, letterSpacing: 0.6, fontWeight: FontWeight.w600)));
    final login = str(app.cfg['login']);
    final initials = login.isEmpty ? '?' : login.substring(0, login.length < 2 ? login.length : 2).toUpperCase();
    return Drawer(
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(18))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          color: Brand.navy,
          padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + 16, 16, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CircleAvatar(radius: 22, backgroundColor: Colors.white, child: Text(initials, style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700))),
              const SizedBox(width: 12),
              Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(login, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                Text('$mode · ${str(app.cfg['db'])}', overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFC9D3EE), fontSize: 12)),
              ])),
            ]),
            const SizedBox(height: 8),
            Text('Inventory v$appVersion · Odoo 18', style: const TextStyle(color: Color(0xFFA9B6DA), fontSize: 11.5)),
          ]),
        ),
        Expanded(
          child: ListView(padding: const EdgeInsets.only(bottom: 8), children: [
            head('WORK'),
            for (var i = 0; i < pages.length; i++) if (work.contains(pages[i].title)) item(i),
            head('REPORTS AND STOCK'),
            for (var i = 0; i < pages.length; i++) if (!work.contains(pages[i].title)) item(i),
          ]),
        ),
        const Divider(height: 1),
        SafeArea(
          top: false,
          child: Column(children: [
            ListTile(
                dense: true,
                leading: const Icon(Icons.settings_outlined),
                title: const Text('Settings', style: TextStyle(fontSize: 14.5)),
                onTap: () {
                  Navigator.pop(context);
                  _openSettings();
                }),
            ListTile(
                dense: true,
                leading: const Icon(Icons.info_outline),
                title: const Text('About', style: TextStyle(fontSize: 14.5)),
                onTap: () {
                  Navigator.pop(context);
                  _about();
                }),
            ListTile(
                dense: true,
                iconColor: const Color(0xFFB3261E),
                textColor: const Color(0xFFB3261E),
                leading: const Icon(Icons.logout),
                title: const Text('Sign out', style: TextStyle(fontSize: 14.5)),
                onTap: () {
                  Navigator.pop(context);
                  _signOut();
                }),
          ]),
        ),
      ]),
    );
  }

  List<PageDef> _pages() {
    final store = app.isStore;
    GlobalKey k(String n) => _keys.putIfAbsent(n, () => GlobalKey());
    return [
      // first page = start page: the work waiting for this user
      PageDef('Dashboard', Icons.dashboard_outlined, () => DashboardPage(app, key: k('dash'))),
      PageDef('Request', Icons.add_box_outlined, () => RequestPage(app, key: k('req'))),
      PageDef('My requests', Icons.list_alt, () => MyRequestsPage(app, key: k('my'))),
      if (store) PageDef('Production', Icons.precision_manufacturing_outlined, () => ProductionPage(app, key: k('prod'))),
      // outlets: Issue lists what other outlets requested from them (direct flow)
      if (store || app.cfg['flow'] == 'direct') PageDef('Issue', Icons.local_shipping_outlined, () => IssuePage(app, key: k('iss'))),
      PageDef('Receiving', Icons.move_to_inbox_outlined, () => ReceivePage(app, key: k('rcv'))),
      PageDef('Reports', Icons.bar_chart, () => ReportsPage(app, key: k('rep'))),
      PageDef('Expired', Icons.event_busy_outlined, () => ExpiredPage(app, key: k('exp'))),
      // Stock section (read-only): users with Inventory rights in Odoo
      if (app.stockRights) PageDef('Stock', Icons.inventory_2_outlined, () => StockHomePage(app, key: k('stock'))),
    ];
  }

  /// Settings that change what the screens show (printers / text size do not need a rebuild).
  String _screenSettings() => jsonEncode({for (final e in app.cfg.data.entries) if (e.key != 'print' && e.key != 'text_scale') e.key: e.value});

  Future<void> _openSettings() async {
    final before = _screenSettings();
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsPage(app)));
    if (_screenSettings() == before) {
      setState(() {}); // only looked, or printers / text size: keep unsaved work on the screens
      return;
    }
    _keys.clear(); // rebuild pages with new settings
    app.refresh();
  }

  /// Android Back on the main screen: ask instead of closing the app (unsaved work would be lost).
  Widget _guardBack(Widget child) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          if (await confirm(context, 'Close Inventory', 'Close the app? Request lines or issued quantities that are not saved are lost.',
              yes: 'Close')) {
            await SystemNavigator.pop();
          }
        },
        child: child,
      );

  Future<void> _signOut() async {
    if (!await confirm(context, 'Sign out', 'Sign out ${app.cfg['login']}?\n\nThe saved password is removed from this device; '
        'the next start asks for it again.')) return;
    await app.signOut();
  }

  void _about() => showDialog(
      context: context,
      builder: (c) => AlertDialog(
            title: const Text('About'),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const CompanyLogo(height: 60),
              const SizedBox(height: 10),
              const Text(appName, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              const Text('Stock requests, production sheets, issue, delivery and receiving - Odoo 18 Community.'),
              const SizedBox(height: 12),
              _kv('Version', '$appVersion  (build $appBuild)'),
              _kv('Built', buildDate),
              _kv('Developed by', developer),
              _kv('For', str(app.cfg['company_name']).isEmpty ? companyDefault : str(app.cfg['company_name'])),
              const SizedBox(height: 8),
              _kv('Odoo server', str(app.cfg['url'])),
              _kv('Database', str(app.cfg['db'])),
              _kv('User', str(app.cfg['login'])),
              _kv('This device', app.isStore ? 'Central store' : 'Outlet - ${app.service?.outletName(app.myOutlet) ?? ''}'),
            ]),
            actions: [
              if (!kIsWeb)
                TextButton(
                    onPressed: () {
                      Navigator.pop(c);
                      checkUpdates(context, manual: true);
                    },
                    child: const Text('Check for updates')),
              FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK')),
            ],
          ));

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 110, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600))),
          Expanded(child: SelectableText(v)),
        ]),
      );

  @override
  Widget build(BuildContext context) => _guardBack(_screen(context));

  Widget _screen(BuildContext context) {
    if (_uv != app.userVersion) {
      _uv = app.userVersion;
      _keys.clear(); // the user's own settings / favourites arrived: rebuild the screens
      _visited.clear();
    }
    final pages = _pages();
    if (app.pageIndex >= pages.length) app.pageIndex = 0;
    final current = pages[app.pageIndex];
    // A screen is built the first time it is opened (not all at start-up: faster start, fewer Odoo calls)
    _visited.add(pages[app.pageIndex].title);
    _visited.add('Request'); // My requests -> "Open / edit" needs it ready
    final body = IndexedStack(
        index: app.pageIndex, children: [for (final p in pages) _visited.contains(p.title) ? p.build() : const SizedBox.shrink()]);
    final mode = app.isStore ? 'Central store' : 'Outlet: ${app.service?.outletName(app.myOutlet) ?? ''}';

    if (isWide(context)) {
      return Scaffold(
        body: Row(children: [
          Container(
            width: 220,
            color: Brand.navy,
            child: SafeArea(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  margin: const EdgeInsets.fromLTRB(12, 14, 12, 10),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
                  child: const Center(child: CompanyLogo(height: 54)),
                ),
                const Padding(
                    padding: EdgeInsets.fromLTRB(18, 0, 16, 2),
                    child: Text('Inventory', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600))),
                const Padding(
                    padding: EdgeInsets.fromLTRB(18, 0, 16, 14),
                    child: Text('Odoo 18 · v$appVersion', style: TextStyle(color: Color(0xFF8D94A6), fontSize: 12))),
                Expanded(
                  child: ListView(padding: EdgeInsets.zero, children: [
                    for (var i = 0; i < pages.length; i++) ...[
                      if (pages[i].group.isNotEmpty && (i == 0 || pages[i - 1].group != pages[i].group))
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 14, 12, 4),
                          child: Text(pages[i].group,
                              style: const TextStyle(color: Color(0xFF7F8AA6), fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1)),
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                        child: Material(
                          color: i == app.pageIndex ? Brand.blue : Colors.transparent,
                          borderRadius: BorderRadius.circular(6),
                          child: ListTile(
                            dense: true,
                            visualDensity: pages[i].group.isNotEmpty ? VisualDensity.compact : null,
                            leading: Icon(pages[i].icon, color: i == app.pageIndex ? Colors.white : const Color(0xFFC5CAD6), size: 20),
                            title: Text(pages[i].title,
                                style: TextStyle(color: i == app.pageIndex ? Colors.white : const Color(0xFFC5CAD6), fontWeight: FontWeight.w600)),
                            onTap: () => setState(() => app.go(i)),
                          ),
                        ),
                      ),
                    ],
                  ]),
                ),
                _sideItem(Icons.settings_outlined, 'Settings', _openSettings),
                _sideItem(Icons.info_outline, 'About', _about),
                Padding(
                    padding: const EdgeInsets.fromLTRB(18, 8, 12, 14),
                    child: Text(mode, style: const TextStyle(color: Color(0xFFC5CAD6), fontSize: 12))),
              ]),
            ),
          ),
          Expanded(
            child: Column(children: [
              Container(
                color: Colors.white,
                padding: const EdgeInsets.fromLTRB(20, 10, 14, 10),
                child: Row(children: [
                  Text(current.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  _bell(color: Brand.navy),
                  const SizedBox(width: 6),
                  const Icon(Icons.person_outline, size: 18, color: Brand.muted),
                  const SizedBox(width: 4),
                  Text('${app.cfg['login']} @ ${app.cfg['db']}', style: const TextStyle(color: Brand.muted)),
                  const SizedBox(width: 10),
                  OutlinedButton(onPressed: _signOut, child: const Text('Sign out')),
                ]),
              ),
              const Divider(height: 1),
              Expanded(child: Padding(padding: const EdgeInsets.all(12), child: body)),
            ]),
          ),
        ]),
      );
    }

    // phone: app bar + bottom tabs (max 5; the rest in the menu). With the Stock section the first four
    // screens stay as they are and "Stock" is the fifth tab.
    // the five most used screens for this kind of user; the rest are in the ⋮ menu
    final want = app.isStore
        ? ['Dashboard', 'Request', 'Production', 'Issue', app.stockRights ? 'Stock' : 'My requests']
        : ['Dashboard', 'Request', 'My requests', 'Receiving', app.stockRights ? 'Stock' : 'Issue'];
    final List<int> tabIdx = [for (final w in want) pages.indexWhere((p) => p.title == w)].where((i) => i >= 0).toList();
    for (var i = 0; i < pages.length && tabIdx.length < 5; i++) {
      if (!tabIdx.contains(i)) tabIdx.add(i);
    }
    final bottom = [for (final i in tabIdx) pages[i]];
    final sel = tabIdx.indexOf(app.pageIndex);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: Brand.navy,
        surfaceTintColor: Colors.white,
        elevation: 1,
        titleSpacing: 12,
        titleTextStyle: const TextStyle(color: Brand.navy, fontSize: 18, fontWeight: FontWeight.w600),
        title: Row(children: [
          const CompanyLogo(height: 30),
          const SizedBox(width: 10),
          Flexible(child: Text(current.title, overflow: TextOverflow.ellipsis)),
        ]),
        actions: [_bell(), const SizedBox(width: 4)],
      ),
      // ☰ full menu: every page this user can open, then Settings / About / Sign out
      drawer: _phoneMenu(pages),
      // redesigned phone pages use the full width
      body: Padding(
          padding: const {'Request', 'Production', 'Issue'}.contains(current.title) ? EdgeInsets.zero : const EdgeInsets.all(8), child: body),
      bottomNavigationBar: NavigationBar(
        selectedIndex: sel >= 0 ? sel : bottom.length - 1,
        onDestinationSelected: (i) => setState(() => app.go(tabIdx[i])),
        destinations: [for (final p in bottom) NavigationDestination(icon: Icon(p.icon), label: p.tab ?? p.title)],
      ),
    );
  }

  Widget _sideItem(IconData icon, String text, VoidCallback onTap) => ListTile(
        dense: true,
        leading: Icon(icon, color: const Color(0xFFC5CAD6), size: 20),
        title: Text(text, style: const TextStyle(color: Color(0xFFC5CAD6))),
        onTap: onTap,
      );
}
