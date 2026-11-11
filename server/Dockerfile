# 服务端镜像（发布到 clapecho233/bugaoshanswift）：构建命令见 docs/agents/server.md 与 README.md
FROM golang:1.26-alpine AS build
# 国内部署：Go 模块代理走 goproxy.cn（proxy.golang.org 不可达）
ENV GOPROXY=https://goproxy.cn,direct
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
# /v1/health 返回的版本号：发布时传 --build-arg VERSION=<App 版本号>，不传为 dev
ARG VERSION=dev
RUN CGO_ENABLED=0 go build \
    -ldflags="-s -w -X github.com/ClapEcho233/BugaoshanSwift/server/internal/api.Version=${VERSION}" \
    -o /out/guardian ./cmd/guardian

FROM alpine:3.20
RUN apk add --no-cache ca-certificates tzdata
COPY --from=build /out/guardian /app/guardian
EXPOSE 1896
ENTRYPOINT ["/app/guardian"]
