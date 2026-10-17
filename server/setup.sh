#!/bin/sh
# 一键部署（新用户唯一入口）：
#   ./setup.sh <域名> <学号>
# 前提：装好 Docker + 域名 A 记录已指到本机（80/443/8443 放行）+ NTP（chrony）。
# 服务端镜像从 Docker Hub 拉取（clapecho233/bugaoshanswift），无需本机编译。
# KEK 留空可自动生成；学号必须配置，设备凭证在首次认证后协商。
set -eu
cd "$(dirname "$0")"
DOMAIN="${1:?用法: setup.sh <域名>（如 guardian.example.com，A 记录已指到本机）}"

# 1. .env（已有配置保留；密钥留空 = 首启自动生成）
if [ ! -f .env ]; then
	cp .env.example .env
fi
sed -i.bak "s|^GUARDIAN_DOMAIN=.*|GUARDIAN_DOMAIN=$DOMAIN|" .env && rm -f .env.bak
STUDENT_ID="${2:-${GUARDIAN_STUDENT_ID:-}}"
if [ -z "$STUDENT_ID" ]; then
	STUDENT_ID="$(sed -n 's/^GUARDIAN_STUDENT_ID=//p' .env | head -n 1)"
fi
case "$STUDENT_ID" in
	''|*[!a-zA-Z0-9_-]*)
		echo "✗ 请用 setup.sh <域名> <学号>，或在 .env 中配置 GUARDIAN_STUDENT_ID。"
		exit 1 ;;
esac
if grep -q '^GUARDIAN_STUDENT_ID=' .env; then
	sed -i.bak "s|^GUARDIAN_STUDENT_ID=.*|GUARDIAN_STUDENT_ID=$STUDENT_ID|" .env && rm -f .env.bak
else
	printf '\nGUARDIAN_STUDENT_ID=%s\n' "$STUDENT_ID" >> .env
fi
# compose 的进程环境优先于 .env，保持本次参数和实际启动配置一致。
export GUARDIAN_STUDENT_ID="$STUDENT_ID"
export GUARDIAN_DOMAIN="$DOMAIN"
echo "▸ 域名：$DOMAIN"

# 2. 起服务（镜像来自 Docker Hub；caddy 自动签 Let's Encrypt 证书）
docker compose pull guardian
docker compose up -d

# 3. 等健康检查通过后输出连接信息
echo "▸ 等待服务就绪（含证书签发，最多 90s）…"
i=0
until curl -sf -m 5 "https://$DOMAIN/v1/health" >/dev/null 2>&1 || [ "$i" -ge 45 ]; do
	i=$((i + 1)); sleep 2
done
if ! curl -sf -m 5 "https://$DOMAIN/v1/health" >/dev/null; then
	echo "✗ 健康检查未通过。排查：域名 A 记录 / 安全组 80、443 / docker compose logs caddy"
	exit 1
fi
echo "✅ 服务已就绪：https://$DOMAIN/v1/health"
echo
echo "═══ 守护连接信息 ═══"
echo "  服务器地址： $DOMAIN"
echo "  允许学号： $STUDENT_ID"
echo "  使用支持密钥协商的客户端连接；旧版令牌客户端不兼容。"
echo
echo "数据全在 ./data/（数据库/密钥/样本）与 ./caddy-data/（证书）——备份这两个目录即可整体迁移。"
