#!/usr/bin/env python3
"""CI: write out/index.html - the download page at https://updates.carawan.org for new PCs / phones."""
import html, json, sys

out, ver = sys.argv[1], sys.argv[2]
w = json.load(open(f"{out}/windows/latest.json"))
a = json.load(open(f"{out}/android/latest.json"))
mb = lambda j: f"{j['size'] / 1048576:.1f} MB"
notes = html.escape(w.get("notes") or "")
page = f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Carawan Inventory - download</title>
<style>
body{{font-family:Segoe UI,Roboto,Arial,sans-serif;background:#f4f6fa;color:#1d2433;margin:0}}
main{{max-width:720px;margin:40px auto;padding:0 18px}}
.card{{background:#fff;border:1px solid #e1e5ee;border-radius:10px;padding:20px 22px;margin:14px 0}}
h1{{font-size:24px;margin:0 0 4px}} h2{{font-size:18px;margin:0 0 8px}}
a.btn{{display:inline-block;background:#2d6cdf;color:#fff;text-decoration:none;padding:10px 18px;border-radius:6px;font-weight:600}}
.muted{{color:#6b7385;font-size:14px}} code{{background:#eef1f6;padding:1px 5px;border-radius:4px}}
</style></head><body><main>
<h1>Carawan Inventory</h1>
<div class="muted">Stock requests, issue and receiving - version {html.escape(ver)}, published {html.escape(w['date'])}</div>
{f'<div class="card"><h2>What is new</h2><div>{notes}</div></div>' if notes else ''}
<div class="card"><h2>Windows PC</h2>
<p><a class="btn" href="windows/{html.escape(w['file'])}">Download for Windows ({mb(w)})</a></p>
<ol class="muted">
<li>Unzip into <code>C:\\Users\\&lt;you&gt;\\AppData\\Local\\Inventory</code> (type <code>%LOCALAPPDATA%</code> in the Explorer address bar, make a folder <b>Inventory</b>).</li>
<li>Run <code>inventory.exe</code> and pin it to the taskbar. Next versions install by themselves.</li>
</ol></div>
<div class="card"><h2>Android phone / tablet</h2>
<p><a class="btn" href="android/{html.escape(a['file'])}">Download for Android ({mb(a)})</a></p>
<p class="muted">Open the downloaded file and tap Install (allow "Install unknown apps" for your browser once). Next versions are offered inside the app.</p></div>
</main></body></html>
"""
open(f"{out}/index.html", "w").write(page)
