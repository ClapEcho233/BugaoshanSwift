// Package chingaoguard 实现创高校园跑任务、北京时间调度及重启恢复。
package chingaoguard

import (
	cryptorand "crypto/rand"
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

type Schedule struct {
	Enabled   bool   `json:"enabled"`
	Time      string `json:"time"`
	Weekdays  []int  `json:"weekdays"` // 周一=1，周日=7
	StartDate string `json:"start_date,omitempty"`
	EndDate   string `json:"end_date,omitempty"`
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
	if !s.Enabled && s.Time == "" && len(s.Weekdays) == 0 && s.StartDate == "" && s.EndDate == "" {
		return nil
	}
	parsed, err := time.Parse("15:04", s.Time)
	if err != nil || parsed.Format("15:04") != s.Time || len(s.Weekdays) == 0 {
		return invalid("定时配置需要 HH:mm 时间和至少一个星期日编号")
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

// slot 只在目标分钟内触发，错过不追补；同一北京日期只有一个持久化任务键。
func (s Schedule) slot(now time.Time) string {
	now = now.In(beijing)
	date := now.Format("2006-01-02")
	if !s.Enabled || now.Format("15:04") != s.Time || (s.StartDate != "" && date < s.StartDate) || (s.EndDate != "" && date > s.EndDate) {
		return ""
	}
	day := (int(now.Weekday())+6)%7 + 1
	for _, d := range s.Weekdays {
		if d == day {
			return "schedule/" + date
		}
	}
	return ""
}

func (s Schedule) next(now time.Time) int64 {
	if !s.Enabled {
		return 0
	}
	clock, err := time.Parse("15:04", s.Time)
	if err != nil {
		return 0
	}
	base := now.In(beijing)
	if s.StartDate != "" && base.Format("2006-01-02") < s.StartDate {
		base, _ = time.ParseInLocation("2006-01-02", s.StartDate, beijing)
	}
	for offset := 0; offset <= 7; offset++ {
		date := base.AddDate(0, 0, offset)
		candidate := time.Date(date.Year(), date.Month(), date.Day(), clock.Hour(), clock.Minute(), 0, 0, beijing)
		if candidate.After(now) && s.slot(candidate) != "" {
			return candidate.UnixMilli()
		}
	}
	return 0
}
