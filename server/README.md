# Guardian 服务端（电费守护 / 创高守护 · 自建）

**非官方服务**：App 不预置任何服务器地址。这是给用户自己部署的增强后端——
定时电费查询守护（默认每小时整点一轮；自定义 `GUARDIAN_POLL_INTERVAL` 按间隔网格对齐，如 10m 落在每小时的 6 等分点）+ 低额 APNs 推送 + 不缺天的趋势样本。
创高守护支持独立账号登录、KML / GPX 路线、手动校园跑模拟与北京时间定时（默认关闭）、任务恢复及入库核对。
iOS 端入口为「校园 → 学业 → 校园跑」，使用说明与完整接口见 [创高守护后端](../docs/chingao-guardian.md)。
**单学号、多设备模式**：环境变量 `GUARDIAN_STUDENT_ID` 指定唯一允许连接的学号；首次验证统一认证密码后，按设备通过 P-256 ECDH/HKDF 协商独立访问凭证，
无注册/邀请/多用户体系。使用者接入指南见 `../docs/guardian-user-guide.md`，
设计方案见 `../docs/server-design.md`（单一事实来源）。

> 2026-10-17 起改为学号验证 + 设备密钥协商，Swift 客户端已同步适配；旧静态令牌客户端不兼容，新版客户端也连不上旧版服务端，升级线上服务需与客户端发布同步。协议与多设备规则见 [设备认证协议](../docs/guardian-auth.md)。

## 结构

```
server/
├── cmd/guardian/       服务入口（serve / kek / admin audit|backup|healthcheck）
├── internal/
│   ├── gmsm/           SM2/SM3（自 dart_sm→Swift→Go 逐行移植，测试向量与 App 侧一致）
│   ├── httpclient/     CookieClient 移植（per-host jar、手动重定向≤10跳、敏感头剥离）
│   ├── scu/            统一身份认证登录链（captcha→OCR→sm2_key→rest_token→session/save）
│   ├── wfw/            微服务预热（get-info 匿名链路）
│   ├── payapp/         缴费平台 SSO 中继 + 电费查询 + 会话失效识别
│   ├── chingao/        创高登录 / 签名 / 轨迹 / 传感器 / 运动接口
│   ├── chingaoguard/   创高任务、北京时间定时、持久化恢复与入库核对
│   ├── ocr/            OCR sidecar 客户端
│   ├── config/         环境变量配置
│   ├── cryptoutil/     信封加密（AES-256-GCM + KEK）/ 协商凭证摘要
│   ├── store/          SQLite（modernc 纯 Go，样本表与客户端 balance_records 同构）
│   ├── guardian/       电费调度引擎（间隔网格对齐 + 指数退避 + 滞回告警）
│   └── api/            HTTP API v1（首次认证、密钥协商、设备凭证认证）
├── ocr-sidecar/        Python FastAPI + ddddocr（验证码识别，py3.10–3.12）
├── docker-compose.yml  守护 HTTP 服务（默认 :1896）与 OCR
├── Dockerfile          服务端镜像构建（发布到 clapecho233/bugaoshanswift）
├── setup.sh            一键部署入口；backup.sh 每日备份
└── .env.example        配置样例（学号必填，KEK 可自动生成）
```

## 本机开发

```bash
go test ./...                       # 全部单测（无需网络/凭据）
go run ./cmd/probe                  # M0 探测 CLI（真实账号验证登录/查询链）
cd ocr-sidecar && uvicorn app:app   # OCR sidecar（先 pip install -r requirements.txt）
```

## 部署（Docker Compose）

服务器需安装 Docker（含 Compose）和 Git。Guardian 从 Docker Hub 拉取已发布镜像，
OCR sidecar 首次启动时由 Compose 构建。默认提供 HTTP `:1896`，OCR 仅供容器内部访问。

```bash
git clone https://github.com/ClapEcho233/BugaoshanSwift.git
mkdir -p ~/docker/guardian
cp -R BugaoshanSwift/server/. ~/docker/guardian/
cd ~/docker/guardian
./setup.sh 你的学号

# 验证 HTTP 连接
curl -f http://127.0.0.1:1896/v1/health
```

脚本创建 `.env`、写入允许连接的学号、启动服务并检查健康状态；已有 `.env` 和数据会保留。
加密主密钥未配置时，首次启动自动生成并保存到 `data/guardian.env`。
也可手动复制 `.env.example` 为 `.env`，填写 `GUARDIAN_STUDENT_ID` 后运行
`docker compose pull guardian && docker compose up -d --build`。

健康接口返回 `{"ok":true,...}` 即部署成功；其他机器可用 `http://服务器IP:1896/v1/health` 检查连通性，
按需在防火墙允许 TCP 1896。HTTP 不加密传输，涉及密码和设备凭证的请求应在可信网络中使用。

常用配置见 `.env.example`：`GUARDIAN_STUDENT_ID` 必填；`GUARDIAN_IMAGE` 可固定镜像版本，
`GUARDIAN_POLL_INTERVAL` 调整采样间隔。持久化数据位于 `data/`，升级时保留该目录和 `.env`。

### 服务端发布流程（修改代码后）

镜像走 Docker Hub（`clapecho233/bugaoshanswift`），服务器不再本地编译：

```bash
# 本机（Mac 是 arm64，必须 --platform linux/amd64；Dockerfile 内置 goproxy.cn）
cd server && go test ./...
docker buildx build --platform linux/amd64 -f Dockerfile \
  -t clapecho233/bugaoshanswift:latest -t clapecho233/bugaoshanswift:<版本号> --push .

# 服务器
cd ~/docker/guardian && docker compose pull guardian && docker compose up -d
```

### App 端接入

接入流程：检查当前登录学号 → 上传统一认证密码（本机保存的或手输）及临时公钥 → 协商独立设备凭证 → 后续仅使用设备凭证（到期前 14 天内用保存的密码自动续期）。房间配置与 APNs 接口保持原行为，全部需要协商凭证。完整字段与客户端行为见 [设备认证协议](../docs/guardian-auth.md)。

### APNs 推送（可选，但推荐）

1. Apple Developer → Keys 生成 APNs p8 密钥，记下 Key ID 与 Team ID
2. p8 文件放服务器（如 `/opt/secrets/AuthKey_XXXX.p8`），`.env` 填：
   `GUARDIAN_APNS_KEY_PATH=/opt/secrets/AuthKey_XXXX.p8`、`GUARDIAN_APNS_KEY_ID`、`GUARDIAN_APNS_TEAM_ID`、
   `GUARDIAN_APNS_TOPIC=io.github.ClapEcho233.BugaoshanSwift`
3. `docker compose up -d` 重启
4. 开发调试（Xcode 直装版）topic 需临时加 `.dev` 后缀；TestFlight/App Store 版用裸 Bundle ID

### 备份与恢复

```bash
# 每日备份（VACUUM INTO 一致快照，无需停服；保留 7 天）
./backup.sh
# crontab: 0 4 * * * cd /root/docker/guardian && ./backup.sh

# 恢复：
docker compose down
cp backups/guardian-XXXX.db data/guardian.db
rm -f data/guardian.db-wal data/guardian.db-shm
docker compose up -d
```

数据库快照不包含密钥：必须另存 `.env` 和 `data/guardian.env` 中的原 KEK。
完整迁移时先停止旧实例，再整体复制 `data/`、`.env` 和必要的 APNs 文件；
核对归档 SHA-256、SQLite `integrity_check`、各表行数及原密钥后，才能在新机启动并清理旧服务。
不要同时启动两台守护调度器。启动前核对创高配置的定时开关与未结束任务，避免迁移触发真实运动提交。

### 监控

- `GET /v1/health`：可用性探针（uptime-kuma/任意拨测可接，建议 1 分钟间隔）
- `docker compose ps`：容器 healthcheck（60s 间隔）
- `docker compose exec guardian /app/guardian admin audit 50`：认证/告警/凭据审计
- `docker compose logs -f guardian`：轮询与推送日志（推送未配置 APNs 时以 `[push:log]` 输出）

### 运维要点

- **KEK 轮换**：新 KEK 生成后需写迁移脚本重封所有 credentials（`cryptoutil.RotateEnvelope`），
  当前版本未内置，需重封后再替换 KEK
- 可单独吊销某设备会话；更新统一认证密码或删除账户会吊销全部旧会话。凭证有效期 90 天，服务重启保持有效
- 升级保留旧 `guardian.env` 与数据库，KEK 不变；旧 `GUARDIAN_TOKEN` 被忽略，需新增 `GUARDIAN_STUDENT_ID`；App 更新到新版后在「守护」页重新连接（旧令牌会被自动清除并提示）
- 样本保留 366 天，进程内每日自动清理

## 许可

本目录是 BugaoshanSwift（AGPL-3.0）的组成部分，随仓库同协议开源。
按 AGPL 第 13 条，通过网络提供服务即触发源码公开义务——源码即本仓库。
