#!/bin/sh
# 用法：./setup.sh <守护域名> <ECH 公开域名> [证书联系邮箱]
set -eu
cd "$(dirname "$0")"
umask 077
DOMAIN="${1:?请提供守护域名}"
ECH_PUBLIC_NAME="${2:?请提供 ECH 公开域名}"
ACME_EMAIL="${3:-${ACME_EMAIL:-}}"
for name in "$DOMAIN" "$ECH_PUBLIC_NAME"; do
    case "$name" in
        ''|*[!a-zA-Z0-9.-]*|-*|.*|*..*|*.) echo '域名格式无效' >&2; exit 1 ;;
    esac
done
case "$ACME_EMAIL" in
    *[!a-zA-Z0-9._%+@-]*) echo '邮箱格式无效' >&2; exit 1 ;;
esac
mkdir -p acme certs ech secrets
chmod 700 acme certs ech secrets
test -s secrets/cloudflare_dns_api_token || { echo '请先放好 secrets/cloudflare_dns_api_token' >&2; exit 1; }
chmod 600 secrets/cloudflare_dns_api_token
if [ ! -e .env ]; then
    printf 'DOMAIN=%s\nECH_PUBLIC_NAME=%s\nHTTPS_PORT=1896\nACME_EMAIL=%s\n' "$DOMAIN" "$ECH_PUBLIC_NAME" "$ACME_EMAIL" > .env
else
    echo '保留现有 .env，请核对其域名与 HTTPS_PORT。'
fi
docker network inspect guardian_proxy >/dev/null 2>&1 || docker network create guardian_proxy >/dev/null
docker compose config --quiet
docker compose pull
# 首次准备期间不提前发布 HTTPS 记录，先完成证书与本机 TLS 验证。
docker compose run --rm -e ECH_PUBLISH=0 cert-renewer --once
docker compose up -d nginx
docker compose exec -T nginx nginx -t
docker compose run --rm cert-renewer --once
docker compose up -d cert-renewer
echo 'NGINX 已启动；请从外网验证证书、健康接口及实际 ECH 握手后再切换公网端口。'
