package payapp

import (
	"errors"
	"net/url"
	"strings"
	"testing"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
)

// 会话失效两特征与 respCode 语义的移植测试（对应 PayAppApiService.decodeResponse）。

func makeResp(status int, headers map[string]string, body string, finalURL string) *httpclient.Response {
	u, _ := url.Parse(finalURL)
	return httpclient.NewResponse(status, headers, []byte(body), u)
}

func TestDecodeRedirectToAuthTargetIsUnauthenticated(t *testing.T) {
	for _, path := range []string{"/elefees/index.html", "/elefees/oauth/airwarrant", "/elefees/oauth/lightwarrant"} {
		resp := makeResp(302, map[string]string{
			"Location": "https://payapp.scu.edu.cn" + path,
		}, "", "https://payapp.scu.edu.cn/eleFees/electric/queryRoomInfo")
		_, err := DecodeResponse(resp, "test")
		if !errors.Is(err, ErrUnauthenticated) {
			t.Errorf("%s 应识别为会话失效, got %v", path, err)
		}
	}
}

func TestDecodeLoginTimeoutHTMLIsUnauthenticated(t *testing.T) {
	resp := makeResp(200, map[string]string{"Content-Type": "text/html"},
		`<html><body>登录超时，请重新<a href="/elefees/oauth/airwarrant">登录</a></body></html>`,
		"https://payapp.scu.edu.cn/eleFees/electric/queryRoomInfo")
	_, err := DecodeResponse(resp, "test")
	if !errors.Is(err, ErrUnauthenticated) {
		t.Errorf("登录超时 HTML 应识别为会话失效, got %v", err)
	}
}

func TestDecodeBusinessError(t *testing.T) {
	resp := makeResp(200, map[string]string{"Content-Type": "application/json"},
		`{"respCode":"99","respDesc":"户号不存在"}`,
		"https://payapp.scu.edu.cn/eleFees/electric/queryRoomInfo")
	_, err := DecodeResponse(resp, "test")
	if err == nil || !strings.Contains(err.Error(), "户号不存在") {
		t.Errorf("respCode!=00 应报业务错误, got %v", err)
	}
}

func TestDecodeSuccess(t *testing.T) {
	resp := makeResp(200, map[string]string{"Content-Type": "application/json"},
		`{"respCode":"00","data":{"type":1,"cusNo":"3241110000","cusName":"张三","roomNo":"301",
		  "schoolName":"江安校区","regName":"13舍","unitName":"1单元","price":0.55,"balance":23.4}}`,
		"https://payapp.scu.edu.cn/eleFees/electric/queryRoomInfo")
	body, err := DecodeResponse(resp, "test")
	if err != nil {
		t.Fatalf("成功响应不应报错: %v", err)
	}
	data, _ := body["data"].(map[string]any)
	info := RoomInfo{
		Type:    int(number(data["type"])),
		CusNo:   str(data["cusNo"]),
		RoomNo:  str(data["roomNo"]),
		Price:   number(data["price"]),
		Balance: number(data["balance"]),
	}
	if info.Type != 1 || info.CusNo != "3241110000" || info.Balance != 23.4 || info.Price != 0.55 {
		t.Errorf("字段解析错误: %+v", info)
	}
}

func TestDecodeInvalidJSON(t *testing.T) {
	resp := makeResp(502, map[string]string{"Content-Type": "text/html"},
		"<html>Bad Gateway</html>",
		"https://payapp.scu.edu.cn/eleFees/electric/queryRoomInfo")
	_, err := DecodeResponse(resp, "test")
	if err == nil || !strings.Contains(err.Error(), "解析失败") {
		t.Errorf("非 JSON 应报解析失败, got %v", err)
	}
}
