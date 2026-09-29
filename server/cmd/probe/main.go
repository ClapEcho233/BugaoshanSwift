// probe 是 M0 探测 CLI：用真实账号走完整链路验证 Go 移植的正确性，
// 同时检验目标机器出口 IP 对 payapp/zhjw 是否被创宇盾拦截（483）。
//
//	probe -username 学号 -password 密码 -cus-no 学号 -cus-name 姓名 [-ocr-url http://127.0.0.1:8000]
//
// 凭据也可用环境变量 SCU_USERNAME / SCU_PASSWORD / SCU_CUS_NAME 提供。
// 出口：0 成功（打印两类余额）；1 登录链失败；2 查询链失败。
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/ocr"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/payapp"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
)

// stdLogger 探测版标准输出日志
type stdLogger struct{}

func (stdLogger) Debug(format string, args ...any) { fmt.Printf("  · "+format+"\n", args...) }
func (stdLogger) Info(format string, args ...any)  { fmt.Printf("▸ "+format+"\n", args...) }
func (stdLogger) Warn(format string, args ...any)  { fmt.Printf("⚠ "+format+"\n", args...) }
func (stdLogger) Error(format string, args ...any) { fmt.Printf("✗ "+format+"\n", args...) }

func main() {
	username := flag.String("username", os.Getenv("SCU_USERNAME"), "统一身份认证学号（默认 $SCU_USERNAME）")
	password := flag.String("password", os.Getenv("SCU_PASSWORD"), "统一身份认证密码（默认 $SCU_PASSWORD）")
	cusNo := flag.String("cus-no", "", "缴费户号（默认同学号）")
	cusName := flag.String("cus-name", os.Getenv("SCU_CUS_NAME"), "缴费户名（真实姓名，默认 $SCU_CUS_NAME）")
	ocrURL := flag.String("ocr-url", "http://127.0.0.1:8000", "OCR sidecar 地址")
	timeout := flag.Duration("timeout", 90*time.Second, "整体超时")
	flag.Parse()

	if *username == "" || *password == "" || *cusName == "" {
		fmt.Fprintln(os.Stderr, "缺少 -username/-password/-cus-name（或对应环境变量）")
		os.Exit(1)
	}
	if *cusNo == "" {
		*cusNo = *username
	}

	log := stdLogger{}
	ctx, cancel := context.WithTimeout(context.Background(), *timeout)
	defer cancel()

	started := time.Now()

	// 1. 登录链：captcha → OCR → sm2_key → rest_token
	fmt.Println("── [1/3] 统一身份认证登录 ──")
	sidecar := ocr.NewSidecar(*ocrURL)
	scuClient := scu.New(sidecar.Recognize, log)
	accessToken, err := scuClient.Login(ctx, *username, *password, 3)
	if err != nil {
		log.Error("登录失败: %v", err)
		os.Exit(1)
	}

	// 2. 会话绑定 + payapp 中继（含 wfw 预热）
	fmt.Println("── [2/3] session/save → wfw 预热 → payapp SSO 中继 ──")
	shared, err := scuClient.BindSession(ctx, accessToken)
	if err != nil {
		log.Error("会话绑定失败: %v", err)
		os.Exit(1)
	}
	if err := payapp.Relay(ctx, shared, accessToken); err != nil {
		log.Error("payapp 中继失败: %v", err)
		os.Exit(2)
	}
	log.Info("payapp 会话建立成功（cookie 已入 jar）")

	// 3. 查询照明/空调余额（失效自动重中继一次）
	fmt.Println("── [3/3] 查询房间余额 ──")
	ok := true
	for _, typ := range []int{payapp.TypeElectric, payapp.TypeAC} {
		info, err := payapp.QueryRoomInfo(ctx, shared, accessToken, *cusNo, *cusName, typ)
		if err != nil {
			log.Error("type=%d 查询失败: %v", typ, err)
			ok = false
			continue
		}
		fmt.Printf("✓ %s\n", info)
	}

	fmt.Printf("── 完成，耗时 %s ──\n", time.Since(started).Round(time.Millisecond))
	if !ok {
		os.Exit(2)
	}
	fmt.Println("M0 探测通过：登录链、中继链、查询链均工作正常。")
}
