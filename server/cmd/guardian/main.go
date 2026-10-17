// guardian 服务端入口。
//
//	guardian serve                      启动 HTTP 服务 + 守护调度器
//	guardian kek                        生成 32 字节 KEK（首次部署用）
//	guardian token                      生成客户端配对令牌（GUARDIAN_TOKEN）
//	guardian admin audit [N]            查看最近 N 条审计日志（默认 50）
//	guardian admin backup <dest.db>     在线备份（VACUUM INTO 快照）
package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/api"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingaoguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/config"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/guardian"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

type stdLogger struct{}

func (stdLogger) Debug(format string, args ...any) { fmt.Printf("  · "+format+"\n", args...) }
func (stdLogger) Info(format string, args ...any)  { fmt.Printf("▸ "+format+"\n", args...) }
func (stdLogger) Warn(format string, args ...any)  { fmt.Printf("⚠ "+format+"\n", args...) }
func (stdLogger) Error(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "✗ "+format+"\n", args...)
}

func main() {
	args := os.Args[1:]
	if len(args) == 0 {
		usage()
		os.Exit(2)
	}
	var err error
	switch args[0] {
	case "serve":
		err = serve()
	case "kek":
		err = generateKEK()
	case "token":
		err = generateToken()
	case "admin":
		if len(args) < 2 {
			usage()
			os.Exit(2)
		}
		err = admin(args[1], args[2:])
	default:
		usage()
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "✗", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Print(`用法:
  guardian serve                     启动服务（需要 GUARDIAN_KEK 与 GUARDIAN_TOKEN）
  guardian kek                       生成 32 字节 KEK（base64，写入 GUARDIAN_KEK）
  guardian token                     生成配对令牌（写入 GUARDIAN_TOKEN，App 端填写）
  guardian admin audit [N]           最近 N 条审计日志（默认 50）
  guardian admin backup <dest.db>    在线备份快照
  guardian admin healthcheck          容器健康检查（HTTP /v1/health）
`)
}

// generateToken 生成客户端配对令牌（手工管理密钥时用；零配置部署直接看 admin token）
func generateToken() error {
	token := cryptoutil.NewToken()
	fmt.Println("GUARDIAN_TOKEN=" + token)
	fmt.Println("写入 .env 后重启生效；App 端：电费守护 → 服务器地址与配对令牌")
	return nil
}

// adminHealthcheck 容器健康检查：GET 本机 /v1/health
func adminHealthcheck(cfg *config.Config) error {
	addr := cfg.Addr
	if len(addr) > 0 && addr[0] == ':' {
		addr = "127.0.0.1" + addr
	}
	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Get("http://" + addr + "/v1/health")
	if err != nil {
		return fmt.Errorf("healthcheck 不可达: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("healthcheck HTTP %d", resp.StatusCode)
	}
	return nil
}

func generateKEK() error {
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return fmt.Errorf("读取熵源失败: %w", err)
	}
	fmt.Println("GUARDIAN_KEK=" + base64.StdEncoding.EncodeToString(buf))
	fmt.Println("注意：KEK 丢失则所有已存凭据不可恢复；请离线妥善保存（不要提交进仓库）")
	return nil
}

func serve() error {
	cfg, err := config.FromEnv(false)
	if err != nil {
		return err
	}
	// 零配置自举：KEK/配对令牌缺失时自动生成并持久化（数据卷内 guardian.env）
	didGenerate, err := config.BootstrapState(cfg)
	if err != nil {
		return err
	}
	log := stdLogger{}
	if didGenerate {
		log.Info("首次启动：已自动生成密钥（%s），App 配对令牌可用 admin token 查看", config.StateFilePath(cfg.DBPath))
	}
	st, err := store.Open(cfg.DBPath)
	if err != nil {
		return fmt.Errorf("打开数据库失败: %w", err)
	}
	defer st.Close()

	// 推送：配置齐全走 APNs，否则降级日志
	var pusher guardian.Pusher = &guardian.LogPusher{Log: log}
	if cfg.APNSKeyPath != "" && cfg.APNSKeyID != "" && cfg.APNSTeamID != "" && cfg.APNSTopic != "" {
		ap, err := guardian.NewAPNSPusher(cfg.APNSKeyPath, cfg.APNSKeyID, cfg.APNSTeamID, cfg.APNSTopic, true)
		if err != nil {
			return fmt.Errorf("APNs 初始化失败: %w", err)
		}
		pusher = ap
		log.Info("APNs 已启用 (topic=%s)", cfg.APNSTopic)
	} else {
		log.Warn("未配置 APNs（GUARDIAN_APNS_*），推送降级为日志输出")
	}

	engine := guardian.NewEngine(st, pusher,
		guardian.NewProductionClientFactory(cfg.OCRURL, log),
		cfg.KEK, log, cfg.PollInterval, cfg.AlertRearmMargin)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go engine.Start(ctx)
	chingaoEngine := chingaoguard.New(st, chingao.NewClient(), cfg.KEK, log, pusher)
	if err := chingaoEngine.Recover(); err != nil {
		return fmt.Errorf("恢复创高守护任务失败: %w", err)
	}
	chingaoDone := make(chan struct{})
	go func() {
		defer close(chingaoDone)
		chingaoEngine.Run(ctx)
	}()
	defer func() {
		cancel()
		<-chingaoDone
	}()

	// 样本保留期清理（每天一次）
	go func() {
		t := time.NewTicker(24 * time.Hour)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				n, err := st.PruneSamplesBefore(time.Now().Add(-cfg.SampleRetention).UnixMilli())
				if err == nil && n > 0 {
					log.Info("样本清理：%d 条过期记录", n)
				}
			}
		}
	}()

	srv := api.New(st, engine, cfg, chingaoEngine)
	httpServer := &http.Server{Addr: cfg.Addr, Handler: srv.Handler()}
	log.Info("guardian 监听 %s（轮询间隔 %s）", cfg.Addr, cfg.PollInterval)

	// 优雅退出
	go func() {
		sig := make(chan os.Signal, 1)
		signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
		<-sig
		log.Info("收到退出信号，关闭中…")
		cancel()
		shutdownCtx, done := context.WithTimeout(context.Background(), 5*time.Second)
		defer done()
		_ = httpServer.Shutdown(shutdownCtx)
	}()

	return httpServer.ListenAndServe()
}

func admin(sub string, args []string) error {
	cfg, err := config.FromEnv(false)
	if err != nil {
		return err
	}

	// healthcheck 只探 HTTP，不碰数据库
	if sub == "healthcheck" {
		return adminHealthcheck(cfg)
	}

	st, err := store.Open(cfg.DBPath)
	if err != nil {
		return fmt.Errorf("打开数据库失败: %w", err)
	}
	defer st.Close()

	switch sub {
	case "token":
		// 查看当前生效的配对令牌（环境变量 > 自动生成的状态文件）
		tok := config.ReadToken(cfg.DBPath)
		if len(tok) < 16 {
			return fmt.Errorf("尚未生成令牌（先启动一次 serve）")
		}
		fmt.Println("配对令牌：" + tok)
		fmt.Println("App 端：电费守护 → 服务器地址与配对令牌")
	case "audit":
		n := 50
		if len(args) > 0 {
			fmt.Sscanf(args[0], "%d", &n)
		}
		entries, err := st.TailAudit(n)
		if err != nil {
			return err
		}
		for _, e := range entries {
			fmt.Printf("%s  user=%-4d %-20s %s\n",
				time.UnixMilli(e.Ts).Format("01-02 15:04:05"), e.UserID, e.Event,
				strings.ReplaceAll(e.Detail, "\n", " "))
		}
	case "backup":
		if len(args) < 1 {
			return fmt.Errorf("用法: guardian admin backup <dest.db>")
		}
		if err := st.Backup(args[0]); err != nil {
			return fmt.Errorf("备份失败: %w", err)
		}
		fmt.Printf("已备份到 %s\n", args[0])
	default:
		usage()
		return fmt.Errorf("未知子命令: %s", sub)
	}
	return nil
}
