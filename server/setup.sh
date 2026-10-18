#!/bin/sh
# 在 ~/docker/guardian 中部署 HTTP 守护服务。
# 用法：./setup.sh <学号>。已有 .env 时可省略，原加密密钥保持不变。
set -eu
cd "$(dirname "$0")"
umask 077
if [ ! -f .env ]; then
	cp .env.example .env
fi
STUDENT_ID="${1:-${GUARDIAN_STUDENT_ID:-}}"
if [ -z "$STUDENT_ID" ]; then
	STUDENT_ID="$(sed -n 's/^GUARDIAN_STUDENT_ID=//p' .env | head -n 1)"
fi
case "$STUDENT_ID" in
	''|*[!a-zA-Z0-9_-]*)
		echo "✗ 请用 setup.sh <学号>，或在 .env 中配置 GUARDIAN_STUDENT_ID。"
		exit 1 ;;
esac
if grep -q '^GUARDIAN_STUDENT_ID=' .env; then
	sed -i.bak "s|^GUARDIAN_STUDENT_ID=.*|GUARDIAN_STUDENT_ID=$STUDENT_ID|" .env
	rm -f .env.bak
else
	printf '\nGUARDIAN_STUDENT_ID=%s\n' "$STUDENT_ID" >> .env
fi
export GUARDIAN_STUDENT_ID="$STUDENT_ID"
docker compose config --quiet
docker compose pull guardian
docker compose up -d --build

echo "▸ 等待 HTTP 服务就绪…"
i=0
until docker compose exec -T guardian /app/guardian admin healthcheck >/dev/null 2>&1 || [ "$i" -ge 30 ]; do
	i=$((i + 1)); sleep 2
done
if ! docker compose exec -T guardian /app/guardian admin healthcheck; then
	echo "✗ 健康检查未通过，请查看 docker compose logs guardian。"
	exit 1
fi
echo
echo "✅ 守护 HTTP 已就绪：监听端口 1896；允许学号：$STUDENT_ID"
echo "本机检查：curl -f http://127.0.0.1:1896/v1/health"
echo "HTTP 地址：http://<服务器 IP>:1896"
echo "备份 ./data 和 .env；密钥丢失后原凭据无法恢复。"
