#!/bin/sh
# 一键部署（新用户唯一入口）：
#   ./setup.sh <域名>
# 前提：本机装好 Docker + 域名 A 记录已指到本机（80/443 安全组放行）。
# 密钥零配置：KEK/配对令牌留空，首启自动生成并持久化到数据卷（guardian.env）。
set -eu
cd "$(dirname "$0")"
DOMAIN="${1:?用法: setup.sh <域名>（如 guardian.example.com，A 记录已指到本机）}"

# 1. 服务端二进制（缺则用 golang 容器交叉编译；
#    ≤1GB 小内存 VPS 建议在自己电脑上编译后把 guardian-linux 放进本目录）
if [ ! -f guardian-linux ]; then
	echo "▸ 容器内交叉编译 guardian-linux（小内存机器可能较慢/OOM，可改为本机编译）"
	docker run --rm -v "$(dirname "$PWD")":/src -w /src \
		-e GOOS=linux -e GOARCH=amd64 -e CGO_ENABLED=0 \
		-e GOPROXY=https://goproxy.cn,direct \
		golang:1.26-alpine \
		go build -ldflags="-s -w" -o deploy/guardian-linux ./cmd/guardian
fi

# 2. .env（已存在则只更新域名；密钥留空 = 首启自动生成）
if [ ! -f .env ]; then
	cp .env.example .env
fi
sed -i.bak "s|^GUARDIAN_DOMAIN=.*|GUARDIAN_DOMAIN=$DOMAIN|" .env && rm -f .env.bak
echo "▸ 域名：$DOMAIN"

# 3. 起服务（caddy 自动签 Let's Encrypt 证书）
docker compose up -d --build

# 4. 等健康检查通过后输出 App 配对信息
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
echo "凭据加密密钥（KEK）已自动生成于数据卷（guardian.env），备份服务器时连同数据卷一起备份。"
