// guardian 服务端入口。
//
//	guardian serve                      启动 HTTP 服务 + 守护调度器
//	guardian kek                        生成 32 字节 KEK（首次部署用）
//	guardian admin audit [N]            查看最近 N 条审计日志（默认 50）
//	guardian admin backup <dest.db>     在线备份（VACUUM INTO 快照）
package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"errors"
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
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/courseguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/guardian"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/ocr"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qe"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/qeguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/xkguard"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/zhjw"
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
  guardian serve                     启动服务（必须设置 GUARDIAN_STUDENT_ID）
  guardian kek                       生成 32 字节 KEK（base64，写入 GUARDIAN_KEK）
  guardian admin audit [N]           最近 N 条审计日志（默认 50）
  guardian admin backup <dest.db>    在线备份快照
  guardian admin healthcheck          容器健康检查（HTTP /v1/health）
`)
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
	cfg, err := config.FromEnv(true)
	if err != nil {
		return err
	}
	// KEK 缺失时自动生成并持久化；学号必须由部署者显式配置。
	didGenerate, err := config.BootstrapState(cfg)
	if err != nil {
		return err
	}
	log := stdLogger{}
	if didGenerate {
		log.Info("首次启动：已自动生成凭据加密主密钥（%s）", config.StateFilePath(cfg.DBPath))
	}
	st, err := store.Open(cfg.DBPath)
	if err != nil {
		return fmt.Errorf("打开数据库失败: %w", err)
	}
	defer st.Close()
	// 已有守护数据只能继续绑定原账号；换账号需使用新的数据目录。
	creds, err := st.GetCredentials()
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		return fmt.Errorf("读取已绑定账号失败: %w", err)
	}
	if creds != nil && creds.SCUUsername != cfg.StudentID {
		return fmt.Errorf("GUARDIAN_STUDENT_ID 与数据库已绑定账号不一致，请使用原学号或新的数据目录")
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// 通知：全部经用户在 App 里配置的 Bark 推送（未配置时只记日志）
	hub := notify.NewHub(st, notify.NewBarkSender(), log)
	go hub.Run(ctx)

	engine := guardian.NewEngine(st, hub,
		guardian.NewProductionClientFactory(cfg.OCRURL, log),
		cfg.KEK, log, cfg.PollInterval, cfg.AlertRearmMargin)
	go engine.Start(ctx)
	courses := courseguard.New(st, hub, log)
	go courses.Run(ctx)
	qeEngine := qeguard.New(st, qe.NewClient(), qeguard.NewSCUAuthenticator(st, cfg.KEK, cfg.OCRURL, log), hub, log)
	go qeEngine.Run(ctx)
	// 抢课：App 上传队列后在服务器上查余量、提交；重启后接着抢（队列与「在抢」状态都已持久化）
	xkAuth := xkguard.NewSCUAuthenticator(st, cfg.KEK, cfg.OCRURL, log)
	xkEngine := xkguard.New(st, zhjw.NewClient(xkAuth, log), ocr.NewSidecar(cfg.OCRURL).Recognize, xkAuth, hub, log)
	go xkEngine.Run(ctx)
	chingaoClient := chingao.NewClient()
	// 官方 imei 是设备级稳定 UUID；持久化后重启不变，避免每次部署都换设备标识。
	if deviceID, err := st.GetChingaoDeviceID(chingao.NewDeviceID); err == nil {
		chingaoClient.SetDeviceID(deviceID)
	} else {
		log.Warn("创高设备标识恢复失败，本次运行将使用进程内随机标识: %v", err)
	}
	chingaoEngine := chingaoguard.New(st, chingaoClient, cfg.KEK, log, hub)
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
	srv.SetNotify(hub, courses, qeEngine)
	srv.SetCourseSelect(xkEngine)
	// 默认部署直接对外暴露端口，没有反向代理兜底：给读请求头/请求体、空闲连接设上限，
	// 慢连接不能一直占着。读超时要容得下弱网上传路线文件（上限 8MB）；写超时从读完请求头起算，
	// 要长于「读请求体 + 最慢的接口」（握手验证、创高上游各 60 秒）
	httpServer := &http.Server{
		Addr:              cfg.Addr,
		Handler:           srv.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       2 * time.Minute,
		WriteTimeout:      4 * time.Minute,
		IdleTimeout:       2 * time.Minute,
		MaxHeaderBytes:    64 << 10,
	}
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
