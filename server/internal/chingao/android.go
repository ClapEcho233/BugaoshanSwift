package chingao

// 上游固定使用 Android 身份；控制 Guardian 的手机平台不参与这些参数。
// 版本/UA 沿用用户提供的 Android 3.0.1 逆向资料，不能拼接 iOS 抓包字段。
const (
	appVersion = "3.0.1"
	userAgent  = "cgapp/" + appVersion + "(Linux;Android 13;Xiaomi/TKQ1.220829.002)"
	// 官方 C0781.m5005 用 Build.MODEL（不含厂商前缀）："M2012K11AC,33,13|3.0.1"。
	androidPhoneVersion = "M2012K11AC,33,13|" + appVersion
)

// androidSportPayload 按 Android UploadJsonSports 的字段和类型序列化。
// 源码版本、哈希及字段契约见 testdata/android-payload-schema.json。
// currentDate/virtualGps 仅有 iOS 抓包来源，不加入 Android 上传对象。
// 不使用 omitempty：空的路线、图片、打卡结果也是该对象的字段。
type androidSportPayload struct {
	ActiveTime             string              `json:"activeTime"`
	AlreadyPassPoint       string              `json:"alreadyPassPoint"`
	AlreadyPassPointResult string              `json:"alreadyPassPointResult"`
	AvgPace                string              `json:"avgPace"`
	AvgSpeed               string              `json:"avgSpeed"`
	BeganPoint             string              `json:"beganPoint"`
	BeginTime              string              `json:"beginTime"`
	Calorie                float64             `json:"calorie"`
	Coordinate             []coordinate        `json:"coordinate"`
	EndPoint               string              `json:"endPoint"`
	EndTime                string              `json:"endTime"`
	Indoor                 int                 `json:"indoor"`
	IsValid                int                 `json:"isValid"`
	IsValidReason          string              `json:"isValidReason"`
	LastOdometerTime       string              `json:"lastOdometerTime"`
	MaxSpeedPerHour        string              `json:"maxSpeedPerHour"`
	MinSpeedPerHour        string              `json:"minSpeedPerHour"`
	MinuteSpeed            []map[string]string `json:"minuteSpeed"`
	ModementMode           string              `json:"modementMode"`
	Name                   string              `json:"name"`
	NeedPassPointCount     string              `json:"needPassPointCount"`
	Odometer               string              `json:"odometer"`
	Pace                   []map[string]string `json:"pace"`
	PhoneVersion           string              `json:"phoneVersion"`
	PlanRouteName          string              `json:"planRouteName"`
	// 官方用 Gson 默认序列化 UploadJsonSports：null 字段整体省略。自由跑不携带照片、
	// 随机打卡点和路线编码，对应键不出现，而不是空串/"[]"（APK 逆向 2026-10-26）。
	RandomPointStr    *string     `json:"randomPointStr,omitempty"`
	RouteID           string      `json:"routeId"`
	RoutePolylineBh   *string     `json:"routePolylineBh,omitempty"`
	SportID           string      `json:"sportId"`
	SportImages       *string     `json:"sportImages,omitempty"`
	StepCount         int         `json:"stepCount"`
	StepMinute        string      `json:"stepMinute"`
	XH                string      `json:"xh"`
}
