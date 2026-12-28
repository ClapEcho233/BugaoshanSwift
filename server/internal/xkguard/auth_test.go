package xkguard

import (
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/cryptoutil"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/gmsm"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/scu"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/zhjw"
)

const secretToken = "eyJSECRETSECRETSECRET"

// newStubAuthenticator 假的统一认证 + 验证码识别；logins 记录完整登录（rest_token）次数
func newStubAuthenticator(t *testing.T, zhjwBase string) (*SCUAuthenticator, *atomic.Int32) {
	t.Helper()
	var logins atomic.Int32
	key, err := gmsm.RandomPrivateKey()
	if err != nil {
		t.Fatal(err)
	}
	publicKey, err := hex.DecodeString(gmsm.PublicKeyFromPrivateKey(fmt.Sprintf("%064x", key)))
	if err != nil {
		t.Fatal(err)
	}
	reply := func(w http.ResponseWriter, v any) { _ = json.NewEncoder(w).Encode(v) }
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/ocr":
			reply(w, map[string]any{"text": "ab12"})
		case strings.HasSuffix(r.URL.Path, "/one_time_login/captcha"):
			reply(w, map[string]any{"data": map[string]any{"captcha": "AAAA", "code": "capcode"}})
		case strings.HasSuffix(r.URL.Path, "/sm2_key"):
			reply(w, map[string]any{"data": map[string]any{"publicKey": base64.StdEncoding.EncodeToString(publicKey), "code": "c"}})
		case strings.HasSuffix(r.URL.Path, "/rest_token"):
			logins.Add(1)
			reply(w, map[string]any{"success": true, "data": map[string]any{"access_token": secretToken}})
		case strings.HasSuffix(r.URL.Path, "/session/save"):
			reply(w, map[string]any{"success": true})
		case r.URL.Path == "/sso":
			http.Redirect(w, r, zhjw.Base+"/sigin?id_token="+secretToken+"&access_token="+secretToken, http.StatusSeeOther)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	oldSCU, oldBase, oldSSO := scu.Base, zhjw.Base, zhjw.SSOURL
	scu.Base, zhjw.Base, zhjw.SSOURL = srv.URL, zhjwBase, srv.URL+"/sso"
	t.Cleanup(func() { scu.Base, zhjw.Base, zhjw.SSOURL = oldSCU, oldBase, oldSSO })

	st, err := store.Open(filepath.Join(t.TempDir(), "auth.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	kek := make([]byte, 32)
	env, err := cryptoutil.SealEnvelope([]byte("pw"), kek)
	if err != nil {
		t.Fatal(err)
	}
	if err := st.PutCredentials(&store.Credentials{UserID: store.SingleUserID, SCUUsername: "u", EncDEK: env.EncDEK, EncPassword: env.Body}); err != nil {
		t.Fatal(err)
	}
	return NewSCUAuthenticator(st, kek, srv.URL, nopLogger{}), &logins
}

// 教务夜里只对校园网开放，服务器整夜连不上：不能每次重试都去登录统一认证
func TestUnreachableZhjwDoesNotLogIn(t *testing.T) {
	down := httptest.NewServer(http.NotFoundHandler())
	down.Close()
	auth, logins := newStubAuthenticator(t, down.URL)
	for range 5 {
		_, err := auth.Client(context.Background(), false)
		if err == nil {
			t.Fatal("教务连不上应报错")
		}
		if !errors.Is(err, zhjw.ErrUnreachable) {
			t.Fatalf("err = %v", err)
		}
		if strings.Contains(err.Error(), secretToken) {
			t.Fatalf("错误文案带出了 token：%v", err)
		}
	}
	if n := logins.Load(); n != 0 {
		t.Fatalf("教务连不上时登录了统一认证 %d 次", n)
	}
}

// 登录成功但教务中继时断线（高峰期）：留着统一认证会话，恢复后只重新中继
func TestRelayTransportFailureKeepsSession(t *testing.T) {
	var broken atomic.Bool
	broken.Store(true)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/sigin" && broken.Load() {
			if conn, _, err := w.(http.Hijacker).Hijack(); err == nil {
				conn.Close()
			}
			return
		}
		_, _ = w.Write([]byte("<html>ok</html>"))
	}))
	defer srv.Close()
	auth, logins := newStubAuthenticator(t, srv.URL)
	for range 3 {
		_, err := auth.Client(context.Background(), false)
		if err == nil {
			t.Fatal("中继断线应报错")
		}
		if strings.Contains(err.Error(), secretToken) {
			t.Fatalf("错误文案带出了 token：%v", err)
		}
	}
	broken.Store(false)
	if _, err := auth.Client(context.Background(), false); err != nil {
		t.Fatal(err)
	}
	if n := logins.Load(); n != 1 {
		t.Fatalf("应只登录一次统一认证，实际 %d 次", n)
	}
}
