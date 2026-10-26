package chingao

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"mime/multipart"
	"net/http"
	"net/http/cookiejar"
	"net/textproto"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/publicsuffix"
)

const (
	SCUBaseURL      = "https://tyapp-scu.chingo.cn/cgapp-server/"
	OfficialBaseURL = "https://tyapp.chingo.cn/cgapp/"
	maxResponseSize = 16 << 20
	formContentType = "application/x-www-form-urlencoded"
)

var ErrAuth = errors.New("创高账号或登录凭证已失效")

// APIError 不包含可能回显凭据的上游原始消息。
type APIError struct {
	Code    int
	Message string
	auth    bool
}

func (err *APIError) Error() string { return err.Message }
func (err *APIError) Unwrap() error {
	if err.auth {
		return ErrAuth
	}
	return nil
}

type UserInfo struct {
	UID    string `json:"uid"`
	XH     string `json:"xh"`
	Name   string `json:"xm"`
	Gender string `json:"xb"`
}

func (info *UserInfo) UnmarshalJSON(data []byte) error {
	var object map[string]json.RawMessage
	if err := json.Unmarshal(data, &object); err != nil {
		return err
	}
	var err error
	for _, field := range []struct {
		key string
		out *string
	}{{"uid", &info.UID}, {"xh", &info.XH}, {"xm", &info.Name}, {"xb", &info.Gender}} {
		*field.out, err = scalarString(object[field.key])
		if err != nil || *field.out == "" {
			return errors.New("invalid Chuanggao user profile")
		}
	}
	if info.Gender != "1" && info.Gender != "2" {
		return errors.New("invalid Chuanggao user gender")
	}
	return nil
}

type Account struct {
	Token string   `json:"token"`
	Info  UserInfo `json:"info"`
	// Cookie 与本次登录的 token 绑定，仅留内存；失败的新登录不会污染旧会话。
	cookies http.CookieJar
}

func (account *Account) Valid(now time.Time) bool {
	if account == nil {
		return false
	}
	_, _, expires, err := account.parts()
	return err == nil && expires.After(now) && account.Info.UID != "" && account.Info.XH != ""
}

func (account *Account) parts() (authorization, secret string, expires time.Time, err error) {
	if account == nil {
		return "", "", time.Time{}, ErrAuth
	}
	parts := strings.Split(account.Token, ".")
	if len(parts) != 5 || parts[0] == "" || parts[1] == "" || parts[2] == "" {
		return "", "", time.Time{}, ErrAuth
	}
	expiryMS, parseErr := strconv.ParseInt(parts[4], 10, 64)
	if parseErr != nil || expiryMS <= 0 {
		return "", "", time.Time{}, ErrAuth
	}
	if _, parseErr = secretMaterial(parts[3]); parseErr != nil {
		return "", "", time.Time{}, ErrAuth
	}
	return strings.Join(parts[:3], "."), parts[3], time.UnixMilli(expiryMS), nil
}

type Field struct {
	ID            int     `json:"id"`
	SportType     int     `json:"sportType"`
	Name          string  `json:"name"`
	MinDistanceKM float64 `json:"minDistanceKm"`
	MinMinutes    float64 `json:"minMinutes"`
	MinSpeedKMH   float64 `json:"minSpeedKmh"`
	MaxSpeedKMH   float64 `json:"maxSpeedKmh"`
	// UseSensor 仅表示 GPS 弱时按步数补距离，不决定上传要求。
	UseSensor bool `json:"useSensor"`
	// RandomWaypoints 仅在 isRandomWayPoint == 2 时开启。
	RandomWaypoints bool   `json:"randomWaypoints"`
	Boundary        string `json:"boundary"`
	Tips            string `json:"tips"`
}

func (field *Field) UnmarshalJSON(data []byte) error {
	var object map[string]json.RawMessage
	if err := json.Unmarshal(data, &object); err != nil {
		return err
	}
	*field = Field{}
	// 上游响应与本地持久化场地使用不同字段名，两种形态均需支持。
	keys := map[string]string{
		"sportName": "sportName", "vdistance": "vdistance", "vtime": "vtime",
		"minSpeed": "minSpeed", "maxSpeed": "maxSpeed", "isUseSensor": "isUseSensor",
		"isRandomWayPoint": "isRandomWayPoint", "latlng": "latlng", "tips": "tips",
	}
	_, upstream := object["sportName"]
	if !upstream {
		keys = map[string]string{
			"sportName": "name", "vdistance": "minDistanceKm", "vtime": "minMinutes",
			"minSpeed": "minSpeedKmh", "maxSpeed": "maxSpeedKmh", "isUseSensor": "useSensor",
			"isRandomWayPoint": "randomWaypoints", "latlng": "boundary", "tips": "tips",
		}
	}
	id, err := scalarNumber(object["id"])
	if err != nil || id <= 0 || id != math.Trunc(id) || id > math.MaxInt32 {
		return errors.New("invalid Chuanggao field ID")
	}
	sportType, err := scalarNumber(object["sportType"])
	if err != nil || sportType <= 0 || sportType != math.Trunc(sportType) || sportType > math.MaxInt32 {
		return errors.New("invalid Chuanggao sport type")
	}
	field.ID, field.SportType = int(id), int(sportType)
	field.Name, err = scalarString(object[keys["sportName"]])
	if err != nil || field.Name == "" {
		return errors.New("invalid Chuanggao field name")
	}
	for _, setting := range []struct {
		key string
		out *float64
	}{{"vdistance", &field.MinDistanceKM}, {"vtime", &field.MinMinutes}, {"minSpeed", &field.MinSpeedKMH}, {"maxSpeed", &field.MaxSpeedKMH}} {
		*setting.out, err = scalarNumber(object[keys[setting.key]])
		if err != nil || *setting.out < 0 {
			return errors.New("invalid Chuanggao field limits")
		}
	}
	if field.MaxSpeedKMH <= field.MinSpeedKMH {
		return errors.New("invalid Chuanggao field speed limits")
	}
	field.UseSensor, err = scalarFlag(object[keys["isUseSensor"]])
	if err != nil {
		return errors.New("invalid Chuanggao sensor requirement")
	}
	if upstream {
		mode, modeErr := scalarNumber(object["isRandomWayPoint"])
		if modeErr != nil || mode < 0 || mode != math.Trunc(mode) {
			return errors.New("invalid Chuanggao waypoint requirement")
		}
		field.RandomWaypoints = mode == 2
	} else if field.RandomWaypoints, err = scalarFlag(object["randomWaypoints"]); err != nil {
		return errors.New("invalid Chuanggao waypoint requirement")
	}
	for _, setting := range []struct {
		key string
		out *string
	}{{"latlng", &field.Boundary}, {"tips", &field.Tips}} {
		if value, exists := object[keys[setting.key]]; exists && string(value) != "null" {
			*setting.out, err = scalarString(value)
			if err != nil {
				return errors.New("invalid Chuanggao field description")
			}
		}
	}
	return nil
}

func scalarString(value json.RawMessage) (string, error) {
	if len(value) == 0 || string(value) == "null" {
		return "", errors.New("missing scalar")
	}
	var text string
	if err := json.Unmarshal(value, &text); err == nil {
		return text, nil
	}
	var number json.Number
	if err := json.Unmarshal(value, &number); err == nil {
		if _, err = strconv.ParseFloat(number.String(), 64); err == nil {
			return number.String(), nil
		}
	}
	return "", errors.New("invalid scalar")
}

func scalarNumber(value json.RawMessage) (float64, error) {
	text, err := scalarString(value)
	if err != nil {
		return 0, err
	}
	number, err := strconv.ParseFloat(text, 64)
	if err != nil || math.IsNaN(number) || math.IsInf(number, 0) {
		return 0, errors.New("invalid numeric scalar")
	}
	return number, nil
}

func scalarFlag(value json.RawMessage) (bool, error) {
	var flag bool
	if len(value) > 0 && json.Unmarshal(value, &flag) == nil {
		return flag, nil
	}
	number, err := scalarNumber(value)
	if err != nil || (number != 0 && number != 1) {
		return false, errors.New("invalid boolean scalar")
	}
	return number == 1, nil
}

type Client struct {
	base      *url.URL
	official  *url.URL
	http      *http.Client
	imei      string
	now       func() time.Time
	configErr error

	// SCU 的 provinceCode/randomCode 静态，首次学校发现后缓存；官方 App 仅安装后拉一次。
	schoolMu        sync.Mutex
	schoolProvince  string
	schoolRandomKey string
}

func NewClient() *Client {
	return NewClientWithHTTP(SCUBaseURL, OfficialBaseURL, &http.Client{Timeout: 30 * time.Second})
}

// NewClientWithHTTP 支持离线 HTTP fixture；地址只能来自可信配置，不采纳学校响应中的地址。
func NewClientWithHTTP(base, official string, httpClient *http.Client) *Client {
	client := &Client{now: time.Now, imei: NewDeviceID()}
	client.base, client.configErr = serviceURL(base)
	if client.configErr == nil {
		client.official, client.configErr = serviceURL(official)
	}
	if httpClient == nil {
		httpClient = &http.Client{}
	}
	copyClient := *httpClient
	if copyClient.Timeout <= 0 || copyClient.Timeout > 30*time.Second {
		copyClient.Timeout = 30 * time.Second
	}
	copyClient.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	client.http = &copyClient
	return client
}

// SetDeviceID 注入持久化的设备标识（重启不变）；格式必须与官方一致。
func (client *Client) SetDeviceID(id string) {
	if validDeviceID(id) {
		client.imei = id
	}
}

// DeviceID 返回当前设备标识，用于审计取证；nil 接收者返回空串（测试桩可能传 nil 客户端）。
func (client *Client) DeviceID() string {
	if client == nil {
		return ""
	}
	return client.imei
}

// validDeviceID 检查官方 DeviceUtils 生成的 36 字符 UUID 形态（8-4-4-4-12 十六进制）。
func validDeviceID(id string) bool {
	if len(id) != 36 {
		return false
	}
	for index, r := range id {
		switch index {
		case 8, 13, 18, 23:
			if r != '-' {
				return false
			}
		default:
			if !strings.ContainsRune("0123456789abcdef", r) {
				return false
			}
		}
	}
	return true
}

// NewDeviceID 生成官方形态的设备标识：UUID(androidId.hashCode(), hashCode<<32)。
// 官方 DeviceUtils.m4591/m4594 用 android_id 折叠成 36 字符 UUID，设备级长期稳定。
func NewDeviceID() string {
	var androidID [8]byte
	if _, err := rand.Read(androidID[:]); err != nil {
		return ""
	}
	return DeviceIDFromAndroidID(hex.EncodeToString(androidID[:]))
}

// DeviceIDFromAndroidID 复刻 new UUID(s.hashCode(), ((long) s.hashCode()) << 32).toString()。
func DeviceIDFromAndroidID(androidID string) string {
	hash := int32(javaStringHash(androidID))
	msb := int64(hash)
	lsb := int64(hash) << 32
	return fmt.Sprintf("%08x-%04x-%04x-%04x-%012x",
		uint32(msb>>32), uint32(msb>>16)&0xffff, uint16(msb), uint16(lsb>>48), uint64(lsb)&0xffffffffffff)
}

// javaStringHash 复刻 Java String.hashCode（s[0]*31^(n-1)+...，int32 溢出回绕）。
func javaStringHash(text string) int32 {
	var hash int32
	for _, r := range text {
		hash = 31*hash + int32(r)
	}
	return hash
}

func serviceURL(raw string) (*url.URL, error) {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Host == "" || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" {
		return nil, errors.New("创高服务地址配置错误")
	}
	if !strings.HasSuffix(parsed.Path, "/") {
		parsed.Path += "/"
	}
	return parsed, nil
}

func (client *Client) Login(ctx context.Context, username, password string) (*Account, error) {
	if strings.TrimSpace(username) == "" || password == "" {
		return nil, ErrAuth
	}
	cookies, err := cookiejar.New(&cookiejar.Options{PublicSuffixList: publicsuffix.List})
	if err != nil {
		return nil, err
	}
	province, schoolRandom, err := client.school(ctx, cookies)
	if err != nil {
		return nil, err
	}
	encrypted, err := encryptECB([]byte(password), []byte(passwordKey))
	if err != nil {
		return nil, err
	}
	path := "/api/f/v6/login"
	timestamp := strconv.FormatInt(client.now().UnixMilli(), 10)
	form := url.Values{
		"username": {username}, "password": {encrypted}, "version": {appVersion},
		"userAgent": {userAgent}, "provinceCode": {province}, "randomCode": {schoolRandom},
	}
	sign := legacySign(loginSecret, path, sortedValues(form, false), timestamp)
	form.Set("sign", sign)
	form.Set("app_key", appKey)
	form.Set("timestamp", timestamp)
	// 官方登录链（CommonInterceptor + m4440）同样携带 v1/client/imei 头；首次安装 SECRET 为空，
	// m4593 里 substring(0,16) 抛异常被捕获后 client 头为空串，v1 则是 MD5(当前毫秒)。
	headers := http.Header{"App-Key": {appKey}, "Timestamp": {timestamp}, "Sign": {sign}, "V1": {md5Hex(timestamp)}, "Client": {""}}
	data, err := client.request(ctx, client.base, http.MethodPost, path, nil, []byte(form.Encode()), formContentType, headers, cookies)
	if err != nil {
		var apiErr *APIError
		if errors.As(err, &apiErr) {
			// 学校参数可能已变化，丢弃缓存下次重新拉取。
			client.schoolMu.Lock()
			client.schoolProvince, client.schoolRandomKey = "", ""
			client.schoolMu.Unlock()
			if errors.Is(err, ErrAuth) {
				apiErr.Message = "创高用户名或密码错误，或登录凭证已失效"
			}
		}
		return nil, err
	}
	var account Account
	if err = json.Unmarshal(data, &account); err != nil || !account.Valid(client.now()) {
		return nil, errors.New("创高返回的登录信息无效")
	}
	account.cookies = cookies
	return &account, nil
}

func (client *Client) school(ctx context.Context, cookies http.CookieJar) (province, schoolRandom string, err error) {
	// SCU 的 provinceCode/randomCode 静态，缓存避免每次登录都拉全量学校列表；
	// 官方 App 只在选校时拉一次。登录失败会清空缓存重试。
	client.schoolMu.Lock()
	cachedProvince, cachedRandom := client.schoolProvince, client.schoolRandomKey
	client.schoolMu.Unlock()
	if cachedProvince != "" && cachedRandom != "" {
		return cachedProvince, cachedRandom, nil
	}
	path := "/api/school"
	timestamp := strconv.FormatInt(client.now().UnixMilli(), 10)
	sign := legacySign(mainSecret, path, "page-1", timestamp)
	query := url.Values{
		"page": {"-1"}, "app_key": {"cgsoft"}, "timestamp": {timestamp},
		"sign": {sign},
	}
	// 官方学校发现走 m4440 头组装（imei/v1/timestamp/sign/UA/client/app-key=cgsoft），一并补齐。
	headers := http.Header{"App-Key": {"cgsoft"}, "Timestamp": {timestamp}, "Sign": {sign}, "V1": {md5Hex(timestamp)}, "Client": {""}}
	data, err := client.request(ctx, client.official, http.MethodGet, path, query, nil, "", headers, cookies)
	if err != nil {
		return "", "", err
	}
	var schools []map[string]json.RawMessage
	if err = json.Unmarshal(data, &schools); err != nil {
		return "", "", errors.New("创高返回的学校列表无效")
	}
	for _, school := range schools {
		code, _ := scalarString(school["code"])
		if code != "SCU" {
			continue
		}
		province, err = scalarString(school["provinceCode"])
		if err != nil || province == "" {
			return "", "", errors.New("创高返回的四川大学配置无效")
		}
		schoolRandom, err = scalarString(school["randomCode"])
		if err != nil || schoolRandom == "" {
			return "", "", errors.New("创高返回的四川大学配置无效")
		}
		client.schoolMu.Lock()
		client.schoolProvince, client.schoolRandomKey = province, schoolRandom
		client.schoolMu.Unlock()
		return province, schoolRandom, nil
	}
	return "", "", errors.New("创高学校列表中没有四川大学")
}

func (client *Client) Fields(ctx context.Context, account *Account) ([]Field, error) {
	if account == nil {
		return nil, ErrAuth
	}
	data, err := client.authed(ctx, account, http.MethodGet, "/api/l/v6/sporttype", url.Values{"gender": {account.Info.Gender}, "uid": {account.Info.UID}}, nil)
	if err != nil {
		return nil, err
	}
	var fields []Field
	if err = json.Unmarshal(data, &fields); err != nil {
		return nil, errors.New("创高返回的运动场地无效")
	}
	if fields == nil {
		fields = []Field{}
	}
	return fields, nil
}

func (client *Client) InSportTime(ctx context.Context, account *Account, fieldID int) (bool, error) {
	if fieldID <= 0 {
		return false, errors.New("运动场地 ID 无效")
	}
	data, err := client.authed(ctx, account, http.MethodGet, "/api/l/v6.1/sporttype/inSportTime", url.Values{"sportTypeId": {strconv.Itoa(fieldID)}}, nil)
	if err != nil {
		return false, err
	}
	flag, err := scalarFlag(data)
	if err != nil {
		return false, errors.New("创高返回的运动时段状态无效")
	}
	return flag, nil
}

func (client *Client) SportsID(ctx context.Context, account *Account) (string, error) {
	data, err := client.authed(ctx, account, http.MethodGet, "/api/l/v7/sportsId", nil, nil)
	if err != nil {
		return "", err
	}
	var sportID string
	if err = json.Unmarshal(data, &sportID); err != nil || sportID == "" || len(sportID) > 128 {
		return "", errors.New("创高返回的运动 ID 无效")
	}
	return sportID, nil
}

func (client *Client) Records(ctx context.Context, account *Account) (json.RawMessage, error) {
	if account == nil {
		return nil, ErrAuth
	}
	return client.authed(ctx, account, http.MethodGet, "/api/l/v7/sportlist", url.Values{"xh": {account.Info.XH}, "type": {"1"}}, nil)
}

func (client *Client) TermTotal(ctx context.Context, account *Account) (json.RawMessage, error) {
	if account == nil {
		return nil, ErrAuth
	}
	return client.authed(ctx, account, http.MethodGet, "/api/l/v6/termSportTotal", url.Values{"xh": {account.Info.XH}}, nil)
}

func (client *Client) Detail(ctx context.Context, account *Account, sportID, term string) (json.RawMessage, error) {
	if strings.TrimSpace(sportID) == "" || strings.TrimSpace(term) == "" {
		return nil, errors.New("运动 ID 和学期不能为空")
	}
	return client.authed(ctx, account, http.MethodGet, "/api/l/v7/sport/detail", url.Values{"sportId": {sportID}, "term": {term}}, nil)
}

func (client *Client) Prejudge(ctx context.Context, account *Account, payload json.RawMessage) (json.RawMessage, error) {
	return client.submit(ctx, account, "/api/l/v6.1/prejudgment", payload, "")
}

// Save 提交成绩；v1Odometer 是本次载荷的里程字符串（官方在保存序列期间把 v1 头换成 MD5(里程)）。
func (client *Client) Save(ctx context.Context, account *Account, payload json.RawMessage, v1Odometer string) (json.RawMessage, error) {
	return client.submit(ctx, account, "/api/l/v7/savesports", payload, v1Odometer)
}

// Issue 复刻官方结束序列里的 POST api/l/v6/issue（TokenIssueUtils.m4487，保存前一次、
// 失败重试 10 次也不阻断）；语义未知但真机正常时钟下每次提交前都会发（APK 逆向 2026-10-26）。
func (client *Client) Issue(ctx context.Context, account *Account) error {
	_, err := client.signed(ctx, account, http.MethodPost, "/api/l/v6/issue", nil, "", nil, "", "")
	return err
}

// UploadSensor 先上传 gzip 文件，失败后降级加密表单，返回成功方式 zip 或 form。
func (client *Client) UploadSensor(ctx context.Context, account *Account, sportID string, samples []byte) (string, error) {
	// 运动 ID 同时作为文件名，必须限制为可安全用于请求头的字符。
	unsafe := strings.IndexFunc(sportID, func(r rune) bool {
		return !(r >= '0' && r <= '9' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r == '-' || r == '_')
	})
	if sportID == "" || len(sportID) > 128 || unsafe >= 0 || !json.Valid(samples) {
		return "", errors.New("传感器数据或运动 ID 无效")
	}
	_, secret, _, err := account.parts()
	if err != nil {
		return "", err
	}
	if err = client.uploadSensorZip(ctx, account, sportID, samples); err == nil {
		return "zip", nil
	}
	if errors.Is(err, ErrAuth) {
		return "", err // 会话已失效，换上传格式也无法恢复认证。
	}
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	encrypted, err := encryptECB(samples, []byte(secret[:16]))
	if err != nil {
		return "", err
	}
	if _, err = client.authed(ctx, account, http.MethodPost, "/api/l/v7/upload/sensorFile", nil, url.Values{"sportId": {sportID}, "sensorFile": {encrypted}}); err != nil {
		return "", err
	}
	return "form", nil
}

func (client *Client) uploadSensorZip(ctx context.Context, account *Account, sportID string, samples []byte) error {
	name := sportID + ".txt"
	var compressed bytes.Buffer
	zipper := gzip.NewWriter(&compressed)
	if _, err := zipper.Write(samples); err != nil {
		return err
	}
	if err := zipper.Close(); err != nil {
		return err
	}
	var body bytes.Buffer
	writer := multipart.NewWriter(&body)
	// 官方 Android 3.0.1（InterfaceC0745.m4880）只传一个文件部件，sportId/sensorZipFile
	// 是 URL query 参数，部件 Content-Type 为 application/octet-stream（APK 逆向 2026-10-26）。
	part, err := writer.CreatePart(textproto.MIMEHeader{
		"Content-Disposition": {fmt.Sprintf(`form-data; name="%s"; filename="%s"`, name, name)},
		"Content-Type":        {"application/octet-stream"},
	})
	if err != nil {
		return err
	}
	if _, err = part.Write([]byte(base64.StdEncoding.EncodeToString(compressed.Bytes()))); err != nil {
		return err
	}
	if err = writer.Close(); err != nil {
		return err
	}
	// 签名覆盖两个 query 参数（与 GET 同口径），sensorZipFile 的值是文件名。
	query := url.Values{"sensorZipFile": {name}, "sportId": {sportID}}
	_, err = client.signed(ctx, account, http.MethodPost, "/api/l/v7/upload/sensorZipFile", query, querySignValues(queryString(query)), body.Bytes(), writer.FormDataContentType(), "")
	return err
}

func (client *Client) submit(ctx context.Context, account *Account, path string, payload json.RawMessage, v1Value string) (json.RawMessage, error) {
	_, secret, _, err := account.parts()
	if err != nil {
		return nil, err
	}
	encrypted, err := encryptedPayload(payload, secret)
	if err != nil {
		return nil, err
	}
	return client.authed(ctx, account, http.MethodPost, path, nil, url.Values{"jsonsports": {encrypted}}, v1Value)
}

func (client *Client) authed(ctx context.Context, account *Account, method, path string, query, form url.Values, v1Value ...string) (json.RawMessage, error) {
	v1 := ""
	if len(v1Value) > 0 {
		v1 = v1Value[0]
	}
	if method != http.MethodPost {
		return client.signed(ctx, account, method, path, query, querySignValues(queryString(query)), nil, "", v1)
	}
	return client.signed(ctx, account, method, path, query, sortedValues(form, true), []byte(form.Encode()), formContentType, v1)
}

// signed 使用账号令牌发送请求；POST 签名参数取自表单字段。
// v1 非空时 V1 头 = MD5(v1)（官方保存序列期间 v1 = MD5(载荷里程)，UploadJsonSports.build 置入、
// 保存回包后清空），否则与官方默认一致为 MD5(毫秒时间戳)。
func (client *Client) signed(ctx context.Context, account *Account, method, path string, query url.Values, business string, body []byte, contentType, v1 string) (json.RawMessage, error) {
	now := client.now()
	if !account.Valid(now) {
		return nil, ErrAuth
	}
	authorization, secret, _, err := account.parts()
	if err != nil {
		return nil, err
	}
	sign, timestamp, encryptedClient, err := signedHeaders(secret, path, business, now.UnixMilli())
	if err != nil {
		return nil, err
	}
	v1Value := strconv.FormatInt(now.UnixMilli(), 10)
	if v1 != "" {
		v1Value = v1
	}
	headers := http.Header{
		"App-Key": {appKey}, "Cgauthorization": {authorization}, "Timestamp": {timestamp},
		"Sign": {sign}, "V1": {md5Hex(v1Value)}, "Client": {encryptedClient},
	}
	return client.request(ctx, client.base, method, path, query, body, contentType, headers, account.cookies)
}

func (client *Client) request(ctx context.Context, base *url.URL, method, path string, query url.Values, body []byte, contentType string, headers http.Header, cookies http.CookieJar) (json.RawMessage, error) {
	if client.configErr != nil {
		return nil, client.configErr
	}
	requestURL := *base
	requestURL.Path += strings.TrimPrefix(path, "/")
	requestURL.RawQuery = queryString(query)
	var reader io.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	}
	request, err := http.NewRequestWithContext(ctx, method, requestURL.String(), reader)
	if err != nil {
		return nil, errors.New("创高请求构造失败")
	}
	for key, values := range headers {
		request.Header[key] = append([]string(nil), values...)
	}
	request.Header.Set("User-Agent", userAgent)
	request.Header.Set("imei", client.imei)
	if contentType != "" {
		request.Header.Set("Content-Type", contentType)
	}
	// 使用本次账号的 CookieJar，接收上游轮换、删除和过期 Cookie；不共享调用方的 Jar。
	httpClient := *client.http
	httpClient.Jar = cookies
	response, err := httpClient.Do(request)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, errors.New("创高服务请求失败")
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, upstreamError(response.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(response.Body, maxResponseSize+1))
	if err != nil {
		return nil, errors.New("创高响应读取失败")
	}
	if len(raw) > maxResponseSize {
		return nil, errors.New("创高响应超过大小限制")
	}
	var envelope struct {
		Code json.RawMessage `json:"code"`
		Data json.RawMessage `json:"data"`
	}
	if err = json.Unmarshal(raw, &envelope); err != nil {
		return nil, errors.New("创高响应格式错误")
	}
	code, err := scalarNumber(envelope.Code)
	if err != nil || code != math.Trunc(code) || code < math.MinInt32 || code > math.MaxInt32 {
		return nil, errors.New("创高响应状态码无效")
	}
	if int(code) != 200 {
		return nil, upstreamError(int(code))
	}
	if len(envelope.Data) == 0 {
		return nil, errors.New("创高响应缺少数据")
	}
	return envelope.Data, nil
}

func upstreamError(code int) *APIError {
	message := fmt.Sprintf("创高请求失败，错误码 %d", code)
	// 创高会在 HTTP 200 的业务响应中以 2001 表示登录态失效，不能只检查 HTTP 状态。
	auth := code == 401 || code == 403 || code == 2001
	if auth {
		message = ErrAuth.Error()
	} else if code == -100 || code == -201 || code == -300 || code == -302 {
		message = fmt.Sprintf("创高请求签名校验失败，错误码 %d", code)
	}
	return &APIError{Code: code, Message: message, auth: auth}
}
