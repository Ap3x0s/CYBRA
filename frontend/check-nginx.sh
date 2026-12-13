#!/bin/sh
# Общие проверки конфигурации для GitHub Actions и GitLab CI.
set -eu
cd "$(dirname "$0")"

require_directive() {
    if ! awk -v expected="$2" '
        { sub(/#.*/, ""); sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "") }
        $0 == expected { found = 1 }
        END { exit !found }
    ' "$1"; then
        echo "FAIL $1: $2" >&2
        exit 1
    fi
}

require_directive nginx.conf 'listen 8080;'
require_directive templates/tls.conf 'listen 443 ssl;'
for server in nginx.conf templates/tls.conf; do
    require_directive "$server" 'include /etc/nginx/snippets/server-common.conf;'
done
common=snippets/server-common.conf
require_directive "$common" 'proxy_pass http://$backend_upstream;'
require_directive "$common" 'try_files $uri $uri/ /index.html;'
require_directive "$common" 'resolver 127.0.0.11 valid=10s ipv6=off;'

for file in nginx.conf snippets/*.conf templates/*.conf; do
    awk '
        { sub(/#.*/, ""); depth += gsub(/[{]/, ""); depth -= gsub(/[}]/, "") }
        depth < 0 { exit 1 }
        END { if (depth != 0) exit 1 }
    ' "$file" || { echo "FAIL $file: несбалансированные скобки" >&2; exit 1; }
done
echo "nginx: директивы HTTP, TLS и общих файлов проверены"
