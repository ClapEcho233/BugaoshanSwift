package zhjw

import (
	"context"
	"strings"
	"time"
)

// 组合操作：选一门、退一门（Swift CourseSelector 的移植）

// SelectKind 选一门的结果
type SelectKind int

const (
	// Selected 已在已选课程里确认（Hit 是那一条）
	Selected SelectKind = iota
	// Closed 选课未开放（Message 是教务原话）
	Closed
	// Failed 被拒（Message 是教务原话，Failure 是处理方式）
	Failed
	// Unconfirmed 提交被受理，但轮询后没在已选课程里找到（Message 是结果说明）
	Unconfirmed
)

type SelectOutcome struct {
	Kind    SelectKind
	Hit     SelectedCourse
	Message string
	Failure FailureKind
}

// DropKind 退一门的结果
type DropKind int

const (
	Dropped DropKind = iota
	DropClosed
	DropFailed
)

type DropOutcome struct {
	Kind    DropKind
	Message string
}

// Report 结果 + 确认时拉到的最新已选课程（没拉到为 nil）
type Report[T any] struct {
	Outcome  T
	Selected []SelectedCourse
	// Pending 提交已受理、轮询完了还没处理好时的 redisKey：之后接着查它，不要重复提交
	Pending string
}

// Selector 选课与退课的完整步骤；OCR 返回原样识别结果（取末 4 位在这里做）
type Selector struct {
	API   API
	OCR   func(ctx context.Context, image []byte) (string, error)
	Sleep func(ctx context.Context, d time.Duration) error
	// NoWait 提交受理后不等结果，直接返回 Unconfirmed + Report.Pending，由调用方接着查
	NoWait bool
	// Ready 提前备好的 token 与验证码：第一次提交用它，没通过再现取
	Ready *Prepared
}

// Prepared 提前取好的选课首页与识别好的验证码（验证码绑会话、只能用一次）
type Prepared struct {
	Phase Phase
	Code  string
}

// Prepare 备好下一次提交要用的 token 与验证码；选课未开放或没认出来时返回 nil
func (s Selector) Prepare(ctx context.Context) (*Prepared, error) {
	phase, err := s.API.FetchPhase(ctx)
	if err != nil || !phase.Open() {
		return nil, err
	}
	code, err := s.recognizeCaptcha(ctx)
	if err != nil || code == "" {
		return nil, err
	}
	return &Prepared{Phase: phase, Code: code}, nil
}

const (
	CaptchaAttempts = 3
	ResultPolls     = 10
)

// SleepContext 可被取消的等待（Selector.Sleep 的生产实现）
func SleepContext(ctx context.Context, d time.Duration) error {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}

// NormalizeCaptcha 识别结果只留数字与小写字母、取末 4 位（干扰线偶尔被认成多出的字符）
func NormalizeCaptcha(raw string) string {
	var b []rune
	for _, r := range strings.ToLower(raw) {
		if (r >= '0' && r <= '9') || (r >= 'a' && r <= 'z') {
			b = append(b, r)
		}
	}
	if len(b) < 4 {
		return ""
	}
	return string(b[len(b)-4:])
}

func (s Selector) recognizeCaptcha(ctx context.Context) (string, error) {
	for range CaptchaAttempts {
		image, err := s.API.FetchCaptcha(ctx)
		if err != nil {
			return "", err
		}
		raw, err := s.OCR(ctx, image)
		if err != nil {
			if ctx.Err() != nil {
				return "", ctx.Err()
			}
			continue
		}
		if code := NormalizeCaptcha(raw); code != "" {
			return code, nil
		}
	}
	return "", nil
}

// Select 取 token → 识别验证码 → 提交（验证码错换一张，共 3 次）→ 轮询结果 → 查已选课程确认
func (s Selector) Select(ctx context.Context, target ClassRef, planNumber string) (Report[SelectOutcome], error) {
	lastCaptchaMessage := "验证码识别失败"
	if s.Ready != nil {
		response, err := s.API.Submit(ctx, SubmitForm(target, firstNonEmpty(planNumber, s.Ready.Phase.PlanNumber), s.Ready.Code, s.Ready.Phase.Token))
		if err != nil {
			return Report[SelectOutcome]{}, err
		}
		if response.RedisKey != "" {
			return s.confirm(ctx, target, response)
		}
	}
	for attempt := 1; attempt <= CaptchaAttempts; attempt++ {
		phase, err := s.API.FetchPhase(ctx)
		if err != nil {
			return Report[SelectOutcome]{}, err
		}
		if !phase.Open() {
			return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Closed, Message: phase.Notice}}, nil
		}
		code, err := s.recognizeCaptcha(ctx)
		if err != nil {
			return Report[SelectOutcome]{}, err
		}
		if code == "" {
			return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Failed, Message: lastCaptchaMessage, Failure: FailureCaptcha}}, nil
		}
		plan := firstNonEmpty(planNumber, phase.PlanNumber)
		response, err := s.API.Submit(ctx, SubmitForm(target, plan, code, phase.Token))
		if err != nil {
			return Report[SelectOutcome]{}, err
		}
		if response.RedisKey == "" {
			kind := Classify(response.Message)
			if kind == FailureCaptcha && attempt < CaptchaAttempts {
				lastCaptchaMessage = response.Message
				continue
			}
			if kind == FailureClosed {
				return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Closed, Message: response.Message}}, nil
			}
			return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Failed, Message: response.Message, Failure: kind}}, nil
		}
		return s.confirm(ctx, target, response)
	}
	return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Failed, Message: lastCaptchaMessage, Failure: FailureCaptcha}}, nil
}

// confirm 提交受理后：轮询结果 → 查已选课程确认
func (s Selector) confirm(ctx context.Context, target ClassRef, response SubmitResponse) (Report[SelectOutcome], error) {
	var messages []string
	rejection, pending := "", response.RedisKey
	polls := ResultPolls
	if s.NoWait {
		polls = 0
	}
	for range polls {
		if err := s.Sleep(ctx, time.Second); err != nil {
			return Report[SelectOutcome]{}, err
		}
		status, err := s.API.QueryResult(ctx, response.RedisKey, 1)
		if err != nil {
			return Report[SelectOutcome]{}, err
		}
		if len(status.Messages) > 0 {
			messages = status.Messages
		}
		if status.Finished {
			rejection, pending = status.Rejection(), ""
			break
		}
	}
	list, err := s.API.QueryCourses(ctx, target.CourseID)
	if err != nil {
		return Report[SelectOutcome]{}, err
	}
	if hit, ok := list.FindSelected(target.CourseID, target.ClassID); ok {
		return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Selected, Hit: hit}, Selected: list.Selected}, nil
	}
	// 教务处理完并给了拒绝原话：按原话分类（院系限制等不再重试，余量不足下一轮再试）
	if rejection != "" {
		kind := Classify(rejection)
		if kind == FailureClosed {
			return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Closed, Message: rejection}, Selected: list.Selected}, nil
		}
		return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Failed, Message: rejection, Failure: kind}, Selected: list.Selected}, nil
	}
	note := strings.Join(messages, "；")
	if note == "" {
		note = "提交后没有在已选课程里找到"
	}
	return Report[SelectOutcome]{Outcome: SelectOutcome{Kind: Unconfirmed, Message: note}, Selected: list.Selected, Pending: pending}, nil
}

// Drop 取退课页 token → 退课 → 查已选课程确认已不在
func (s Selector) Drop(ctx context.Context, course SelectedCourse, planNumber string) (Report[DropOutcome], error) {
	phase, err := s.API.FetchDropPhase(ctx)
	if err != nil {
		return Report[DropOutcome]{}, err
	}
	if !phase.Open() {
		return Report[DropOutcome]{Outcome: DropOutcome{Kind: DropClosed, Message: phase.Notice}}, nil
	}
	plan := firstNonEmpty(course.PlanNumber, planNumber, phase.PlanNumber)
	response, err := s.API.Drop(ctx, DropForm(course.CourseID, course.ClassID, plan, phase.Token))
	if err != nil {
		return Report[DropOutcome]{}, err
	}
	list, err := s.API.QueryCourses(ctx, course.CourseID)
	if err != nil {
		return Report[DropOutcome]{}, err
	}
	if list.Selected != nil {
		if _, still := list.FindSelected(course.CourseID, course.ClassID); !still {
			return Report[DropOutcome]{Outcome: DropOutcome{Kind: Dropped}, Selected: list.Selected}, nil
		}
	}
	if Classify(response.Message) == FailureClosed {
		return Report[DropOutcome]{Outcome: DropOutcome{Kind: DropClosed, Message: response.Message}, Selected: list.Selected}, nil
	}
	message := response.Message
	if response.OK {
		message = "退课后仍在已选课程里"
	}
	return Report[DropOutcome]{Outcome: DropOutcome{Kind: DropFailed, Message: message}, Selected: list.Selected}, nil
}
