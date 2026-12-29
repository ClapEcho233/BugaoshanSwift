// Package zhjw 教务系统（zhjw.scu.edu.cn）「自由选课」客户端：SSO 中继、课程列表与余量、
// 选课（验证码 + 提交 + 结果轮询）、退课。供 xkguard 在守护服务器上抢课。
//
// 是 Swift 版 Features/Academic/CourseSelect/CourseSelectModels.swift 与 CourseSelectApiService.swift
// 的 Go 移植：表单、解析与失败分类逐条对应，改一侧同步另一侧；两侧测试用同一份真实回包脱敏 fixture
// （testdata/ 与 BugaoshanSwiftTests/Fixtures/course_select_*）与同一组期望值。
// 字段语义见 docs/agents/reverse-apis.md「选课」。
package zhjw

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf16"
)

// ClassSession 一个上课时段（课程列表里同一课堂按时段拆成多行，每行一个时段）
type ClassSession struct {
	Weekday      int    `json:"weekday"`       // 星期 1...7（skxq）
	StartSection int    `json:"start_section"` // 起始节次（skjc）
	Length       int    `json:"length"`        // 连续节数（cxjc，缺省 1）
	Weeks        string `json:"weeks"`         // 周次说明（zcsm）
	Campus       string `json:"campus"`        // xqm
	Building     string `json:"building"`      // jxlm
	Room         string `json:"room"`          // jasm
}

// OfferedClass 可选的一个课堂（课程号 + 课序号）
type OfferedClass struct {
	CourseID    string         `json:"course_id"`   // kch
	ClassID     string         `json:"class_id"`    // kxh
	Term        string         `json:"term"`        // zxjxjhh，提交时拼进 kcIds
	Name        string         `json:"name"`        // kcm
	Credits     float64        `json:"credits"`     // xf
	Teacher     string         `json:"teacher"`     // skjs
	Department  string         `json:"department"`  // kkxsjc
	Category    string         `json:"category"`    // kclbmc / kclbmc2
	ExamType    string         `json:"exam_type"`   // kslxmc
	Campus      string         `json:"campus"`      // kkxqm
	Remaining   int            `json:"remaining"`   // bkskyl：志愿式超额报名时为负数
	Capacity    int            `json:"capacity"`    // bkskrl
	ModeCode    string         `json:"mode_code"`   // xkmsdm：01 直选式 / 02 志愿式
	ModeName    string         `json:"mode_name"`   // xkmssm
	Restriction string         `json:"restriction"` // xkxzsm
	Sessions    []ClassSession `json:"sessions"`
}

// HasSeat 有余量才值得提交
func (c OfferedClass) HasSeat() bool { return c.Remaining > 0 }

func (c OfferedClass) Ref() ClassRef {
	return ClassRef{CourseID: c.CourseID, ClassID: c.ClassID, Term: c.Term, Name: c.Name}
}

// SelectedCourse 已选课程（课程列表回包的 yxkclist）
type SelectedCourse struct {
	CourseID   string  `json:"course_id"`
	ClassID    string  `json:"class_id"`
	Term       string  `json:"term"`
	Name       string  `json:"name"`
	Teacher    string  `json:"teacher"`
	Credits    float64 `json:"credits"`
	Property   string  `json:"property"`    // 必修 / 选修 / 任选
	StatusCode string  `json:"status_code"` // 008 拟选、016 置入（实测）
	StatusName string  `json:"status_name"`
	PlanNumber string  `json:"plan_number"` // programPlanNumber：提交 / 退课表单的 fajhh
}

func (c SelectedCourse) Ref() ClassRef {
	return ClassRef{CourseID: c.CourseID, ClassID: c.ClassID, Term: c.Term, Name: c.Name}
}

// ClassRef 提交 / 退课要用的课堂标识
type ClassRef struct {
	CourseID string `json:"course_id"`
	ClassID  string `json:"class_id"`
	Term     string `json:"term"`
	Name     string `json:"name"`
}

// CourseList 课程列表查询（freeCourse/courseList）的结果
type CourseList struct {
	Classes []OfferedClass
	// Selected 回包缺 yxkclist 时为 nil（不当作「一门没选」）；有但为空时是非 nil 的空切片
	Selected []SelectedCourse
}

// PlanNumber 培养方案号：取已选课程里的 programPlanNumber
func (l CourseList) PlanNumber() string {
	for _, c := range l.Selected {
		if c.PlanNumber != "" {
			return c.PlanNumber
		}
	}
	return ""
}

// FindSelected 已选课程里的某个课堂
func (l CourseList) FindSelected(courseID, classID string) (SelectedCourse, bool) {
	for _, c := range l.Selected {
		if c.CourseID == courseID && c.ClassID == classID {
			return c, true
		}
	}
	return SelectedCourse{}, false
}

// Phase 选课首页 / 退课页的状态：Token 非空即开放；否则 Notice 是教务提示原文
type Phase struct {
	Token      string
	PlanNumber string
	Notice     string
}

func (p Phase) Open() bool { return p.Token != "" }

// SubmitResponse 提交选课的回包：RedisKey 非空即进入排队；否则 Message 是教务原话
type SubmitResponse struct {
	RedisKey string
	Message  string
}

// DropResponse 退课回包（最终以已选列表为准）
type DropResponse struct {
	OK      bool
	Message string
}

// ResultStatus 选课结果查询：Finished 只表示处理完了，不代表选上
type ResultStatus struct {
	Finished bool
	// Messages 结果说明（去掉了「课程号_课序号:」前缀）
	Messages []string
}

// SuccessMarker 成功的说明都含这几个字（实测「选课成功！」，前端同样按它判断）
const SuccessMarker = "选课成功"

// Rejection 处理完了且说明不是「选课成功」：教务拒绝的原话（实测「对不起，您不满足课程学生院系的要求！」）；否则为空
func (r ResultStatus) Rejection() string {
	if !r.Finished {
		return ""
	}
	for _, message := range r.Messages {
		if !strings.Contains(message, SuccessMarker) {
			return message
		}
	}
	return ""
}

// FailureKind 失败原文的处理方式
type FailureKind int

const (
	FailureRetry     FailureKind = iota // 余量不足等：下一轮再试
	FailureCaptcha                      // 验证码错：换一张重试
	FailureClosed                       // 非选课阶段 / 不在选课时间
	FailurePermanent                    // 已选、冲突、学分上限、不符合限制等：停下这门课等用户处理
)

var (
	// 「处理中」「重复提交」：上一次提交还在教务的队列里（「该课堂已提交，正在处理中，请勿重复提交！」），等它出结果，不是拒绝
	retryWords     = []string{"处理中", "重复提交", "余量", "已满", "选满", "名额", "人数", "容量", "繁忙", "稍后", "频繁"}
	permanentWords = []string{"已选", "已经选", "冲突", "学分", "上限", "不允许", "不能选", "不可选", "限选",
		"重复", "超出", "不符合", "不满足", "没有权限", "无权"}
)

// IsPending 上一次提交还在教务的队列里
func IsPending(message string) bool {
	return strings.Contains(message, "处理中") || strings.Contains(message, "重复提交")
}

// Classify 按关键字分类（2026-12-16 实测到的拒绝原文：「对不起，您不满足课程学生院系的要求！」；其余按常见措辞，未知一律下一轮再试）
func Classify(message string) FailureKind {
	// 「校验失败！」：2026-12-29 选课页临时打开验证码框之后才出现，换一张再交就受理
	if strings.Contains(message, "验证码") || strings.Contains(message, "校验失败") {
		return FailureCaptcha
	}
	for _, word := range []string{"非选课阶段", "选课时间", "选课未开始", "选课已结束"} {
		if strings.Contains(message, word) {
			return FailureClosed
		}
	}
	for _, word := range retryWords {
		if strings.Contains(message, word) {
			return FailureRetry
		}
	}
	for _, word := range permanentWords {
		if strings.Contains(message, word) {
			return FailurePermanent
		}
	}
	return FailureRetry
}

// MARK: - 编码

// KcIds `课程号_课序号_学期号`（前端 xuanze() 同式）
func KcIds(courseID, classID, term string) string {
	return courseID + "_" + classID + "_" + term
}

// Kcms `课程名_课序号` 逐个 UTF-16 码元的十进制值，每个后面跟一个逗号（前端 JS charCodeAt 语义）
func Kcms(name, classID string) string {
	var b strings.Builder
	for _, unit := range utf16.Encode([]rune(name + "_" + classID)) {
		b.WriteString(strconv.Itoa(int(unit)))
		b.WriteByte(',')
	}
	return b.String()
}

type field struct{ key, value string }

// encode 非保留字符全编码、空格为 +（与 Swift FormEncoding 一致）
func encode(fields []field) string {
	parts := make([]string, len(fields))
	for i, f := range fields {
		parts[i] = f.key + "=" + url.QueryEscape(f.value)
	}
	return strings.Join(parts, "&")
}

// SubmitForm 提交选课的表单（参考脚本的字段 + 自由选课页表单里的 fj=0；fajhh 取培养方案号，取不到时留空）
func SubmitForm(target ClassRef, planNumber, captcha, token string) string {
	return encode([]field{
		{"dealType", "5"},
		{"fajhh", planNumber},
		{"fj", "0"},
		{"kcIds", KcIds(target.CourseID, target.ClassID, target.Term)},
		{"kcms", Kcms(target.Name, target.ClassID)},
		{"sj", "0_0"},
		{"kclbdm", ""},
		{"kzh", ""},
		{"xqh", ""},
		{"kclbdm2", ""},
		{"inputCode", captcha},
		{"tokenValue", token},
	})
}

// SelectedOnlyKeyword 只拉已选课程：按一个不存在的课程号查，课程为空、回包照样带 yxkclist
const SelectedOnlyKeyword = "000000000"

var courseIDPattern = regexp.MustCompile(`^[A-Za-z0-9]*[0-9][A-Za-z0-9]*$`)

// IsCourseID 全是数字字母且含数字：按课程号查，否则按课程名
func IsCourseID(text string) bool { return courseIDPattern.MatchString(text) }

// QueryForm 课程列表查询表单
func QueryForm(keyword string) string {
	trimmed := strings.TrimSpace(keyword)
	kch, kcm := "", trimmed
	if IsCourseID(trimmed) {
		kch, kcm = trimmed, ""
	}
	return encode([]field{
		{"kkxsh", ""}, {"kch", kch}, {"kcm", kcm}, {"skjs", ""}, {"xq", "0"}, {"jc", "0"},
		{"kclbdm", ""}, {"kclbdm2", ""}, {"vt", ""}, {"fj", ""},
	})
}

func DropForm(courseID, classID, planNumber, token string) string {
	return encode([]field{{"fajhh", planNumber}, {"kch", courseID}, {"kxh", classID}, {"tokenValue", token}})
}

// ResultForm kcNum 按提交的课程门数（参考脚本传的是课序号，对 01 号课堂恰好等于 1）
func ResultForm(redisKey string, courseCount int) string {
	return encode([]field{{"kcNum", strconv.Itoa(courseCount)}, {"redisKey", redisKey}})
}

// MARK: - 解析

// ErrFormat 回包结构不认识
var ErrFormat = errors.New("选课课程列表格式异常")

func decodeObject(body string) (map[string]any, error) {
	d := json.NewDecoder(bytes.NewReader([]byte(body)))
	d.UseNumber()
	var object map[string]any
	if err := d.Decode(&object); err != nil || object == nil {
		return nil, fmt.Errorf("%w：不是 JSON 对象", ErrFormat)
	}
	return object, nil
}

func decodeArray(text string) []map[string]any {
	d := json.NewDecoder(strings.NewReader(text))
	d.UseNumber()
	var list []any
	if d.Decode(&list) != nil {
		return nil
	}
	return objects(list)
}

func objects(list []any) []map[string]any {
	out := make([]map[string]any, 0, len(list))
	for _, item := range list {
		if m, ok := item.(map[string]any); ok {
			out = append(out, m)
		}
	}
	return out
}

// ParseCourseList 课程列表回包：rwRxkZlList（同一课堂按时段多行，合并）+ yxkclist（JSON 字符串）
func ParseCourseList(body string) (CourseList, error) {
	root, err := decodeObject(body)
	if err != nil {
		return CourseList{}, err
	}
	rowsAny, ok := root["rwRxkZlList"]
	if !ok {
		return CourseList{}, fmt.Errorf("%w（缺少 rwRxkZlList）", ErrFormat)
	}
	var rows []map[string]any
	switch v := rowsAny.(type) {
	case []any:
		rows = objects(v)
	case string:
		rows = decodeArray(v)
	}
	var order []string
	merged := map[string]*OfferedClass{}
	for _, row := range rows {
		courseID, classID := text(row["kch"]), text(row["kxh"])
		if courseID == "" || classID == "" {
			continue
		}
		term := text(row["zxjxjhh"])
		key := term + "_" + courseID + "_" + classID
		class, ok := merged[key]
		if !ok {
			order = append(order, key)
			class = &OfferedClass{
				CourseID:    courseID,
				ClassID:     classID,
				Term:        term,
				Name:        text(row["kcm"]),
				Credits:     number(row["xf"]),
				Teacher:     text(row["skjs"]),
				Department:  text(row["kkxsjc"]),
				Category:    firstNonEmpty(text(row["kclbmc"]), text(row["kclbmc2"])),
				ExamType:    text(row["kslxmc"]),
				Campus:      text(row["kkxqm"]),
				Remaining:   integer(row["bkskyl"], 0),
				Capacity:    integer(row["bkskrl"], 0),
				ModeCode:    text(row["xkmsdm"]),
				ModeName:    text(row["xkmssm"]),
				Restriction: restriction(text(row["xkxzsm"])),
				Sessions:    []ClassSession{},
			}
			merged[key] = class
		}
		if s, ok := session(row); ok && !containsSession(class.Sessions, s) {
			class.Sessions = append(class.Sessions, s)
		}
	}
	result := CourseList{Classes: make([]OfferedClass, 0, len(order))}
	for _, key := range order {
		result.Classes = append(result.Classes, *merged[key])
	}
	if raw, ok := root["yxkclist"]; ok {
		result.Selected = selectedCourses(raw)
	}
	return result, nil
}

// selectedCourses yxkclist：JSON 字符串（实测）或数组；元素同课表接口 xkxx 的课程对象
func selectedCourses(raw any) []SelectedCourse {
	var list []map[string]any
	switch v := raw.(type) {
	case []any:
		list = objects(v)
	case string:
		list = decodeArray(v)
	}
	out := []SelectedCourse{}
	for _, item := range list {
		id, _ := item["id"].(map[string]any)
		courseID, classID := text(id["coureNumber"]), text(id["coureSequenceNumber"])
		if courseID == "" || classID == "" {
			continue
		}
		out = append(out, SelectedCourse{
			CourseID:   courseID,
			ClassID:    classID,
			Term:       text(id["executiveEducationPlanNumber"]),
			Name:       text(item["courseName"]),
			Teacher:    text(item["attendClassTeacher"]),
			Credits:    number(item["unit"]),
			Property:   text(item["coursePropertiesName"]),
			StatusCode: text(item["selectCourseStatusCode"]),
			StatusName: text(item["selectCourseStatusName"]),
			PlanNumber: text(item["programPlanNumber"]),
		})
	}
	return out
}

// DefaultClosedNotice 页面上没有提示框时的说法
const DefaultClosedNotice = "当前不在选课时间"

// ParsePhase 选课首页 / 退课页：有 tokenValue 即开放；否则取提示框原文
func ParsePhase(html string) Phase {
	if token := tokenValue(html); token != "" {
		return Phase{Token: token, PlanNumber: pagePlanNumber(html)}
	}
	notice := alertText(html)
	if notice == "" {
		notice = DefaultClosedNotice
	}
	return Phase{Notice: notice}
}

var (
	reTokenInput  = regexp.MustCompile(`<input[^>]*tokenValue[^>]*>`)
	reTokenName   = regexp.MustCompile(`(name|id)\s*=\s*["']tokenValue["']`)
	reInputValue  = regexp.MustCompile(`value\s*=\s*["']([^"']*)["']`)
	rePlanLink    = regexp.MustCompile(`fajhh=(\d+)`)
	rePlanInput   = regexp.MustCompile(`<input[^>]*fajhh[^>]*>`)
	rePlanValue   = regexp.MustCompile(`value\s*=\s*["'](\d+)["']`)
	reAlert       = regexp.MustCompile(`(?s)<div[^>]*class=["'][^"']*alert[^"']*["'][^>]*>(.*?)</div>`)
	reButton      = regexp.MustCompile(`(?s)<button.*?</button>`)
	reScriptStyle = regexp.MustCompile(`(?s)<script.*?</script>|<style.*?</style>`)
	reTag         = regexp.MustCompile(`<[^>]+>`)
	reSpaces      = regexp.MustCompile(`\s+`)
)

func tokenValue(html string) string {
	for _, tag := range reTokenInput.FindAllString(html, -1) {
		if !reTokenName.MatchString(tag) {
			continue
		}
		if m := reInputValue.FindStringSubmatch(tag); m != nil && m[1] != "" {
			return m[1]
		}
	}
	return ""
}

func pagePlanNumber(html string) string {
	if m := rePlanLink.FindStringSubmatch(html); m != nil {
		return m[1]
	}
	for _, tag := range rePlanInput.FindAllString(html, -1) {
		if m := rePlanValue.FindStringSubmatch(tag); m != nil {
			return m[1]
		}
	}
	return ""
}

// alertText 提示框（class="alert …"）去掉关闭按钮与标签后的文字
func alertText(html string) string {
	m := reAlert.FindStringSubmatch(html)
	if m == nil {
		return ""
	}
	return stripTags(reButton.ReplaceAllString(m[1], ""))
}

func stripTags(html string) string {
	text := reScriptStyle.ReplaceAllString(html, "")
	text = reTag.ReplaceAllString(text, " ")
	text = strings.ReplaceAll(text, "&nbsp;", " ")
	return strings.TrimSpace(reSpaces.ReplaceAllString(text, " "))
}

// NoResult 教务没给出说法
const NoResult = "教务未返回结果"

func pageMessage(body string) string {
	text := alertText(body)
	if text == "" {
		text = stripTags(body)
	}
	if text == "" {
		return NoResult
	}
	if r := []rune(text); len(r) > 200 {
		text = string(r[:200])
	}
	return text
}

// ParseSubmit 提交回包：JSON {"result":"ok","redisKey":"学号:毫秒","token":"…"}（2026-12-16 实测；token 是下一次可用的
// tokenValue，这里不用，每次提交前照旧取选课首页）；失败时 result 等字段是原话。
// 不是 JSON（比如被重定向到提示页）时取页面文字
func ParseSubmit(body string) SubmitResponse {
	object, err := decodeObject(body)
	if err != nil {
		return SubmitResponse{Message: pageMessage(body)}
	}
	result := text(object["result"])
	if result == "ok" {
		if key := text(object["redisKey"]); key != "" {
			return SubmitResponse{RedisKey: key}
		}
		result = ""
	}
	message := firstNonEmpty(result, text(object["msg"]), text(object["message"]))
	if message == "" {
		message = NoResult
	}
	return SubmitResponse{Message: message}
}

// ParseResult 结果查询。实测（2026-12-16）：{"result":["","101075020_01: 选课成功！"],"isFinish":true,"schoolId":"100006"}，
// 拒绝时 "316102010_02:对不起，您不满足课程学生院系的要求！"（冒号后有无空格都见过）。
// result 是数组、首项为空串，每项「课程号_课序号:说明」；也兼容字符串与 msg/message
func ParseResult(body string) ResultStatus {
	object, err := decodeObject(body)
	if err != nil {
		return ResultStatus{}
	}
	var messages []string
	for _, key := range []string{"result", "msg", "message"} {
		if list, ok := object[key].([]any); ok {
			for _, item := range list {
				if s := ResultText(text(item)); s != "" {
					messages = append(messages, s)
				}
			}
		} else if s := ResultText(text(object[key])); s != "" {
			messages = append(messages, s)
		}
	}
	return ResultStatus{Finished: boolean(object["isFinish"]), Messages: messages}
}

var reResultPrefix = regexp.MustCompile(`^\s*[A-Za-z0-9]+_[A-Za-z0-9]+\s*[:：]\s*(.*)$`)

// ResultText 去掉结果说明前的「课程号_课序号:」（前端按第一个冒号拆）
func ResultText(raw string) string {
	if m := reResultPrefix.FindStringSubmatch(raw); m != nil {
		return strings.TrimSpace(m[1])
	}
	return strings.TrimSpace(raw)
}

// ParseDrop 退课回包。实测（2026-12-16）是纯文本「删除课程成功！」（content-type application/text）；
// 也兼容 JSON result == "ok"。最终以已选列表为准
func ParseDrop(body string) DropResponse {
	object, err := decodeObject(body)
	if err != nil {
		message := pageMessage(body)
		return DropResponse{OK: message != NoResult && strings.Contains(message, "成功"), Message: message}
	}
	result := text(object["result"])
	if result == "ok" {
		return DropResponse{OK: true}
	}
	message := firstNonEmpty(result, text(object["msg"]), text(object["message"]))
	if message == "" {
		message = NoResult
	}
	return DropResponse{Message: message}
}

// MARK: - 工具

func session(row map[string]any) (ClassSession, bool) {
	weekday, start := integer(row["skxq"], 0), integer(row["skjc"], 0)
	if weekday < 1 || weekday > 7 || start <= 0 {
		return ClassSession{}, false
	}
	return ClassSession{
		Weekday:      weekday,
		StartSection: start,
		Length:       max(integer(row["cxjc"], 1), 1),
		Weeks:        text(row["zcsm"]),
		Campus:       text(row["xqm"]),
		Building:     text(row["jxlm"]),
		Room:         text(row["jasm"]),
	}, true
}

func containsSession(list []ClassSession, s ClassSession) bool {
	for _, item := range list {
		if item == s {
			return true
		}
	}
	return false
}

// restriction 去掉「;」与空白行，逐行收拢空白
func restriction(raw string) string {
	var lines []string
	for _, line := range strings.FieldsFunc(raw, func(r rune) bool { return r == '\n' || r == '\r' }) {
		line = strings.TrimSpace(line)
		if line != "" && line != ";" {
			lines = append(lines, line)
		}
	}
	return strings.Join(lines, "\n")
}

// text null / 数字统一成去首尾空白的字符串
func text(value any) string {
	switch v := value.(type) {
	case string:
		return strings.TrimSpace(v)
	case json.Number:
		return v.String()
	case bool:
		return strconv.FormatBool(v)
	}
	return ""
}

func number(value any) float64 {
	switch v := value.(type) {
	case json.Number:
		f, _ := v.Float64()
		return f
	case string:
		f, _ := strconv.ParseFloat(strings.TrimSpace(v), 64)
		return f
	}
	return 0
}

func integer(value any, fallback int) int {
	switch v := value.(type) {
	case json.Number:
		if i, err := v.Int64(); err == nil {
			return int(i)
		}
		if f, err := v.Float64(); err == nil {
			return int(f)
		}
	case string:
		if i, err := strconv.Atoi(strings.TrimSpace(v)); err == nil {
			return i
		}
	}
	return fallback
}

func boolean(value any) bool {
	switch v := value.(type) {
	case bool:
		return v
	case json.Number:
		f, _ := v.Float64()
		return f != 0
	case string:
		return v == "true" || v == "1"
	}
	return false
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if v != "" {
			return v
		}
	}
	return ""
}
