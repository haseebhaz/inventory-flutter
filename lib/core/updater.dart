// Automatic updates from the company server (https://updates.carawan.org).
//
// The server holds <platform>/latest.json, written by the GitHub "publish" job:
//   {"version":"1.0.9","build":9,"file":"Inventory_Windows_v1.0.9.zip","sha256":"...","size":123,
//    "date":"...","notes":"...","mandatory":false,"sig":"<base64 Ed25519>"}
// sig signs "inventory|<platform>|<build>|<version>|<sha256>" with the company update key.
// The app only installs a file whose SHA-256 matches AND whose signature checks out with
// the public key built into the app - so even someone who breaks into the web server
// cannot push a fake update to the PCs and phones.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as c;
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import 'config.dart';

const updateUrl = String.fromEnvironment('UPDATE_URL', defaultValue: 'https://updates.carawan.org');
const updatePubKey = String.fromEnvironment('UPDATE_PUBKEY');

/// Build number (GitHub run number). Versions up to 1.0.31 carried it as the last part of the version.
int get myBuild => appBuild > 0 ? appBuild : int.tryParse(appVersion.split('.').last) ?? 0;

String? get updatePlatform => Platform.isWindows ? 'windows' : Platform.isAndroid ? 'android' : null;

class UpdateError implements Exception {
  final String msg;
  UpdateError(this.msg);
  @override
  String toString() => msg;
}

class UpdateInfo {
  final String platform, version, file, sha256, date, notes, sig;
  final int build, size;
  final bool mandatory;
  UpdateInfo(Map<String, dynamic> j, this.platform)
      : version = '${j['version'] ?? ''}',
        file = '${j['file'] ?? ''}',
        sha256 = '${j['sha256'] ?? ''}'.toLowerCase(),
        date = '${j['date'] ?? ''}',
        notes = '${j['notes'] ?? ''}',
        sig = '${j['sig'] ?? ''}',
        build = (j['build'] as num?)?.toInt() ?? 0,
        size = (j['size'] as num?)?.toInt() ?? 0,
        mandatory = j['mandatory'] == true;
  String get url => '$updateUrl/$platform/${Uri.encodeComponent(file)}';
  String get sizeText => size > 0 ? '${(size / 1048576).toStringAsFixed(1)} MB' : '';
}

/// Newer version on the server, or null when up to date / no server / not supported.
Future<UpdateInfo?> checkForUpdate() async {
  final plat = updatePlatform;
  if (plat == null) return null;
  final r = await http
      .get(Uri.parse('$updateUrl/$plat/${Platform.isWindows ? 'latest-setup.json' : 'latest.json'}'
          '?t=${DateTime.now().millisecondsSinceEpoch}'))
      .timeout(const Duration(seconds: 12));
  if (r.statusCode == 404) return null;
  if (r.statusCode != 200) throw UpdateError('Update server answered ${r.statusCode}');
  final info = UpdateInfo(jsonDecode(r.body) as Map<String, dynamic>, plat);
  if (info.file.isEmpty || info.file.contains('/') || info.file.contains('\\') || info.file.contains('..')) {
    throw UpdateError('Update information on the server is not valid.');
  }
  return info.build > myBuild ? info : null;
}

Future<void> _verifySignature(UpdateInfo u) async {
  if (updatePubKey.isEmpty) {
    throw UpdateError('This copy of the app has no update key built in. Install the latest version once from $updateUrl.');
  }
  final msg = utf8.encode('inventory|${u.platform}|${u.build}|${u.version}|${u.sha256}');
  bool ok;
  try {
    ok = await Ed25519().verify(msg,
        signature: Signature(base64.decode(u.sig), publicKey: SimplePublicKey(base64.decode(updatePubKey), type: KeyPairType.ed25519)));
  } catch (_) {
    ok = false;
  }
  if (!ok) throw UpdateError('The update is NOT signed by Carawan - not installed. Tell IT.');
}

/// Windows: %LOCALAPPDATA%\InventoryUpdates (antivirus rules often block programs started from
/// %TEMP%); elsewhere the temporary folder.
Future<Directory> _updDir() async {
  final la = Platform.isWindows ? Platform.environment['LOCALAPPDATA'] : null;
  if (la != null && la.isNotEmpty) return Directory('$la\\InventoryUpdates');
  return Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}inventory_update');
}

/// Why the last Windows update failed: the end of the installer's log (or the old updater's error).
Future<String> lastUpdateLog() async {
  if (!Platform.isWindows) return '';
  final dirs = [await _updDir(), Directory('${(await getTemporaryDirectory()).path}\\inventory_update')];
  for (final d in dirs) {
    for (final n in ['setup.log', 'update_error.txt']) {
      final f = File('${d.path}\\$n');
      try {
        if (await f.exists()) {
          final lines = (await f.readAsLines()).where((l) => l.trim().isNotEmpty).toList();
          final tail = lines.length > 8 ? lines.sublist(lines.length - 8) : lines;
          return '$n:\n${tail.join('\n')}';
        }
      } catch (_) {}
    }
  }
  return 'No installer log found: the installer did not start (blocked by Windows or the antivirus?).';
}

/// Download to a temporary file, check signature + SHA-256. [progress] gets 0..1.
Future<File> downloadUpdate(UpdateInfo u, void Function(double) progress) async {
  await _verifySignature(u);
  final dir = await _updDir();
  if (await dir.exists()) await dir.delete(recursive: true);
  await dir.create(recursive: true);
  final f = File('${dir.path}${Platform.pathSeparator}${u.file}');
  final client = http.Client();
  try {
    final res = await client.send(http.Request('GET', Uri.parse(u.url)));
    if (res.statusCode != 200) throw UpdateError('Download failed (${res.statusCode}).');
    final total = res.contentLength ?? u.size;
    var got = 0;
    final sink = f.openWrite();
    await for (final chunk in res.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) progress(got / total);
    }
    await sink.close();
  } finally {
    client.close();
  }
  final digest = await c.sha256.bind(f.openRead()).first;
  if (digest.toString() != u.sha256) {
    await f.delete();
    throw UpdateError('Downloaded file is damaged (checksum mismatch). Try again.');
  }
  return f;
}

/// Windows: the install folder must be writable by the user (e.g. %LOCALAPPDATA%\Inventory).
String? windowsInstallProblem() {
  if (!Platform.isWindows) return null;
  final dir = File(Platform.resolvedExecutable).parent.path;
  try {
    final p = File('$dir\\.update_probe')..writeAsStringSync('x');
    p.deleteSync();
    return null;
  } catch (_) {
    return 'The app is installed in "$dir", which this Windows user cannot change.\n\n'
        'Move the Inventory folder to C:\\Users\\<you>\\AppData\\Local\\Inventory (or download the new version '
        'from $updateUrl) so updates can install by themselves.';
  }
}

/// Install the verified file. Windows: closes the app, copies the new files over, restarts.
/// Android: opens the system installer (the user taps Install).
Future<void> installUpdate(File f, {bool visible = false}) async {
  if (Platform.isAndroid) {
    final r = await OpenFilex.open(f.path, type: 'application/vnd.android.package-archive');
    if (r.type != ResultType.done) {
      throw UpdateError('Could not open the installer: ${r.message}\n'
          'Allow "Install unknown apps" for Inventory in Android settings and try again.');
    }
    return;
  }
  if (!Platform.isWindows) return;
  if (f.path.toLowerCase().endsWith('.exe')) {
    // The company installer, silently: it closes this app (Restart Manager), replaces every file,
    // and opens the app again. Per user, no admin password. Log: %TEMP%\inventory_update\setup.log
    // visible: the normal installer window (Next / Install) - used by "Try again" after a failure
    final log = '/LOG=${f.parent.path}\\setup.log';
    await Process.start(
        f.path,
        visible
            ? ['/SP-', '/NORESTART', '/CLOSEAPPLICATIONS', log]
            : ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/FORCECLOSEAPPLICATIONS', log],
        mode: ProcessStartMode.detached);
    await Future.delayed(const Duration(milliseconds: 300));
    exit(0);
  }
  final problem = windowsInstallProblem();
  if (problem != null) throw UpdateError(problem);
  final exe = Platform.resolvedExecutable;
  final dir = File(exe).parent.path;
  String q(String s) => "'${s.replaceAll("'", "''")}'";
  final ps1 = File('${f.parent.path}\\install_update.ps1');
  // UTF-8 with BOM: Windows PowerShell 5 otherwise misreads paths with non-English letters
  await ps1.writeAsBytes([0xEF, 0xBB, 0xBF, ...utf8.encode('''
\$ErrorActionPreference = 'Stop'
try { Wait-Process -Id $pid -Timeout 60 -ErrorAction SilentlyContinue } catch {}
Start-Sleep -Milliseconds 800
\$x = Join-Path ${q(f.parent.path)} 'x'
try {
  if (Test-Path \$x) { Remove-Item \$x -Recurse -Force }
  Expand-Archive -LiteralPath ${q(f.path)} -DestinationPath \$x -Force
  # robocopy merges folders correctly (Copy-Item nested an existing "data" folder inside itself)
  robocopy \$x ${q(dir)} /E /R:10 /W:1 /NP /NFL /NDL /NJH /NJS | Out-Null
  if (\$LASTEXITCODE -ge 8) { throw "robocopy failed with code \$LASTEXITCODE" }
} catch {
  Add-Content -Path (Join-Path ${q(f.parent.path)} 'update_error.txt') -Value \$_.ToString()
} finally {
  Start-Process -FilePath ${q(exe)}
}
''')]);
  await Process.start('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ps1.path],
      mode: ProcessStartMode.detached);
  exit(0);
}
