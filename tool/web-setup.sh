#!/usr/bin/env bash
# One-time: the web app at https://inventory.carawan.org on the hazkart server.
#   sudo bash web-setup.sh
# Serves /var/www/inventory/web (uploaded by the GitHub publish job) and passes ONLY /jsonrpc on to Odoo,
# so the browser talks to one address. Nothing of hazkart-licence or updates.carawan.org is changed.
set -euo pipefail
DOMAIN=inventory.carawan.org
ODOO=https://odoo-199087-0.cloudclusters.net
WEB=/var/www/inventory/web
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
id inventory-deploy >/dev/null 2>&1 || { echo "Run server-setup.sh first"; exit 1; }
mkdir -p "$WEB"
[ -f "$WEB/index.html" ] || echo '<!DOCTYPE html><title>Carawan Inventory</title><p>Carawan Inventory web app - not published yet.</p>' > "$WEB/index.html"
chown -R inventory-deploy:inventory-deploy "$WEB"; chmod 755 "$WEB"
CF=/etc/caddy/Caddyfile
if grep -q "^$DOMAIN" "$CF"; then echo "$DOMAIN is already in the Caddyfile - nothing changed."; exit 0; fi
cp "$CF" "$CF.bak-web-$(date +%Y%m%d%H%M)"
cat >> "$CF" <<EOF

$DOMAIN {
	encode gzip
	request_body {
		max_size 20MB
	}
	header {
		X-Content-Type-Options nosniff
		X-Frame-Options DENY
		Referrer-Policy same-origin
		-Server
	}
	# Odoo's remote interface only - nothing else of Odoo is reachable through this address
	handle /jsonrpc {
		reverse_proxy $ODOO {
			header_up Host {upstream_hostport}
		}
	}
	handle {
		root * $WEB
		header Cache-Control "no-cache"
		try_files {path} /index.html
		file_server
	}
}
EOF
if caddy validate --config "$CF" --adapter caddyfile >/dev/null 2>&1; then
  systemctl reload caddy && echo "Done: https://$DOMAIN (needs DNS: A record 'inventory' -> this server's IP)"
else
  echo "Caddy config check failed - restoring the old Caddyfile"; cp "$(ls -t $CF.bak-web-* | head -1)" "$CF"; exit 1
fi
