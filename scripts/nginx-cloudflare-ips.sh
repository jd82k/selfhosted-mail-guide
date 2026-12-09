#!/bin/sh
# Make two files from Cloudflare's published IP ranges, then test and reload nginx:
#   /etc/nginx/conf.d/cloudflare-geo.conf      ($is_cloudflare, for snippets/cloudflare-only.conf)
#   /etc/nginx/snippets/cloudflare-realip.conf (set_real_ip_from, for the visitor's real IP)
# Run weekly by nginx-cloudflare-ips.timer; you can also run it by hand.
# If nginx -t fails, the old files are put back.
set -eu
GEO=/etc/nginx/conf.d/cloudflare-geo.conf
REALIP=/etc/nginx/snippets/cloudflare-realip.conf

V4=$(curl -fsS --max-time 20 https://www.cloudflare.com/ips-v4)
V6=$(curl -fsS --max-time 20 https://www.cloudflare.com/ips-v6)
NETS=$(printf '%s\n%s\n' "$V4" "$V6" | tr -d '\r' | grep -E '^[0-9a-fA-F:.]+/[0-9]+$' || true)
COUNT=$(printf '%s\n' "$NETS" | grep -c . || true)
if [ "$COUNT" -lt 10 ]; then
    echo "Got only $COUNT ranges, something is wrong; nothing changed" >&2
    exit 1
fi

[ -f "$GEO" ] && cp -p "$GEO" "$GEO.bak"
[ -f "$REALIP" ] && cp -p "$REALIP" "$REALIP.bak"
STAMP=$(date -u +%Y-%m-%d)

{
    echo "# Made by nginx-cloudflare-ips ($STAMP). Don't edit; run nginx-cloudflare-ips to update."
    echo '# $realip_remote_addr is the address before realip rewrites it, so X-Forwarded-For cannot fake it'
    echo 'geo $realip_remote_addr $is_cloudflare {'
    echo '    default 0;'
    printf '%s\n' "$NETS" | sed 's/^/    /; s/$/ 1;/'
    echo '}'
} > "$GEO"

{
    echo "# Made by nginx-cloudflare-ips ($STAMP). Don't edit; run nginx-cloudflare-ips to update."
    echo '# Trust X-Forwarded-For only from Cloudflare; take the rightmost address that is not Cloudflare'
    echo 'real_ip_header X-Forwarded-For;'
    echo 'real_ip_recursive on;'
    printf '%s\n' "$NETS" | sed 's/^/set_real_ip_from /; s/$/;/'
} > "$REALIP"

if nginx -t 2>/dev/null; then
    systemctl reload nginx
    rm -f "$GEO.bak" "$REALIP.bak"
    echo "Updated $COUNT ranges and reloaded nginx"
else
    [ -f "$GEO.bak" ] && mv "$GEO.bak" "$GEO"
    [ -f "$REALIP.bak" ] && mv "$REALIP.bak" "$REALIP"
    nginx -t
    echo "nginx -t failed, old files put back" >&2
    exit 1
fi
