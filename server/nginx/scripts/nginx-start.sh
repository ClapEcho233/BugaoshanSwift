#!/bin/sh
set -eu
envsubst '${DOMAIN} ${ECH_PUBLIC_NAME}' < /etc/nginx/guardian.conf.template > /etc/nginx/conf.d/guardian.conf
nginx -t
# 证书发布者完成全部文件替换后才更新标记；无需 Docker socket 或共享 PID。
(
    last="$(cat /certs/reload 2>/dev/null || true)"
    while sleep 30; do
        next="$(cat /certs/reload 2>/dev/null || true)"
        if [ "$next" != "$last" ] && nginx -t; then
            nginx -s reload && last="$next"
        fi
    done
) &
exec nginx -g 'daemon off;'
