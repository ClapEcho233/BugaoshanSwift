#!/bin/sh
# 一键部署（新用户唯一入口）：
#   ./setup.sh <域名>
# 前提：装好 Docker + 域名 A 记录已指到本机（80/443/8443 放行）+ NTP（chrony）。
# 服务端镜像从 Docker Hub 拉取（clapecho233/bugaoshanswift），无需本机编译。
# 密钥零配置：KEK/配对令牌留空，首启自动生成并持久化到数据卷（guardian.env）。
set -eu
cd "$(dirname "$0")"
DOMAIN="${1:?用法: setup.sh <域名>（如 guardian.example.com，A 记录已指到本机）}"

# 1. .env（已存在则只更新域名；密钥留空 = 首启自动生成）
if [ ! -f .env ]; then
	cp .env.example .env
fi
sed -i.bak "s|^GUARDIAN_DOMAIN=.*|GUARDIAN_DOMAIN=$DOMAIN|" .env && rm -f .env.bak
echo "▸ 域名：$DOMAIN"

# 2. 起服务（镜像来自 Docker Hub；caddy 自动签 Let's Encrypt 证书）
docker compose pull guardian
docker compose up -d

# 3. 等健康检查通过后输出 App 配对信息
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
echo "═══ App 连接信息（我的 → 软件设置 → 服务 → 电费守护）═══"
echo "  服务器地址： $DOMAIN"
echo "  配对令牌： $(docker compose exec -T guardian /app/guardian admin token | grep -o '：.*' | cut -c3-)"
echo
echo "数据全在 ./data/（数据库/密钥/样本）与 ./caddy-data/（证书）——备份这两个目录即可整体迁移。"
