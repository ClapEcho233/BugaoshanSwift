#!/bin/sh
# 每日数据库备份：VACUUM INTO 一致快照 + 保留 7 天。
# 另需离线保留 .env 与 data/guardian.env（原 KEK），否则无法恢复加密凭据。
# crontab 示例（服务器上）：
#   0 4 * * * /root/docker/guardian/backup.sh >> /var/log/guardian-backup.log 2>&1
set -eu
cd "$(dirname "$0")"

BACKUP_DIR="${GUARDIAN_BACKUP_DIR:-./backups}"
TS=$(date +%Y%m%d-%H%M%S)
DEST="$BACKUP_DIR/guardian-$TS.db"
mkdir -p "$BACKUP_DIR"

# 容器内执行备份（WAL 安全，无需停服）
docker compose exec -T guardian /app/guardian admin backup /data/backup-$TS.db
docker compose cp guardian:/data/backup-$TS.db "$DEST"
docker compose exec -T guardian rm /data/backup-$TS.db

echo "已备份: $DEST ($(du -h "$DEST" | cut -f1))"

# 保留 7 天
find "$BACKUP_DIR" -name 'guardian-*.db' -mtime +7 -delete

# 恢复方法（见 README「备份与恢复」）：
#   docker compose down
#   cp backups/guardian-XXXX.db volumes 数据卷里的 guardian.db
#   docker compose up -d
