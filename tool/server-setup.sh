#!/usr/bin/env bash
# One-time setup of the Inventory update site on the Oracle server (hazkart).
#   sudo bash server-setup.sh
# - folder /var/www/inventory served by Caddy at https://updates.carawan.org
# - Linux user "inventory-deploy" that GitHub may ONLY copy files into that folder (rrsync)
# - creates the 3 company keys (deploy SSH key, update-signing key, Android signing key)
#   in /root/inventory-keys and prints what to paste into GitHub -> Settings -> Secrets.
# Touches nothing of hazkart-licence. Safe to run again (keeps existing keys).
set -euo pipefail
DOMAIN=updates.carawan.org
SSH_HOST=hazkart.carawan.org
WEB=/var/www/inventory
U=inventory-deploy
K=/root/inventory-keys

[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
command -v rsync >/dev/null && command -v openssl >/dev/null || { apt-get update -qq; apt-get install -y -qq rsync openssl; }
RR=$(command -v rrsync || true)
if [ -z "$RR" ]; then
  for f in /usr/share/doc/rsync/scripts/rrsync /usr/share/doc/rsync/scripts/rrsync.gz; do
    [ -f "$f" ] && { if [[ $f == *.gz ]]; then zcat "$f" > /usr/local/bin/rrsync; else cp "$f" /usr/local/bin/rrsync; fi; chmod 755 /usr/local/bin/rrsync; RR=/usr/local/bin/rrsync; break; }
  done
fi
[ -n "$RR" ] || { echo "rrsync not found"; exit 1; }

# 1. user + web folder
id "$U" >/dev/null 2>&1 || useradd --system --create-home --home-dir /home/$U --shell /bin/sh "$U"
mkdir -p "$WEB/windows" "$WEB/android"
chown -R "$U:$U" "$WEB"; chmod 755 /var/www "$WEB" "$WEB/windows" "$WEB/android"
[ -f "$WEB/index.html" ] || { echo '<!DOCTYPE html><title>Carawan Inventory</title><p>Carawan Inventory - first version not published yet.</p>' > "$WEB/index.html"; chown "$U:$U" "$WEB/index.html"; }

# 2. keys (only created once)
install -d -m 700 "$K"
[ -f "$K/deploy_key" ] || ssh-keygen -q -t ed25519 -N "" -C "github-inventory-deploy" -f "$K/deploy_key"
[ -f "$K/update_sign.pem" ] || openssl genpkey -algorithm ed25519 -out "$K/update_sign.pem"
if [ ! -f "$K/android_upload.p12" ]; then
  openssl rand -hex 16 > "$K/android_password.txt"
  openssl req -x509 -newkey rsa:2048 -nodes -days 10000 -subj "/CN=Al Carawan Bakery and Sweets LLC/O=Carawan/C=AE" \
    -keyout "$K/android_key.pem" -out "$K/android_cert.pem" 2>/dev/null
  openssl pkcs12 -export -name upload -inkey "$K/android_key.pem" -in "$K/android_cert.pem" \
    -passout "pass:$(cat "$K/android_password.txt")" -out "$K/android_upload.p12"
  rm -f "$K/android_key.pem"
fi
chmod 600 "$K"/*

# 3. GitHub may only copy files into $WEB
install -d -m 700 -o "$U" -g "$U" /home/$U/.ssh
echo "restrict,command=\"$RR $WEB\" $(cat "$K/deploy_key.pub")" > /home/$U/.ssh/authorized_keys
chown "$U:$U" /home/$U/.ssh/authorized_keys; chmod 600 /home/$U/.ssh/authorized_keys

# 4. Caddy site (added once; the hazkart block is not touched)
CF=/etc/caddy/Caddyfile
if ! grep -q "^$DOMAIN" "$CF"; then
  cp "$CF" "$CF.bak-inventory-$(date +%Y%m%d%H%M)"
  cat >> "$CF" <<EOF

$DOMAIN {
	root * $WEB
	encode gzip
	header /*/latest.json Cache-Control "no-cache"
	header X-Content-Type-Options nosniff
	file_server
}
EOF
  if caddy validate --config "$CF" --adapter caddyfile >/dev/null 2>&1; then
    systemctl reload caddy
  else
    echo "Caddy config check failed - restoring the old Caddyfile"; cp "$(ls -t $CF.bak-inventory-* | head -1)" "$CF"; exit 1
  fi
fi

# 5. what to paste into GitHub
S="$K/GITHUB-SECRETS.txt"
{
  echo "GitHub -> haseebhaz/inventory-flutter -> Settings -> Secrets and variables -> Actions -> New repository secret"
  echo "Create these 6 secrets (name = exactly as written, value = everything between the lines):"
  sec() { echo; echo "===== $1 ====="; echo "$2"; echo "===== end of $1 ====="; }
  sec DEPLOY_SSH_KEY "$(cat "$K/deploy_key")"
  sec DEPLOY_KNOWN_HOSTS "$SSH_HOST $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)"
  sec UPDATE_SIGN_KEY "$(cat "$K/update_sign.pem")"
  sec UPDATE_PUBKEY "$(openssl pkey -in "$K/update_sign.pem" -pubout -outform DER | tail -c 32 | base64 -w0)"
  sec ANDROID_KEYSTORE_B64 "$(base64 -w0 "$K/android_upload.p12")"
  sec ANDROID_KEYSTORE_PASSWORD "$(cat "$K/android_password.txt")"
} > "$S"
chmod 600 "$S"
echo
echo "Done. Update site: https://$DOMAIN  (needs DNS: A record 'updates' -> this server's IP)"
echo "Secrets for GitHub are in $S  - show them with:  sudo cat $S"
echo "After adding them to GitHub, back up $K to a USB stick, then remove it from the server:  sudo rm -rf $K"
