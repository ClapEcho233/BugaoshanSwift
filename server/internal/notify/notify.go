// Package notify 守护通知：所有提醒经用户自己的 Bark（https://bark.day.app）推送，不用 APNs、
// App 也不发本地通知。设置（Bark 服务器与 Device Key、各类提醒开关、上课提前量）保存在守护服务器，
// App 在「守护 → 通知」里编辑；电费、上课、综测、校园跑各模块只管按类别提交消息，开关与投递在这里统一处理。
package notify

import (
	"context"
	"errors"
	"net/url"
	"regexp"
	"strings"
)

// Category 提醒类别：每类在 App 里单独开关
type Category string

const (
	ElectricityLow   Category = "electricity_low"   // 电费余额低于阈值
	ElectricityGuard Category = "electricity_guard" // 电费守护连续失败、登录失败、恢复
	Course           Category = "course"            // 上课前提醒
	QEActivity       Category = "qe_activity"       // 综测有新活动
	QESign           Category = "qe_sign"           // 综测签到/签退开始与即将截止
	Chingao          Category = "chingao"           // 校园跑开始、提交结果、审核结果
	// Test 测试通知：不受类别开关影响
	Test Category = "test"
)

// Message 一条提醒（标题 + 正文；分组、打断级别与点按跳转按类别决定）
type Message struct {
	Category Category
	Title    string
	Body     string
}

// Notifier 各守护模块的通知出口
type Notifier interface {
	Notify(ctx context.Context, m Message)
}

// Center 通知出口 + 当前设置（上课提醒与综测监控需要读开关与提前量）
type Center interface {
	Notifier
	Settings() Settings
}

// Nop 丢弃全部消息（测试与未接通知的场景）
type Nop struct{}

func (Nop) Notify(context.Context, Message) {}

// style Bark 展示参数：group 在通知中心分组；level 打断级别（timeSensitive 可突破专注模式）；
// url 点按通知后打开的 App 深链（bugaoshan://open/<Dock id>，与小组件同一入口）
type style struct {
	group, level, url string
}

var styles = map[Category]style{
	ElectricityLow:   {"电费", "active", "bugaoshan://open/balance_query"},
	ElectricityGuard: {"守护", "active", "bugaoshan://open/balance_query"},
	Course:           {"上课提醒", "timeSensitive", "bugaoshan://open/course"},
	QEActivity:       {"综测", "active", "bugaoshan://open/qe"},
	QESign:           {"综测签到", "timeSensitive", "bugaoshan://open/qe"},
	Chingao:          {"校园跑", "active", "bugaoshan://open/chingao"},
	Test:             {"守护", "active", ""},
}

// MARK: - 设置

// DefaultBarkServer 官方 Bark 服务器；自建 bark-server 时改为自己的地址
const DefaultBarkServer = "https://api.day.app"

type BarkConfig struct {
	ServerURL string `json:"server_url"`
	DeviceKey string `json:"device_key"`
}

// Configured 填了 Device Key 才会推送
func (c BarkConfig) Configured() bool { return c.DeviceKey != "" }

type Categories struct {
	ElectricityLow   bool `json:"electricity_low"`
	ElectricityGuard bool `json:"electricity_guard"`
	Course           bool `json:"course"`
	QEActivity       bool `json:"qe_activity"`
	QESign           bool `json:"qe_sign"`
	Chingao          bool `json:"chingao"`
}

type Settings struct {
	Bark       BarkConfig `json:"bark"`
	Categories Categories `json:"categories"`
	// CourseLeadMinutes 上课前多少分钟提醒
	CourseLeadMinutes int `json:"course_lead_minutes"`
}

const (
	DefaultCourseLeadMinutes = 15
	MaxCourseLeadMinutes     = 120
)

// DefaultSettings 未保存过设置时：Bark 未配置（不推送），各类提醒默认开启
func DefaultSettings() Settings {
	return Settings{
		Bark: BarkConfig{ServerURL: DefaultBarkServer},
		Categories: Categories{
			ElectricityLow: true, ElectricityGuard: true, Course: true,
			QEActivity: true, QESign: true, Chingao: true,
		},
		CourseLeadMinutes: DefaultCourseLeadMinutes,
	}
}

// Enabled 该类提醒是否开启（测试通知恒为开启）
func (s Settings) Enabled(c Category) bool {
	switch c {
	case ElectricityLow:
		return s.Categories.ElectricityLow
	case ElectricityGuard:
		return s.Categories.ElectricityGuard
	case Course:
		return s.Categories.Course
	case QEActivity:
		return s.Categories.QEActivity
	case QESign:
		return s.Categories.QESign
	case Chingao:
		return s.Categories.Chingao
	case Test:
		return true
	}
	return false
}

var (
	ErrInvalid = errors.New("通知设置无效")
	// Bark 的 Device Key 是字母数字串（官方 22 位）；自建 bark-server 同样规则
	deviceKeyPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)
)

func invalid(msg string) error { return errors.Join(ErrInvalid, errors.New(msg)) }

// Normalize 校验并规范化 Bark 配置（去空白、补默认服务器、去掉末尾斜杠）
func (c *BarkConfig) Normalize() error {
	c.ServerURL = strings.TrimRight(strings.TrimSpace(c.ServerURL), "/")
	c.DeviceKey = strings.TrimSpace(c.DeviceKey)
	if c.ServerURL == "" {
		c.ServerURL = DefaultBarkServer
	}
	u, err := url.Parse(c.ServerURL)
	if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" || u.RawQuery != "" || u.Fragment != "" || len(c.ServerURL) > 512 {
		return invalid("Bark 服务器地址必须是 http(s):// 开头的网址")
	}
	if c.DeviceKey != "" && !deviceKeyPattern.MatchString(c.DeviceKey) {
		return invalid("Bark Device Key 只能包含字母、数字、下划线与连字符")
	}
	return nil
}

func (s *Settings) Normalize() error {
	if err := s.Bark.Normalize(); err != nil {
		return err
	}
	if s.CourseLeadMinutes < 1 || s.CourseLeadMinutes > MaxCourseLeadMinutes {
		return invalid("上课提醒提前时间须为 1...120 分钟")
	}
	return nil
}
