# 服务端镜像（发布到 clapecho233/bugaoshanswift）：构建命令见 AGENTS.md / README.md
FROM golang:1.26-alpine AS build
# 国内部署：Go 模块代理走 goproxy.cn（proxy.golang.org 不可达）
ENV GOPROXY=https://goproxy.cn,direct
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -ldflags="-s -w" -o /out/guardian ./cmd/guardian

FROM alpine:3.20
RUN apk add --no-cache ca-certificates tzdata
COPY --from=build /out/guardian /app/guardian
EXPOSE 1896
ENTRYPOINT ["/app/guardian"]
