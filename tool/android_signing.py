#!/usr/bin/env python3
"""CI only: sign the release APK with the company key so every new version installs
over the old one. Reads the keystore (base64) and password from environment variables
(GitHub secrets) - nothing secret is ever stored in the repository."""
import base64, os, pathlib, sys

ks_b64 = os.environ.get("ANDROID_KEYSTORE_B64", "").strip()
pw = os.environ.get("ANDROID_KEYSTORE_PASSWORD", "").strip()
if not ks_b64 or not pw:
    print("::warning::No Android signing secrets - APK signed with a temporary debug key (updates will not install over it).")
    sys.exit(0)

app = pathlib.Path("android/app")
(app / "upload.p12").write_bytes(base64.b64decode(ks_b64))
pathlib.Path("android/key.properties").write_text(
    f"storeFile=upload.p12\nstorePassword={pw}\nkeyAlias=upload\nkeyPassword={pw}\n")

g = app / "build.gradle.kts"
t = g.read_text()
if "key.properties" not in t:
    block = '''    signingConfigs {
        create("release") {
            val kp = rootProject.file("key.properties").readLines()
                .filter { it.contains("=") }
                .associate { it.substringBefore("=").trim() to it.substringAfter("=").trim() }
            storeFile = file(kp.getValue("storeFile"))
            storeType = "pkcs12"
            storePassword = kp.getValue("storePassword")
            keyAlias = kp.getValue("keyAlias")
            keyPassword = kp.getValue("keyPassword")
        }
    }

    buildTypes {'''
    assert "    buildTypes {" in t, "buildTypes block not found"
    t = t.replace("    buildTypes {", block, 1)
    assert 'signingConfigs.getByName("debug")' in t, "debug signing line not found"
    t = t.replace('signingConfig = signingConfigs.getByName("debug")', 'signingConfig = signingConfigs.getByName("release")')
    g.write_text(t)
print("release signing configured")
