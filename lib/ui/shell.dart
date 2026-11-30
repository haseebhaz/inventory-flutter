// Adaptive app shell: dark sidebar + header on PC / tablet, bottom tabs on phones.
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../core/config.dart';
import '../core/util.dart';
import 'app_state.dart';
import 'common.dart';
import 'issue_page.dart';
import 'my_requests_page.dart';
import 'production_page.dart';
import 'receive_page.dart';
import 'reports_page.dart';
import 'request_page.dart';
import 'settings_page.dart';
import 'theme.dart';
import 'update_ui.dart' if (dart.library.js_interop) 'update_ui_web.dart';

class PageDef {
  final String title;
  final IconData icon;
  final Widget Function() build;
  const PageDef(this.title, this.icon, this.build);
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

  @override
  void initState() {
    super.initState();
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
    super.dispose();
  }

  List<PageDef> _pages() {
    final store = app.isStore;
    GlobalKey k(String n) => _keys.putIfAbsent(n, () => GlobalKey());
    return [
      PageDef('Request', Icons.add_box_outlined, () => RequestPage(app, key: k('req'))),
      PageDef('My requests', Icons.list_alt, () => MyRequestsPage(app, key: k('my'))),
      if (store) PageDef('Production', Icons.precision_manufacturing_outlined, () => ProductionPage(app, key: k('prod'))),
      if (store) PageDef('Issue', Icons.local_shipping_outlined, () => IssuePage(app, key: k('iss'))),
      PageDef('Receiving', Icons.move_to_inbox_outlined, () => ReceivePage(app, key: k('rcv'))),
      PageDef('Reports', Icons.bar_chart, () => ReportsPage(app, key: k('rep'))),
    ];
  }

  Future<void> _openSettings() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsPage(app)));
    _keys.clear(); // rebuild pages with new settings
    app.refresh();
  }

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
              _kv('Version', appVersion),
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
  Widget build(BuildContext context) {
    final pages = _pages();
    if (app.pageIndex >= pages.length) app.pageIndex = 0;
    final current = pages[app.pageIndex];
    final body = IndexedStack(index: app.pageIndex, children: [for (final p in pages) p.build()]);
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
                for (var i = 0; i < pages.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                    child: Material(
                      color: i == app.pageIndex ? Brand.blue : Colors.transparent,
                      borderRadius: BorderRadius.circular(6),
                      child: ListTile(
                        dense: true,
                        leading: Icon(pages[i].icon, color: i == app.pageIndex ? Colors.white : const Color(0xFFC5CAD6), size: 20),
                        title: Text(pages[i].title,
                            style: TextStyle(color: i == app.pageIndex ? Colors.white : const Color(0xFFC5CAD6), fontWeight: FontWeight.w600)),
                        onTap: () => setState(() => app.go(i)),
                      ),
                    ),
                  ),
                const Spacer(),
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

    // phone: app bar + bottom tabs (max 5; the rest in the menu)
    final bottom = pages.length <= 5 ? pages : pages.take(4).toList();
    final more = pages.length <= 5 ? <PageDef>[] : pages.skip(4).toList();
    final inBottom = app.pageIndex < bottom.length;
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
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (v) {
              if (v == 'settings') _openSettings();
              if (v == 'about') _about();
              if (v == 'signout') _signOut();
              if (v.startsWith('page:')) setState(() => app.go(int.parse(v.substring(5))));
            },
            itemBuilder: (_) => [
              for (var i = 0; i < more.length; i++) PopupMenuItem(value: 'page:${bottom.length + i}', child: Text(more[i].title)),
              const PopupMenuItem(value: 'settings', child: Text('Settings')),
              const PopupMenuItem(value: 'about', child: Text('About')),
              const PopupMenuItem(value: 'signout', child: Text('Sign out')),
            ],
          ),
        ],
      ),
      body: Padding(padding: const EdgeInsets.all(8), child: body),
      bottomNavigationBar: NavigationBar(
        selectedIndex: inBottom ? app.pageIndex : bottom.length - 1,
        onDestinationSelected: (i) => setState(() => app.go(i)),
        destinations: [for (final p in bottom) NavigationDestination(icon: Icon(p.icon), label: p.title)],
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
