// Update prompt: checked at start-up, every 6 hours, and from About -> Check for updates.
import 'package:flutter/material.dart';

import '../core/config.dart';
import '../core/updater.dart';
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
      await installUpdate(f);
    } catch (e) {
      if (open) nav.pop();
      if (context.mounted) await message(context, 'Update not installed', '$e');
    }
  } finally {
    _busy = false;
  }
}
