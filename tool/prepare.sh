#!/usr/bin/env bash
# Creates the Windows/Android platform folders (generated, not kept in git) and applies our settings:
# app name, Android permissions (Bluetooth printer, camera scanner, internet), minSdk, version.
set -euo pipefail
cd "$(dirname "$0")/.."
flutter create --platforms=windows,android,web --org com.haseeb --project-name inventory . >/dev/null
rm -f test/widget_test.dart   # sample test added by flutter create
M=android/app/src/main/AndroidManifest.xml
if ! grep -q BLUETOOTH_CONNECT "$M"; then
  sed -i.bak 's#<application#<uses-permission android:name="android.permission.INTERNET"/>\n    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30"/>\n    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30"/>\n    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT"/>\n    <uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation"/>\n    <uses-permission android:name="android.permission.CAMERA"/>\n    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>\n    <application#' "$M"
fi
sed -i.bak 's#android:label="inventory"#android:label="Inventory"#' "$M"
# minSdk 23+ (secure storage, scanner)
G=$(ls android/app/build.gradle* | head -1)
sed -i.bak -E 's/minSdk *= *flutter\.minSdkVersion/minSdk = 23/; s/minSdkVersion flutter\.minSdkVersion/minSdkVersion 23/' "$G"
# Windows window title / product name
R=windows/runner/main.cpp
[ -f "$R" ] && sed -i.bak 's/L"inventory"/L"Inventory - Stock Request"/' "$R"
# Web page title / app name
if [ -f web/index.html ]; then
  sed -i.bak 's#<title>inventory</title>#<title>Carawan Inventory</title>#; s#content="A new Flutter project."#content="Carawan Inventory - stock requests, issue and receiving"#' web/index.html
  [ -f web/manifest.json ] && sed -i.bak 's#"name": "inventory"#"name": "Carawan Inventory"#; s#"short_name": "inventory"#"short_name": "Inventory"#' web/manifest.json
fi
find android windows web -name "*.bak" -delete
# app icon (Carawan logo) for Android + Windows
flutter pub get >/dev/null && dart run flutter_launcher_icons
echo "platform folders ready"
