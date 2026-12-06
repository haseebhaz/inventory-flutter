// Inventory - stock requests on Odoo 18 Community (Windows + Android, one codebase).
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'core/config.dart';
import 'core/odoo_client.dart';
import 'core/util.dart';
import 'ui/app_state.dart';
import 'ui/common.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final cfg = await Config.load();
  final app = AppState(cfg);
  // Show the window at once (logo + "Signing in…"); sign in behind it.
  final start = _Start();
  runApp(InventoryApp(app, start: start));
  final (client, reason) = await app.autoSignIn(); // straight to the main screen when signed in before
  start.reason = reason;
  start.done = true;
  if (client != null) {
    app.setClient(client);
  } else {
    app.refresh();
  }
}

class _Start {
  bool done = false;
  String? reason;
}

class InventoryApp extends StatelessWidget {
  final AppState app;
  final _Start start;
  const InventoryApp(this.app, {super.key, required this.start});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final scale = ((app.cfg['text_scale'] as num?) ?? 1.0).toDouble();
          return MaterialApp(
            title: appName,
            debugShowCheckedModeBanner: false,
            theme: appTheme(),
            builder: (c, child) => MediaQuery(
                data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child ?? const SizedBox()),
            home: !start.done
                ? const Scaffold(
                    body: Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                    CompanyLogo(height: 80),
                    SizedBox(height: 24),
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('Signing in…'),
                  ])))
                : app.signedIn
                    ? Shell(app)
                    : LoginPage(app, message: start.reason),
          );
        },
      );
}

class LoginPage extends StatefulWidget {
  final AppState app;
  final String? message;
  const LoginPage(this.app, {super.key, this.message});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final url = TextEditingController(text: str(widget.app.cfg['url']));
  late final db = TextEditingController(text: str(widget.app.cfg['db']));
  late final login = TextEditingController(text: str(widget.app.cfg['login']));
  final pw = TextEditingController();
  // In a browser, staying signed in is off by default (shared PCs); the Windows / Android apps keep it on.
  late bool remember = kIsWeb ? false : widget.app.cfg['remember_password'] != false;
  late bool verify = widget.app.cfg['verify_ssl'] != false;
  bool hide = true;

  Future<void> _signIn() async {
    final cfg = widget.app.cfg;
    cfg['url'] = kIsWeb ? Uri.base.origin : url.text.trim().replaceAll(RegExp(r'/+$'), '');
    cfg['db'] = db.text.trim();
    cfg['login'] = login.text.trim();
    cfg['remember_password'] = remember;
    cfg['verify_ssl'] = verify;
    final c = OdooClient(cfg['url'], cfg['db'], cfg['login'], pw.text, verifySsl: verify);
    final ok = await run(context, () => c.authenticate(), title: 'Sign in');
    if (ok == null) return;
    final saved = await cfg.setPassword(pw.text);
    await cfg.save();
    if (remember && !saved && mounted) {
      await message(context, 'Stay signed in', 'This device did not allow saving the password, so you will be asked to sign in next time.');
    }
    widget.app.setClient(c);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Panel(
                padding: const EdgeInsets.all(22),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const Center(child: CompanyLogo(height: 80)),
                  const SizedBox(height: 14),
                  const Text('Inventory', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: Brand.blue)),
                  const Text('Sign in to Odoo 18', style: TextStyle(color: Brand.muted)),
                  const SizedBox(height: 16),
                  if ((widget.message ?? '').isNotEmpty)
                    Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(widget.message!, style: const TextStyle(color: Brand.red))),
                  if (!kIsWeb) ...[
                    TextField(controller: url, decoration: const InputDecoration(labelText: 'Odoo URL (https://…)'), keyboardType: TextInputType.url),
                    const SizedBox(height: 10),
                  ],
                  TextField(controller: db, decoration: const InputDecoration(labelText: 'Database')),
                  const SizedBox(height: 10),
                  TextField(controller: login, decoration: const InputDecoration(labelText: 'User (email)'), keyboardType: TextInputType.emailAddress),
                  const SizedBox(height: 10),
                  TextField(
                    controller: pw,
                    obscureText: hide,
                    decoration: InputDecoration(
                        labelText: 'Password / API key',
                        suffixIcon: IconButton(icon: Icon(hide ? Icons.visibility : Icons.visibility_off), onPressed: () => setState(() => hide = !hide))),
                    onSubmitted: (_) => _signIn(),
                  ),
                  CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: remember,
                      onChanged: (v) => setState(() => remember = v ?? true),
                      title: Text(kIsWeb
                          ? 'Stay signed in in this browser (only on your own PC)'
                          : 'Stay signed in on this device (kept encrypted)')),
                  if (!kIsWeb)
                    CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: verify,
                        onChanged: (v) => setState(() => verify = v ?? true),
                        title: const Text('Verify SSL certificate')),
                  const SizedBox(height: 8),
                  FilledButton(onPressed: _signIn, child: const Text('Sign in')),
                  const SizedBox(height: 10),
                  const Text('Tip: use an API key (Odoo → Preferences → Account Security) instead of your password.',
                      style: TextStyle(color: Brand.muted, fontSize: 12)),
                ]),
              ),
            ),
          ),
        ),
      );
}
