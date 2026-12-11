#!/usr/bin/env bash
# Refreshes the bundled Proton VPN WireGuard directory:
#   assets/proton/proton_locations.json
#
# Source: Gluetun's community catalog (MIT), which mirrors Proton's own
# /vpn/logicals. Every entry carries only public facts — hostname, country,
# city and the server's WireGuard public key — never a key or an account.
#
# The app refreshes this list over the network (Exit locations → Proton →
# Update) and falls back to this file when the fetch fails or the device is
# offline, so a stale catalog never leaves the tab empty.
set -euo pipefail
cd "$(dirname "$0")"

URL=https://raw.githubusercontent.com/qdm12/gluetun-servers/main/pkg/servers/protonvpn.json
OUT=../assets/proton/proton_locations.json

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
curl -fsSL --retry 3 -o "$tmp" "$URL"

mkdir -p "$(dirname "$OUT")"
python3 - "$tmp" "$OUT" <<'PY'
import json, sys

source, out = sys.argv[1], sys.argv[2]
data = json.load(open(source))
if not isinstance(data, dict) or not isinstance(data.get('servers'), list):
    raise SystemExit('Unexpected Proton catalog')

seen, servers = set(), []
for entry in data['servers']:
    if entry.get('vpn') != 'wireguard':
        continue
    host = (entry.get('hostname') or '').strip()
    key = (entry.get('wgpubkey') or '').strip()
    country = (entry.get('country') or '').strip()
    if not host or not key or not country or host in seen:
        continue
    seen.add(host)
    servers.append({
        'vpn': 'wireguard',
        'country': country,
        'city': (entry.get('city') or '').strip(),
        'server_name': (entry.get('server_name') or '').strip(),
        'hostname': host,
        'wgpubkey': key,
        'secure_core': bool(entry.get('secure_core')),
        'port_forward': bool(entry.get('port_forward')),
    })

servers.sort(key=lambda s: (s['country'], s['city'], s['server_name']))
json.dump({'version': 1, 'servers': servers}, open(out, 'w'), ensure_ascii=False, separators=(',', ':'))
countries = len({s['country'] for s in servers})
cities = len({(s['country'], s['city']) for s in servers})
print(f'{out}: {len(servers)} WireGuard servers, {countries} countries, {cities} cities')
PY
