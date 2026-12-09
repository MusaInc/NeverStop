#!/usr/bin/env bash
# Publishes the NEVER STOP privacy policy at https://musastudios.co.uk/privacy/neverstop
# the same way as the other Musa Studios apps (static file + Caddy route).
# Needs sudo (root-owned /srv/musa-builds/privacy and /etc/caddy). Owner-run.
set -euo pipefail
cd "$(dirname "$0")/.."
sudo install -m 644 store/privacy-neverstop.html /srv/musa-builds/privacy/neverstop.html
if ! grep -q "handle /privacy/neverstop" /etc/caddy/Caddyfile; then
  sudo cp /etc/caddy/Caddyfile "/etc/caddy/Caddyfile.bak.$(date +%Y%m%d%H%M%S)"
  # Insert next to the CitySwing route (same block shape).
  sudo python3 - <<'PY'
p = "/etc/caddy/Caddyfile"
s = open(p).read()
anchor = "                handle /privacy/cityswing {"
block = ("                handle /privacy/neverstop {\n"
         "                        root * /srv/musa-builds\n"
         "                        rewrite * /privacy/neverstop.html\n"
         "                        file_server\n"
         "                }\n\n")
assert anchor in s, "CitySwing privacy route not found"
open(p, "w").write(s.replace(anchor, block + anchor, 1))
PY
  sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
  sudo systemctl reload caddy
fi
curl -s -o /dev/null -w "privacy/neverstop -> HTTP %{http_code}\n" https://musastudios.co.uk/privacy/neverstop
