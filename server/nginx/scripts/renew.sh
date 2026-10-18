#!/bin/sh
set -eu
umask 077
if [ -f /acme/.needs-lego-migration ]; then
    printf 'Y\n' | lego migrate --path /acme
    rm /acme/.needs-lego-migration
fi
run_cycle() {
    for name in "$DOMAIN" "$ECH_PUBLIC_NAME"; do
        # lego 5 的 run 同时负责首次签发和到期检查。
        lego run --path /acme --email "${ACME_EMAIL:-}" \
            --account-id "${ACME_EMAIL:-noemail@example.com}" --dns cloudflare \
            --dns.resolvers 223.5.5.5:53 --dns.propagation.disable-rns --domains "$name" \
            --renew-days 30 --accept-tos || return 1
        openssl x509 -in "/acme/certificates/$name.crt" -checkend 86400 -noout || return 1
        cert_public="$(openssl x509 -in "/acme/certificates/$name.crt" -pubkey -noout | sha256sum)"
        key_public="$(openssl pkey -in "/acme/certificates/$name.key" -pubout | sha256sum)"
        [ "$cert_public" = "$key_public" ] || return 1
        for ext in crt key; do
            cp "/acme/certificates/$name.$ext" "/certs/$name.$ext.next"
            chmod 600 "/certs/$name.$ext.next"
            mv "/certs/$name.$ext.next" "/certs/$name.$ext"
        done
    done
    python3 /scripts/manage-ech.py || return 1
    date -u +%s > /acme/last-success
    # 内容摘要不含密钥，仅用于检测实际文件变化。
    sha256sum /certs/*.crt /certs/*.key /ech/*.pem > /certs/reload.next
    mv /certs/reload.next /certs/reload
}
if [ "${1:-}" = --once ]; then
    run_cycle
    exit $?
fi
while :; do
    if run_cycle; then
        sleep 43200 & wait $!
    else
        echo '证书或 ECH 更新失败，保留现有文件，1 小时后重试。' >&2
        sleep 3600 & wait $!
    fi
done
