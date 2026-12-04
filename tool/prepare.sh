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
# The app's code + assets live in "appdata" (not Flutter's default "data"). Versions up to 1.2.2 copied
# updates with Copy-Item, which put a new "data" folder INSIDE the old one, so PCs kept running the old
# code. A folder name those PCs do not have yet makes their old updater copy it correctly once.
[ -f "$R" ] && sed -i.bak 's/DartProject project(L"data")/DartProject project(L"appdata")/' "$R"
C=windows/CMakeLists.txt
[ -f "$C" ] && sed -i.bak 's#set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")#set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/appdata")#' "$C"
if [ -f "$R" ]; then
  grep -q 'L"appdata"' "$R" || { echo "main.cpp: data folder not renamed"; exit 1; }
  grep -q '/appdata")' "$C" || { echo "CMakeLists: data folder not renamed"; exit 1; }
fi
# Web page title / app name
if [ -f web/index.html ]; then
  sed -i.bak 's#<title>inventory</title>#<title>Carawan Inventory</title>#; s#content="A new Flutter project."#content="Carawan Inventory - stock requests, issue and receiving"#' web/index.html
  [ -f web/manifest.json ] && sed -i.bak 's#"name": "inventory"#"name": "Carawan Inventory"#; s#"short_name": "inventory"#"short_name": "Inventory"#' web/manifest.json
fi
find android windows web -name "*.bak" -delete
# app icon (Carawan logo) for Android + Windows
flutter pub get >/dev/null && dart run flutter_launcher_icons
echo "platform folders ready"
