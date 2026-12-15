#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

nginx_site=/etc/nginx/conf.d/niuma-updates.conf
nginx_snippet=/etc/nginx/snippets/niuma-update-push.conf
config=/etc/niuma-update-push/niuma-update-push.env

exec 9>/run/lock/niuma-update-push-install.lock
flock -x 9
nginx -t
test -f "$nginx_site"

install -d -m 0755 /opt/niuma-update-push
install -d -m 0700 /etc/niuma-update-push
if [[ ! -e "$config" ]]; then
    secret="$(openssl rand -hex 32)"
    temp_config="$(mktemp /etc/niuma-update-push/.env.XXXXXX)"
    chmod 0600 "$temp_config"
    sed "s/^NIUMA_UPDATE_PUSH_SECRET=$/NIUMA_UPDATE_PUSH_SECRET=$secret/" niuma-update-push.env.example >"$temp_config"
    mv "$temp_config" "$config"
fi
install -m 0644 service.py /opt/niuma-update-push/service.py
install -m 0644 niuma-update-push.service /etc/systemd/system/niuma-update-push.service
systemctl daemon-reload
systemctl enable niuma-update-push.service
systemctl restart niuma-update-push.service
curl -fsS --retry 4 --retry-connrefused --max-time 5 http://127.0.0.1:18793/niuma-updates/push-health

backup="$(mktemp -d)"
trap 'rm -rf -- "$backup"' EXIT
cp -p -- "$nginx_site" "$backup/site"
if [[ -f "$nginx_snippet" ]]; then
    cp -p -- "$nginx_snippet" "$backup/snippet"
fi

configure_nginx() {
    install -m 0644 niuma-update-push.nginx.conf "$nginx_snippet" &&
    python3 - "$nginx_site" "$nginx_snippet" <<'PY'
from pathlib import Path
import sys

site = Path(sys.argv[1])
include = f"    include {sys.argv[2]};\n"
anchor = "    autoindex off;\n"
content = site.read_text()
if include not in content:
    if content.count(anchor) != 1:
        raise SystemExit("Cannot locate insertion point in the Nginx HTTPS site")
    site.write_text(content.replace(anchor, anchor + include))
PY
}

if ! configure_nginx || ! nginx -t || ! systemctl reload nginx; then
    cp -p -- "$backup/site" "$nginx_site"
    if [[ -f "$backup/snippet" ]]; then
        cp -p -- "$backup/snippet" "$nginx_snippet"
    else
        rm -f -- "$nginx_snippet"
    fi
    exit 1
fi
