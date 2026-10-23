// Package chingaoguard 实现创高校园跑任务、北京时间调度及重启恢复。
package chingaoguard

import (
	"crypto/hmac"
	cryptorand "crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"math"
	"math/big"
	"time"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/chingao"
)

func distanceTargetRange(field chingao.Field, capacity float64) (float64, float64) {
	minimumKM := field.MinDistanceKM
	if minimumKM <= 0 {
		minimumKM = 3
	}
	return minimumKM*1000 + 20, math.Min(minimumKM*1000+50, math.Floor(capacity))
}

// 多跑 20...50 米作为余量；目标只选一次，时长由轨迹达到目标的时刻决定。
func naturalDistanceTarget(field chingao.Field, capacity float64) (float64, error) {
	low, high := distanceTargetRange(field, capacity)
	if high < low {
		return 0, errors.New("时长上限不足以跑到最低里程并留出 20 米余量，请提高上限或调整速度")
	}
	index, err := cryptorand.Int(cryptorand.Reader, big.NewInt(int64(math.Floor(high-low))+1))
	if err != nil {
		return 0, errors.New("生成目标里程随机数失败")
	}
	return low + float64(index.Int64()), nil
}

var (
	ErrValidation = errors.New("创高守护参数错误")
	ErrPending    = errors.New("创高记录中暂未找到本次运动，未重新提交")
	beijing       = time.FixedZone("Asia/Shanghai", 8*60*60)
)

func invalid(message string) error { return fmt.Errorf("%w: %s", ErrValidation, message) }

// MaxJitterMinutes 定时波动上限：前后各一小时足以打散开始时刻，再大就等于换了时段。
const MaxJitterMinutes = 60

type Schedule struct {
	Enabled bool   `json:"enabled"`
	Time    string `json:"time"`
	// JitterMinutes 每天在 Time 前后各 N 分钟内随机选定开始时刻（精确到秒），0 = 准点。
	// 不加 omitempty：App 据状态回包里有无此字段判断服务端是否支持波动。
	JitterMinutes int    `json:"jitter_minutes"`
	Weekdays      []int  `json:"weekdays"` // 周一=1，周日=7
	StartDate     string `json:"start_date,omitempty"`
	EndDate       string `json:"end_date,omitempty"`
}

type Config struct {
	RouteID string `json:"route_id"`
	FieldID int    `json:"field_id"`
	// DurationSeconds 为安全上限；达到目标里程且满足场地最短时间即结束。
	Options  chingao.Options `json:"options"`
	Schedule Schedule        `json:"schedule"`
}

func (c Config) Validate() error {
	if c.RouteID == "" || c.FieldID <= 0 {
		return invalid("必须选择路线和运动场地")
	}
	o := c.Options
	if math.IsNaN(o.SpeedKMH) || math.IsInf(o.SpeedKMH, 0) || o.SpeedKMH <= 0 || o.SpeedKMH > 40 ||
		math.IsNaN(o.Cadence) || math.IsInf(o.Cadence, 0) || o.Cadence <= 0 || o.Cadence > 300 ||
		o.DurationSeconds < 2 || o.DurationSeconds > 7200 || o.DurationSeconds%2 != 0 {
		return invalid("速度须为 (0,40] km/h，步频须为 (0,300] 步/分，时长须为 2...7200 的偶数秒")
	}
	if o.CoordinateSystem != "" {
		return invalid("坐标系由上传路线指定，无需在 options 中设置")
	}
	s := c.Schedule
	if !s.Enabled && s.Time == "" && s.JitterMinutes == 0 && len(s.Weekdays) == 0 && s.StartDate == "" && s.EndDate == "" {
		return nil
	}
	parsed, err := time.Parse("15:04", s.Time)
	if err != nil || parsed.Format("15:04") != s.Time || len(s.Weekdays) == 0 {
		return invalid("定时配置需要 HH:mm 时间和至少一个星期日编号")
	}
	if s.JitterMinutes < 0 || s.JitterMinutes > MaxJitterMinutes {
		return invalid(fmt.Sprintf("jitter_minutes 须为 0...%d", MaxJitterMinutes))
	}
	// 波动窗口限定在同一北京日内，开始时刻才能唯一归属到当天的星期与日期范围。
	if minute := parsed.Hour()*60 + parsed.Minute(); minute-s.JitterMinutes < 0 || minute+s.JitterMinutes > 23*60+59 {
		return invalid("定时时刻加减波动后不能跨过午夜")
	}
	seen := map[int]bool{}
	for _, day := range s.Weekdays {
		if day < 1 || day > 7 || seen[day] {
			return invalid("weekdays 必须为不重复的 1...7（周一至周日）")
		}
		seen[day] = true
	}
	for _, date := range []string{s.StartDate, s.EndDate} {
		if date == "" {
			continue
		}
		p, err := time.Parse("2006-01-02", date)
		if err != nil || p.Format("2006-01-02") != date {
			return invalid("日期必须为 yyyy-MM-dd")
		}
	}
	if s.StartDate != "" && s.EndDate != "" && s.EndDate < s.StartDate {
		return invalid("结束日期不能早于开始日期")
	}
	return nil
}

// jitterSeedLabel 从 KEK 派生波动种子：外部无法预测，同一实例每天的开始时刻在重启前后一致。
const jitterSeedLabel = "chingao schedule jitter v1"

func jitterSeed(kek []byte) []byte {
	mac := hmac.New(sha256.New, kek)
	mac.Write([]byte(jitterSeedLabel))
	return mac.Sum(nil)
}

// at 返回某个北京日期的计划开始时刻；不在所选星期或日期范围内时返回 false。
// 波动偏移由 HMAC(种子, 日期) 均匀落在 [-N, +N] 分钟（按秒），不持久化也能在 slot 与 next 间保持一致。
func (s Schedule) at(day time.Time, seed []byte) (time.Time, bool) {
	clock, err := time.Parse("15:04", s.Time)
	if !s.Enabled || err != nil {
		return time.Time{}, false
	}
	day = day.In(beijing)
	date := day.Format("2006-01-02")
	if (s.StartDate != "" && date < s.StartDate) || (s.EndDate != "" && date > s.EndDate) {
		return time.Time{}, false
	}
	weekday := (int(day.Weekday())+6)%7 + 1
	matched := false
	for _, d := range s.Weekdays {
		matched = matched || d == weekday
	}
	if !matched {
		return time.Time{}, false
	}
	planned := time.Date(day.Year(), day.Month(), day.Day(), clock.Hour(), clock.Minute(), 0, 0, beijing)
	if s.JitterMinutes > 0 {
		mac := hmac.New(sha256.New, seed)
		mac.Write([]byte(date))
		span := uint64(2*s.JitterMinutes*60 + 1)
		offset := int64(binary.BigEndian.Uint64(mac.Sum(nil))%span) - int64(s.JitterMinutes*60)
		planned = planned.Add(time.Duration(offset) * time.Second)
	}
	return planned, true
}

// slot 只在计划时刻起的一分钟内触发，错过不追补；同一北京日期只有一个持久化任务键。
func (s Schedule) slot(now time.Time, seed []byte) string {
	now = now.In(beijing)
	planned, ok := s.at(now, seed)
	if !ok || now.Before(planned) || !now.Before(planned.Add(time.Minute)) {
		return ""
	}
	return scheduleKey(planned)
}

func scheduleKey(planned time.Time) string {
	return "schedule/" + planned.In(beijing).Format("2006-01-02")
}

// next 返回下一次计划开始时刻（毫秒）；done 报告某日的定时键是否已有任务（改配置后当天不会再跑）。
func (s Schedule) next(now time.Time, seed []byte, done func(key string) bool) int64 {
	if !s.Enabled {
		return 0
	}
	base := now.In(beijing)
	if s.StartDate != "" && base.Format("2006-01-02") < s.StartDate {
		base, _ = time.ParseInLocation("2006-01-02", s.StartDate, beijing)
	}
	for offset := 0; offset <= 7; offset++ {
		planned, ok := s.at(base.AddDate(0, 0, offset), seed)
		if ok && planned.After(now) && (done == nil || !done(scheduleKey(planned))) {
			return planned.UnixMilli()
		}
	}
	return 0
}
