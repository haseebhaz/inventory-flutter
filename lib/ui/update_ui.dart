// Update prompt: checked at start-up, every 6 hours, and from About -> Check for updates.
import 'package:flutter/material.dart';

import '../core/config.dart';
import '../core/updater.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'common.dart';

bool _busy = false;

Future<void> checkUpdates(BuildContext context, {bool manual = false}) async {
  if (_busy) return;
  _busy = true;
  try {
    UpdateInfo? u;
    try {
      u = await checkForUpdate();
    } catch (e) {
      if (manual && context.mounted) await message(context, 'Updates', 'Could not reach the update server.\n\n$e');
      return;
    }
    if (!context.mounted) return;
    if (u == null) {
      if (manual) await message(context, 'Updates', 'You have the latest version ($appVersion).');
      return;
    }
    final upd = u;
    // an earlier attempt for this same version did not take effect (old app still running): don't loop
    final prefs = await SharedPreferences.getInstance();
    final tried = prefs.getInt('update_tried_build') ?? 0;
    var visible = false;
    if (tried >= upd.build) {
      final why = await lastUpdateLog();
      if (!context.mounted) return;
      final again = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                title: Text('Update ${upd.version} did not install'),
                content: SingleChildScrollView(
                    child: Text('The automatic update did not finish on this device.\n\n'
                        '${updatePlatform == 'windows' ? 'Try again opens the installer window: click Next / Install, the app opens again afterwards.\n'
                            'Or install it from $updateUrl ("Download installer for Windows").' : 'Please install it from $updateUrl.'}'
                        '${why.isNotEmpty ? '\n\nReason (for IT):\n$why' : ''}')),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Later')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Try again')),
                ],
              ));
      if (again != true) return;
      visible = true;
    }
    if (!context.mounted) return;
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: !upd.mandatory,
      builder: (c) => AlertDialog(
        title: Text('New version ${upd.version}'),
        content: Text('You have $appVersion.${upd.sizeText.isNotEmpty ? '  Download: ${upd.sizeText}.' : ''}'
            '${upd.notes.isNotEmpty ? '\n\nWhat\'s new:\n${upd.notes}' : ''}'
            '\n\n${updatePlatform == 'windows' ? 'The app closes, updates and opens again (about 1 minute). Unsaved work is lost.' : 'Android will ask you to tap Install.'}'),
        actions: [
          if (!upd.mandatory) TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Later')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Update now')),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
    final progress = ValueNotifier<double>(0);
    final nav = Navigator.of(context, rootNavigator: true);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Downloading update'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [
              LinearProgressIndicator(value: v > 0 ? v : null),
              const SizedBox(height: 8),
              Text('${(v * 100).toStringAsFixed(0)} %'),
            ]),
          ),
        ),
      ),
    );
    var open = true;
    try {
      final f = await downloadUpdate(upd, (v) => progress.value = v);
      nav.pop();
      open = false;
      await prefs.setInt('update_tried_build', upd.build);
      await installUpdate(f, visible: visible);
    } catch (e) {
      if (open) nav.pop();
      if (context.mounted) await message(context, 'Update not installed', '$e');
    }
  } finally {
    _busy = false;
  }
}
