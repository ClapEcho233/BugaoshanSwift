// Package courseguard 上课前提醒：App 按「当前课表」把未来每节课换算成北京时间绝对时刻上传
// （教学周、节次时间都以 App 为准，服务端不重复实现这套口径），这里只在上课前 N 分钟推送一次。
package courseguard

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/ClapEcho233/BugaoshanSwift/server/internal/httpclient"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/notify"
	"github.com/ClapEcho233/BugaoshanSwift/server/internal/store"
)

// Entry App 上传的一节课（时刻为 UTC 毫秒）
type Entry struct {
	StartAt  int64  `json:"start_at"`
	EndAt    int64  `json:"end_at"`
	Name     string `json:"name"`
	Location string `json:"location"`
	Teacher  string `json:"teacher"`
}

const (
	// MaxEntries 一学期课程上限（20 周 × 每周几十节绰绰有余）
	MaxEntries   = 3000
	maxTextBytes = 200
	tickInterval = 15 * time.Second
)

var (
	ErrInvalid = errors.New("课程数据无效")
	beijing    = time.FixedZone("Asia/Shanghai", 8*60*60)
)

type Engine struct {
	store  *store.Store
	center notify.Center
	log    httpclient.Logger
	now    func() time.Time
	// pruneAt 下次清理已结束课程与过期去重记录的时刻
	pruneAt time.Time
}

func New(st *store.Store, center notify.Center, log httpclient.Logger) *Engine {
	return &Engine{store: st, center: center, log: log, now: time.Now}
}

// Replace 整体替换已上传的课程；已结束的课不保存
func (e *Engine) Replace(scheduleName string, entries []Entry) (int, error) {
	if len(entries) > MaxEntries {
		return 0, fmt.Errorf("%w: 最多上传 %d 节课", ErrInvalid, MaxEntries)
	}
	if len(scheduleName) > maxTextBytes || !utf8.ValidString(scheduleName) {
		return 0, fmt.Errorf("%w: 课表名称过长", ErrInvalid)
	}
	now := e.now().UnixMilli()
	rows := make([]store.CourseReminder, 0, len(entries))
	for _, entry := range entries {
		name := strings.TrimSpace(entry.Name)
		if name == "" || entry.EndAt <= entry.StartAt || entry.EndAt-entry.StartAt > 12*time.Hour.Milliseconds() {
			return 0, fmt.Errorf("%w: 课程名称为空或起止时刻不合理", ErrInvalid)
		}
		for _, text := range []string{name, entry.Location, entry.Teacher} {
			if len(text) > maxTextBytes || !utf8.ValidString(text) {
				return 0, fmt.Errorf("%w: 课程名称、地点或教师过长", ErrInvalid)
			}
		}
		if entry.EndAt <= now {
			continue
		}
		rows = append(rows, store.CourseReminder{
			StartAt: entry.StartAt, EndAt: entry.EndAt, Name: name,
			Location: strings.TrimSpace(entry.Location), Teacher: strings.TrimSpace(entry.Teacher),
		})
	}
	if err := e.store.ReplaceCourseReminders(rows, scheduleName, now); err != nil {
		return 0, err
	}
	e.store.Audit(store.SingleUserID, "course_reminders_uploaded", fmt.Sprintf("count=%d", len(rows)))
	return len(rows), nil
}

func (e *Engine) Summary() (store.CourseReminderSummary, error) {
	return e.store.CourseReminderSummary(e.now().UnixMilli())
}

// Run 每 15 秒检查一次（阻塞到 ctx 取消）
func (e *Engine) Run(ctx context.Context) {
	ticker := time.NewTicker(tickInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			e.Tick(ctx)
		}
	}
}

// Tick 推送上课时刻落在 (now, now + 提前量] 内、尚未提醒过的课。
// 服务重启后同样只提醒一次（去重记录持久化）；课已开始就不再补发
func (e *Engine) Tick(ctx context.Context) {
	now := e.now()
	if now.After(e.pruneAt) {
		e.pruneAt = now.Add(time.Hour)
		_ = e.store.PruneCourseReminders(now.Add(-24 * time.Hour).UnixMilli())
		_ = e.store.PruneNotified(now.Add(-60 * 24 * time.Hour).UnixMilli())
	}
	settings := e.center.Settings()
	if !settings.Bark.Configured() || !settings.Categories.Course {
		return
	}
	lead := time.Duration(settings.CourseLeadMinutes) * time.Minute
	due, err := e.store.DueCourseReminders(now.UnixMilli(), now.Add(lead).UnixMilli())
	if err != nil {
		e.log.Error("读取上课提醒失败: %v", err)
		return
	}
	for _, c := range due {
		fresh, err := e.store.MarkNotified(reminderKey(c))
		if err != nil || !fresh {
			continue
		}
		e.center.Notify(ctx, message(c, now))
	}
}

// reminderKey 同一时刻同名同地点的课只提醒一次（App 重新上传课表不会重复提醒）
func reminderKey(c store.CourseReminder) string {
	digest := sha256.Sum256([]byte(c.Name + "\x00" + c.Location))
	return fmt.Sprintf("course/%d/%s", c.StartAt, hex.EncodeToString(digest[:8]))
}

// SampleMessage 一节 15 分钟后开始的示例课（开发者页推送测试，与正式提醒同一模板）
func SampleMessage(now time.Time) notify.Message {
	start := now.Truncate(time.Minute).Add(15 * time.Minute)
	return message(store.CourseReminder{
		StartAt: start.UnixMilli(), EndAt: start.Add(95 * time.Minute).UnixMilli(),
		Name: "高等数学", Location: "江安一教A101", Teacher: "张老师",
	}, now.Truncate(time.Minute))
}

func message(c store.CourseReminder, now time.Time) notify.Message {
	start := time.UnixMilli(c.StartAt)
	minutes := int((start.Sub(now) + time.Minute - time.Millisecond) / time.Minute) // 向上取整
	title := fmt.Sprintf("%d 分钟后上课：%s", minutes, c.Name)
	if minutes <= 1 {
		title = "即将上课：" + c.Name
	}
	parts := []string{start.In(beijing).Format("15:04") + "–" + time.UnixMilli(c.EndAt).In(beijing).Format("15:04")}
	for _, text := range []string{c.Location, c.Teacher} {
		if text != "" {
			parts = append(parts, text)
		}
	}
	return notify.Message{Category: notify.Course, Title: title, Body: strings.Join(parts, " · ")}
}
