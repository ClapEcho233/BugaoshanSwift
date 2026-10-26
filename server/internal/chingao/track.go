package chingao

import (
	"bufio"
	cryptorand "crypto/rand"
	"encoding/binary"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"math"
	"math/rand"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	MaxTrackPoints    = 20000
	MaxTrackFileBytes = 8 << 20
	trackInterval     = 2
	// 长期漂移 ±0.35 与短期扰动 ±0.65 的合计上界；Swift 保守估算须同步。
	speedNoiseLimitKMH = 1.0
	earthRadius        = 6371000.0
)

// TrackPoint 表示转换坐标系之前的路线关键点。
type TrackPoint struct {
	Lat float64 `json:"lat"`
	Lon float64 `json:"lon"`
}

// SpeedKMH 与 Cadence 表示起步速度和步频；固定时长模式使用实际时长，距离模式使用安全上限。
// DurationSeconds 必须为偶数秒，以保持 GPS 两秒采样。
type Options struct {
	SpeedKMH         float64 `json:"speed_kmh"`
	Cadence          float64 `json:"cadence"`
	DurationSeconds  int     `json:"duration_seconds"`
	CoordinateSystem string  `json:"coordinate_system"`
}

// ParseTrack 读取 GPX 轨迹和 KML 线段；仅拼接端点相距一米内的分段。
// 没有线段时，按文档顺序使用 KML 点标记。
func ParseTrack(reader io.Reader, format string) ([]TrackPoint, error) {
	if reader == nil {
		return nil, errors.New("轨迹文件为空")
	}
	format = strings.TrimPrefix(strings.ToLower(strings.TrimSpace(format)), ".")
	if format != "gpx" && format != "kml" {
		return nil, errors.New("轨迹格式必须是 GPX 或 KML")
	}
	// 忽略地图软件常见的 UTF-8 BOM。
	buffered := bufio.NewReader(io.LimitReader(reader, MaxTrackFileBytes+1))
	if head, _ := buffered.Peek(3); string(head) == "\xef\xbb\xbf" {
		_, _ = buffered.Discard(3)
	}
	decoder := xml.NewDecoder(buffered)
	var stack []string
	var segments [][]TrackPoint
	var markers, current []TrackPoint
	var coordinates strings.Builder
	rootSeen, rootEnded, readingCoordinates := false, false, false
	geometry := ""
	count, gpxSegmentDepth := 0, 0
	appendPoint := func(dst *[]TrackPoint, point TrackPoint) error {
		count++
		if count > MaxTrackPoints {
			return fmt.Errorf("轨迹点数不能超过 %d", MaxTrackPoints)
		}
		if !validPoint(point) {
			return errors.New("轨迹包含无效的经纬度")
		}
		if len(*dst) == 0 || distance((*dst)[len(*dst)-1], point) > 0.01 {
			*dst = append(*dst, point)
		}
		return nil
	}
	for {
		token, err := decoder.Token()
		if decoder.InputOffset() > MaxTrackFileBytes {
			return nil, fmt.Errorf("轨迹文件不能超过 %d MiB", MaxTrackFileBytes>>20)
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, fmt.Errorf("轨迹 XML 格式错误: %w", err)
		}
		switch token := token.(type) {
		case xml.StartElement:
			if readingCoordinates {
				return nil, errors.New("KML coordinates 只能包含坐标文本")
			}
			parent := ""
			if len(stack) > 0 {
				parent = stack[len(stack)-1]
			} else {
				if rootSeen || rootEnded || token.Name.Local != format {
					return nil, errors.New("轨迹 XML 根元素与文件格式不符")
				}
				rootSeen = true
			}
			stack = append(stack, token.Name.Local)
			if len(stack) > 128 {
				return nil, errors.New("轨迹 XML 嵌套过深")
			}
			if format == "gpx" {
				switch {
				case token.Name.Local == "trkseg" && parent == "trk" && len(stack) == 3,
					token.Name.Local == "rte" && parent == "gpx" && len(stack) == 2:
					current = nil
					gpxSegmentDepth = len(stack)
				case gpxSegmentDepth > 0 && len(stack) == gpxSegmentDepth+1 &&
					(token.Name.Local == "trkpt" && parent == "trkseg" || token.Name.Local == "rtept" && parent == "rte"):
					point, err := gpxPoint(token.Attr)
					if err != nil {
						return nil, err
					}
					if err := appendPoint(&current, point); err != nil {
						return nil, err
					}
				}
			} else if token.Name.Local == "coordinates" && (parent == "LineString" || parent == "LinearRing" || parent == "Point") {
				readingCoordinates, geometry = true, parent
				coordinates.Reset()
			}
		case xml.CharData:
			if readingCoordinates {
				coordinates.Write(token)
			} else if len(stack) == 0 && strings.TrimSpace(string(token)) != "" {
				return nil, errors.New("轨迹 XML 根元素外存在内容")
			}
		case xml.EndElement:
			if format == "gpx" && len(stack) == gpxSegmentDepth {
				if len(current) > 0 {
					segments = append(segments, current)
				}
				current = nil
				gpxSegmentDepth = 0
			}
			if readingCoordinates && token.Name.Local == "coordinates" {
				var segment []TrackPoint
				for _, value := range strings.Fields(coordinates.String()) {
					parts := strings.Split(value, ",")
					if len(parts) < 2 || len(parts) > 3 {
						return nil, errors.New("KML 坐标必须使用经度,纬度,可选海拔的格式")
					}
					lon, lonErr := strconv.ParseFloat(parts[0], 64)
					lat, latErr := strconv.ParseFloat(parts[1], 64)
					if lonErr != nil || latErr != nil {
						return nil, errors.New("KML 包含无效的坐标数值")
					}
					if len(parts) == 3 {
						altitude, err := strconv.ParseFloat(parts[2], 64)
						if err != nil || !finite(altitude) {
							return nil, errors.New("KML 包含无效的海拔数值")
						}
					}
					if err := appendPoint(&segment, TrackPoint{Lat: lat, Lon: lon}); err != nil {
						return nil, err
					}
				}
				if geometry == "Point" {
					if len(segment) != 1 {
						return nil, errors.New("KML Point 必须包含一个坐标")
					}
					markers = append(markers, segment[0])
				} else if len(segment) > 0 {
					segments = append(segments, segment)
				}
				readingCoordinates = false
			}
			stack = stack[:len(stack)-1]
			if len(stack) == 0 {
				rootEnded = true
			}
		}
	}
	if !rootSeen || !rootEnded {
		return nil, errors.New("轨迹文件缺少 XML 根元素")
	}
	if len(segments) == 0 && len(markers) > 0 {
		segments = append(segments, markers)
	}
	var result []TrackPoint
	for _, segment := range segments {
		if len(result) > 0 && distance(result[len(result)-1], segment[0]) > 1 {
			return nil, errors.New("轨迹包含断开的分段，请上传一条连续路线")
		}
		for _, point := range segment {
			if len(result) == 0 || distance(result[len(result)-1], point) > 0.01 {
				result = append(result, point)
			}
		}
	}
	if len(result) < 2 {
		return nil, errors.New("轨迹至少需要两个不同的坐标点")
	}
	return result, nil
}

func gpxPoint(attrs []xml.Attr) (TrackPoint, error) {
	var point TrackPoint
	var hasLat, hasLon bool
	for _, attr := range attrs {
		var err error
		switch attr.Name.Local {
		case "lat":
			if hasLat {
				return point, errors.New("GPX 坐标重复指定纬度")
			}
			point.Lat, err = strconv.ParseFloat(attr.Value, 64)
			hasLat = true
		case "lon":
			if hasLon {
				return point, errors.New("GPX 坐标重复指定经度")
			}
			point.Lon, err = strconv.ParseFloat(attr.Value, 64)
			hasLon = true
		}
		if err != nil {
			return point, errors.New("GPX 包含无效的坐标数值")
		}
	}
	if !hasLat || !hasLon {
		return point, errors.New("GPX 坐标缺少纬度或经度")
	}
	return point, nil
}

type routePath struct {
	points []TrackPoint
	cum    []float64
	closed bool
}

func prepareRoute(points []TrackPoint, opts Options) (routePath, error) {
	if len(points) < 2 || len(points) > MaxTrackPoints {
		return routePath{}, fmt.Errorf("轨迹点数必须在 2 到 %d 之间", MaxTrackPoints)
	}
	coordinateSystem := strings.ToLower(strings.TrimSpace(opts.CoordinateSystem))
	if coordinateSystem != "" && coordinateSystem != "wgs84" && coordinateSystem != "gcj02" {
		return routePath{}, errors.New("坐标系必须是 wgs84 或 gcj02")
	}
	path := routePath{}
	for _, point := range points {
		if !validPoint(point) {
			return routePath{}, errors.New("轨迹包含无效的经纬度")
		}
		if coordinateSystem != "gcj02" {
			point = wgs84ToGCJ02(point)
		}
		if len(path.points) == 0 || distance(path.points[len(path.points)-1], point) > 0.01 {
			path.points = append(path.points, point)
		}
	}
	if len(path.points) < 2 {
		return routePath{}, errors.New("轨迹至少需要两个不同的坐标点")
	}
	path.closed = len(path.points) >= 3 && distance(path.points[0], path.points[len(path.points)-1]) <= 1
	if path.closed {
		path.points[len(path.points)-1] = path.points[0]
	}
	path.cum = make([]float64, len(path.points))
	for i := 1; i < len(path.points); i++ {
		path.cum[i] = path.cum[i-1] + distance(path.points[i-1], path.points[i])
	}
	if path.length() < 20 {
		return routePath{}, errors.New("轨迹长度至少需要 20 米")
	}
	return path, nil
}

func (path routePath) length() float64 { return path.cum[len(path.cum)-1] }

func (path routePath) at(along float64) TrackPoint {
	length := path.length()
	if path.closed {
		along = math.Mod(along, length)
	} else {
		along = math.Mod(along, 2*length)
		if along > length {
			along = 2*length - along
		}
	}
	i := sort.SearchFloat64s(path.cum, along)
	if i == 0 {
		return path.points[0]
	}
	if i >= len(path.points) {
		return path.points[len(path.points)-1]
	}
	fraction := (along - path.cum[i-1]) / (path.cum[i] - path.cum[i-1])
	a, b := path.points[i-1], path.points[i]
	return TrackPoint{Lat: a.Lat + (b.Lat-a.Lat)*fraction, Lon: normalizeLon(a.Lon + math.Remainder(b.Lon-a.Lon, 360)*fraction)}
}

// validate 检查路线及场地限制，返回可生成坐标的路线。
func validate(points []TrackPoint, opts Options, field Field) (routePath, error) {
	if !finite(opts.SpeedKMH) || opts.SpeedKMH <= 0 || opts.SpeedKMH > 40 {
		return routePath{}, errors.New("速度必须大于 0 且不超过 40 km/h")
	}
	if !finite(opts.Cadence) || opts.Cadence <= 0 || opts.Cadence > 300 {
		return routePath{}, errors.New("步频必须大于 0 且不超过每分钟 300 步")
	}
	if opts.DurationSeconds < 2 || opts.DurationSeconds > 7200 || opts.DurationSeconds%trackInterval != 0 {
		return routePath{}, errors.New("运动时长必须是 2 到 7200 秒之间的偶数")
	}
	if field.ID <= 0 || field.SportType <= 0 {
		return routePath{}, errors.New("运动场地信息不完整")
	}
	if field.RandomWaypoints {
		return routePath{}, errors.New("暂不支持开启随机打卡点的运动场地")
	}
	for _, value := range []float64{field.MinDistanceKM, field.MinMinutes, field.MinSpeedKMH, field.MaxSpeedKMH} {
		if !finite(value) || value < 0 {
			return routePath{}, errors.New("运动场地限制包含无效数值")
		}
	}
	minSpeed, maxSpeed := speedLimits(field)
	if maxSpeed <= minSpeed || maxSpeed-minSpeed < 0.5 {
		return routePath{}, errors.New("运动场地的速度范围过窄，无法生成带坐标抖动的轨迹")
	}
	if opts.SpeedKMH < minSpeed || opts.SpeedKMH > maxSpeed {
		return routePath{}, fmt.Errorf("起步速度必须在场地允许的 %.2f 到 %.2f km/h 之间", minSpeed, maxSpeed)
	}
	if float64(opts.DurationSeconds) < field.MinMinutes*60 {
		return routePath{}, fmt.Errorf("运动时长不能少于 %.2f 分钟", field.MinMinutes)
	}
	path, err := prepareRoute(points, opts)
	if err != nil {
		return routePath{}, err
	}
	if err := validateBoundary(path.points, field.Boundary); err != nil {
		return routePath{}, err
	}
	if ConservativeDistanceMeters(opts, field) < field.MinDistanceKM*1000 {
		return routePath{}, fmt.Errorf("当前速度和时长上限不足以达到 %.2f 公里，请提高时长上限", field.MinDistanceKM)
	}
	return path, nil
}

// ConservativeDistanceMeters 估算时长上限内的最不利可达距离，供目标余量与客户端提示共用口径。
func ConservativeDistanceMeters(opts Options, field Field) float64 {
	lowerDistance := 0.0
	for elapsed := trackInterval; elapsed <= opts.DurationSeconds; elapsed += trackInterval {
		progress := float64(elapsed) / float64(opts.DurationSeconds)
		lowerDistance += targetSpeed(opts.SpeedKMH, progress, -speedNoiseLimitKMH, field) / 3.6 * trackInterval
	}
	// 坐标搜索误差最多 8 厘米，段距离舍入另有 0.5 厘米误差。
	lowerDistance -= float64(opts.DurationSeconds/trackInterval) * 0.085
	return lowerDistance
}

// coordinate 对应官方 SportLatLngBean：a/o 六位小数经纬度、ac 定位精度（原始 float）、
// d 该段位移、da 累计里程（官方均为原始 double，带浮点噪声）、s 瞬时速度（km/h，round2）、
// st 距上一点步数增量、sta 累计步数、t 处理时刻毫秒时间戳（官方首点为 0 占位）、v 点状态。
type coordinate struct {
	Lat      float64 `json:"a"`
	Lon      float64 `json:"o"`
	Accuracy float64 `json:"ac"`
	Distance float64 `json:"d"`
	Total    float64 `json:"da"`
	Speed    float64 `json:"s"`
	State    int     `json:"st"`
	Status   int     `json:"sta"`
	Time     int64   `json:"t"`
	Valid    int     `json:"v"`
}

// MarshalJSON 按 Java Double.toString 风格输出浮点（整数值带 .0，Gson 与之一致），
// 与官方 Gson 序列化字节形态对齐（APK 逆向 2026-10-26）。
func (c coordinate) MarshalJSON() ([]byte, error) {
	return []byte(fmt.Sprintf(`{"a":%s,"o":%s,"ac":%s,"d":%s,"da":%s,"s":%s,"st":%d,"sta":%d,"t":%d,"v":%d}`,
		javaDouble(c.Lat), javaDouble(c.Lon), javaDouble(c.Accuracy), javaDouble(c.Distance),
		javaDouble(c.Total), javaDouble(c.Speed), c.State, c.Status, c.Time, c.Valid)), nil
}

// javaDouble 复刻 Java Double.toString：最短十进制表示，整数值补 .0。
func javaDouble(v float64) string {
	text := strconv.FormatFloat(v, 'f', -1, 64)
	if !strings.Contains(text, ".") {
		text += ".0"
	}
	return text
}

// javaSpeed 复刻官方 s 字段：round(round(v_m/s,2)×3.6,2)，单位 km/h（C0796.m5108/m5109）。
func javaSpeed(mps float64) float64 { return round(round(mps, 2)*3.6, 2) }

func (point coordinate) position() TrackPoint { return TrackPoint{Lat: point.Lat, Lon: point.Lon} }

func speedLimits(field Field) (float64, float64) {
	maximum := field.MaxSpeedKMH
	if maximum == 0 {
		maximum = 40
	}
	return field.MinSpeedKMH, maximum
}

func targetSpeed(start, progress, noise float64, field Field) float64 {
	minimum, maximum := speedLimits(field)
	// 为六位小数坐标的舍入预留 0.2 km/h 余量。
	return math.Max(minimum+0.2, math.Min(maximum-0.2, start*(1-0.12*math.Pow(progress, 1.2))+noise))
}

// correlatedNoise 保存连续状态；相邻采样相关，取值上界用于保守里程估算。
type correlatedNoise struct {
	value, retention, diffusion, limit float64
}

func (noise *correlatedNoise) next(random *rand.Rand) float64 {
	noise.value = math.Max(-noise.limit, math.Min(noise.limit, noise.retention*noise.value+random.NormFloat64()*noise.diffusion))
	return noise.value
}

// simulateCoordinates 的时间戳为距开始时刻的毫秒数。
func simulateCoordinates(path routePath, opts Options, field Field, random *rand.Rand) ([]coordinate, int, error) {
	return simulateCoordinatesUntil(path, opts, field, random, 0)
}

// targetMeters > 0 时在达到目标且满足场地最短时间的首个采样点结束。
// DurationSeconds 是安全上限；固定时长调用传入 0，保持原有语义。
func simulateCoordinatesUntil(path routePath, opts Options, field Field, random *rand.Rand, targetMeters float64) ([]coordinate, int, error) {
	count := opts.DurationSeconds/trackInterval + 1
	result := make([]coordinate, 0, count)
	north, east := random.NormFloat64()*0.15, random.NormFloat64()*0.15
	// 走线慢漂移：闭环路线（操场绕圈）每一圈、每次生成的走线都不同——真实跑者会在
	// 跑道上左右换线。相关时间约 1~2 分钟（一圈量级），静止标准差约 0.85m；与高频
	// 抖动叠加后仍受下方 1.8m 总限约束，不会越出围栏容差。
	lane := [2]correlatedNoise{
		{value: random.NormFloat64() * 0.7, retention: 0.988, diffusion: 0.13, limit: 1.4},
		{value: random.NormFloat64() * 0.7, retention: 0.988, diffusion: 0.13, limit: 1.4},
	}
	laneN, laneE := lane[0].value, lane[1].value
	// 上一点实际使用的合成偏移；相邻两点的偏移变化量受限，保证低速时段距仍落在
	// 场地限速范围内（高速时该上限不会触发）。真机 GPS 的相邻定位也不会瞬移。
	combined := func() (float64, float64) {
		n, e := north+laneN, east+laneE
		if offset := math.Hypot(n, e); offset > 1.8 {
			n, e = n*1.8/offset, e*1.8/offset
		}
		return n, e
	}
	prevN, prevE := combined()
	first := roundedPoint(offsetPoint(path.at(0), prevN, prevE))
	// 官方首点走三参构造器 SportLatlng(lat,lng,1)：t/s/ac/d/da/st/sta 全为零值（AMAPLocationService_）。
	result = append(result, coordinate{Lat: first.Lat, Lon: first.Lon, Valid: 1})
	slowSpeed := correlatedNoise{value: (random.Float64() - 0.5) * 0.2, retention: 0.985, diffusion: 0.035, limit: 0.35}
	fastSpeed := correlatedNoise{retention: 0.55, diffusion: 0.18, limit: speedNoiseLimitKMH - slowSpeed.limit}
	accuracyNoise := correlatedNoise{retention: 0.97, diffusion: 0.1, limit: 1.8}
	speedNoise := correlatedNoise{retention: 0.9, diffusion: 0.05, limit: 0.22} // s 的独立测量噪声（m/s，多普勒与位移差的分歧）
	cadenceNoise := correlatedNoise{retention: 0.95, diffusion: 0.2, limit: 2}
	cadenceBias := (random.Float64() - 0.5) * 3
	accuracyBase := 6 + random.Float64()*5
	along, steps, stepsCarry, total := 0.0, 0, 0.0, 0.0
	minimum, maximum := speedLimits(field)
	// 首个有效定位回调约在开跑一秒后（官方 postDelayed(1000) 起跑流程），此后每个点
	// 的时刻按真实回调抖动累积，不再落在完美 2000ms 网格上（HandlerC1118 系统钟）。
	// 抖动带均值回归：高德 SDK 会向调度间隔重新对齐，累计漂移保持在亚秒级。
	offset := int64(1000 + random.Intn(1800))
	gapDrift := 0.0
	for i := 1; i < count; i++ {
		progress := float64(i) / float64(count-1)
		// 直接叠加长短期扰动，增大两秒间的速度变化；总扰动不超过 ±1 km/h。
		noise := slowSpeed.next(random) + fastSpeed.next(random)
		desired := targetSpeed(opts.SpeedKMH, progress, noise, field) / 3.6 * trackInterval
		accuracy := math.Max(3, math.Min(32, accuracyBase+accuracyNoise.next(random)))
		north = math.Max(-2, math.Min(2, north*0.94+random.NormFloat64()*accuracy*0.02))
		east = math.Max(-2, math.Min(2, east*0.94+random.NormFloat64()*accuracy*0.02))
		laneN, laneE = lane[0].next(random), lane[1].next(random)
		// 在围栏容差内为坐标舍入预留空间（高频抖动 + 走线漂移合计不超过 1.8m），
		// 且相邻两点的偏移变化不超过 max(0.3m, 段距×45%)，低速时同样可解。
		offsetN, offsetE := combined()
		if change := math.Hypot(offsetN-prevN, offsetE-prevE); change > math.Max(0.3, desired*0.45) {
			scale := math.Max(0.3, desired*0.45) / change
			offsetN, offsetE = prevN+(offsetN-prevN)*scale, prevE+(offsetE-prevE)*scale
		}
		prevN, prevE = offsetN, offsetE
		position, next, err := nextPosition(path, along, result[i-1].position(), offsetN, offsetE, desired)
		if err != nil {
			return nil, 0, err
		}
		along = next
		// 官方 d/da 是原始 double 累计（f1576 += …），保留浮点噪声、不做两位小数舍入。
		segment := distance(result[i-1].position(), position)
		actualSpeed := segment / trackInterval * 3.6
		// 未舍入段距存在毫米级误差，限速判定保留与官方两位小数舍入同级的容差。
		if actualSpeed < minimum-0.005 || actualSpeed > maximum+0.005 {
			return nil, 0, errors.New("坐标精度无法满足场地的速度限制，请调整速度或路线")
		}
		total += segment
		// 步数按官方硬件计步器口径整数累计，st=该段增量、sta=累计，与 stepCount 自洽。
		baselineSpeed := targetSpeed(opts.SpeedKMH, progress, 0, field)
		cadence := opts.Cadence*(1-0.04*progress) + cadenceBias + cadenceNoise.next(random) + opts.Cadence*0.25*(actualSpeed/baselineSpeed-1)
		stepsCarry += math.Max(0, math.Min(300, cadence)) * trackInterval / 60
		stepDelta := int(stepsCarry)
		stepsCarry -= float64(stepDelta)
		steps += stepDelta
		result = append(result, coordinate{
			Lat: position.Lat, Lon: position.Lon,
			Accuracy: accuracy, Distance: segment, Total: total,
			Speed: javaSpeed(segment/trackInterval + speedNoise.next(random)),
			State: stepDelta, Status: steps, Time: offset, Valid: 1,
		})
		// 相邻点间隔 2000ms±抖动（向零回归），偶发回调丢失时接近双倍间隔。
		if random.Float64() < 0.006 {
			offset += 3950 + random.Int63n(200)
			gapDrift = 0
		} else {
			gap := 2000 + random.NormFloat64()*115 - gapDrift*0.4
			gapDrift += gap - 2000
			offset += int64(gap)
		}
		if targetMeters > 0 && total >= targetMeters && float64(i*trackInterval) >= field.MinMinutes*60 {
			break
		}
	}
	return result, steps, nil
}

// nextPosition 搜索下一处舍入后的坐标，补偿拐角与往返转向造成的弦长损失。
func nextPosition(path routePath, along float64, previous TrackPoint, north, east, desired float64) (TrackPoint, float64, error) {
	position := func(advance float64) TrackPoint {
		return roundedPoint(offsetPoint(path.at(along+advance), north, east))
	}
	stride := math.Min(0.5, math.Max(0.05, desired/4))
	limit := math.Max(20, desired*8)
	low := 0.0
	for high := stride; high <= limit+stride; high += stride {
		candidate := position(high)
		if distance(previous, candidate) < desired {
			low = high
			continue
		}
		best, bestAdvance, bestError := candidate, high, math.Abs(distance(previous, candidate)-desired)
		for iteration := 0; iteration < 20; iteration++ {
			middle := (low + high) / 2
			candidate = position(middle)
			delta := distance(previous, candidate) - desired
			if math.Abs(delta) < bestError {
				best, bestAdvance, bestError = candidate, middle, math.Abs(delta)
			}
			if delta < 0 {
				low = middle
			} else {
				high = middle
			}
		}
		// 六位小数量化（约 0.1m 网格）+ 横向抖动/走线漂移的合成分量下，可达距离与
		// 目标存在 ~0.2m 的最小间隙（低速时占比更高）；对应单点速度偏差 ≤0.4 km/h，
		// 远小于噪声幅度，速度上下限校验仍按实际段距执行。
		if bestError <= 0.22 {
			return best, along + bestAdvance, nil
		}
		return TrackPoint{}, 0, fmt.Errorf("坐标精度不足以生成当前速度的轨迹（目标 %.3fm，最小误差 %.3fm），请调整速度", desired, bestError)
	}
	return TrackPoint{}, 0, errors.New("路线转弯过密或范围过小，无法满足当前速度")
}

// Track 保存经过验证的运动及最终坐标。
type Track struct {
	field    Field
	duration int
	points   []coordinate
	steps    int
}

// GenerateTrack 生成并验证最终坐标；应在申请远端运动 ID 前调用，避免无效路线消耗 ID。
func GenerateTrack(points []TrackPoint, opts Options, field Field) (*Track, error) {
	return randomTrack(points, opts, field, 0)
}

// GenerateTrackToDistance 使用时长上限生成距离驱动的运动，达到目标后自然结束。
func GenerateTrackToDistance(points []TrackPoint, opts Options, field Field, targetMeters float64) (*Track, error) {
	if !finite(field.MinDistanceKM) || field.MinDistanceKM < 0 {
		return nil, errors.New("场地最低里程无效")
	}
	if !finite(targetMeters) || targetMeters <= field.MinDistanceKM*1000 || targetMeters <= 0 {
		return nil, errors.New("目标里程必须大于场地最低里程")
	}
	return randomTrack(points, opts, field, targetMeters)
}

func randomTrack(points []TrackPoint, opts Options, field Field, targetMeters float64) (*Track, error) {
	var seed [8]byte
	if _, err := cryptorand.Read(seed[:]); err != nil {
		return nil, fmt.Errorf("生成轨迹随机数失败: %w", err)
	}
	return generateTrackUntil(points, opts, field, rand.New(rand.NewSource(int64(binary.LittleEndian.Uint64(seed[:])))), targetMeters)
}

func generateTrack(points []TrackPoint, opts Options, field Field, random *rand.Rand) (*Track, error) {
	return generateTrackUntil(points, opts, field, random, 0)
}

func generateTrackUntil(points []TrackPoint, opts Options, field Field, random *rand.Rand, targetMeters float64) (*Track, error) {
	limits := field
	if targetMeters > 0 {
		limits.MinDistanceKM = targetMeters / 1000
	}
	path, err := validate(points, opts, limits)
	if err != nil {
		return nil, err
	}
	track, steps, err := simulateCoordinatesUntil(path, opts, field, random, targetMeters)
	if err != nil {
		return nil, err
	}
	if err := validateTrackBoundary(track, field.Boundary); err != nil {
		return nil, err
	}
	if track[len(track)-1].Total < field.MinDistanceKM*1000 {
		return nil, errors.New("生成的运动距离未达到场地要求，请增加时长")
	}
	if targetMeters > 0 && track[len(track)-1].Total < targetMeters {
		return nil, errors.New("最大时长内未达到目标里程，请提高时长上限或调整速度")
	}
	return &Track{field: field, duration: (len(track) - 1) * trackInterval, points: track, steps: steps}, nil
}

// DurationSeconds 返回生成轨迹的实际时长，而不是输入的安全上限。
func (track *Track) DurationSeconds() int { return track.duration }

// Payload 生成未加密载荷。数值语义全部对齐官方 3.0.1 逆向（AMAPLocationService_/m2270，
// 见 docs/notes/chingao-anomaly-audit.md 2026-10-26 一节）：s 为 km/h、st/sta 为步数、
// 首点 t=0、时间戳带真实回调抖动、endTime 晚于末点、max/minSpeed 采用官方 ÷5 窗口缺陷语义、
// calorie 按官方 5 秒分段公式累加、数值字符串用 Java Double.toString 形态。
func (track *Track) Payload(account *Account, sportID string, begin time.Time) (json.RawMessage, time.Time, error) {
	if account == nil || account.Info.XH == "" || account.Info.Name == "" || sportID == "" {
		return nil, time.Time{}, errors.New("运动记录缺少账号信息或运动 ID")
	}
	if begin.IsZero() {
		return nil, time.Time{}, errors.New("运动开始时间不能为空")
	}
	begin = begin.In(time.FixedZone("Asia/Shanghai", 8*60*60))
	last := track.points[len(track.points)-1]
	lastOffset := last.Time
	// 按停晚于最后一个定位回调一小段（官方 endDate 是点击结束时刻）；由轨迹确定性推导，重试一致。
	stopDelay := 500 + lastOffset%1900
	activeMs := lastOffset + stopDelay
	activeSeconds := int(math.Round(float64(activeMs) / 1000))
	end := begin.Add(time.Duration(activeMs) * time.Millisecond)

	points := make([]coordinate, len(track.points))
	copy(points, track.points)
	// 官方首点 t 为零值占位，其余点是 HandlerC1118 处理时刻的绝对毫秒时间戳。
	points[0].Time = 0
	for i := 1; i < len(points); i++ {
		points[i].Time += begin.UnixMilli()
	}

	distanceMeters := last.Total
	avgSpeed := round(distanceMeters/float64(activeSeconds)*3.6, 2)
	maxSpeed, minSpeed := officialSpeedWindows(track.points, lastOffset, track.field.MaxSpeedKMH)
	pace, lastKMSeconds := officialPace(track.points)
	minuteSpeed := officialMinuteSpeed(track.points, activeSeconds)
	first := points[0]
	dateFormat := "2006-01-02 15:04:05"
	payload := androidSportPayload{
		XH: account.Info.XH, SportID: sportID, Name: account.Info.Name,
		BeginTime: begin.Format(dateFormat), EndTime: end.Format(dateFormat),
		Calorie: officialCalorie(track.points), Odometer: javaDouble(round(distanceMeters/1000, 2)), AvgSpeed: javaDouble(avgSpeed),
		ActiveTime: formatDuration(activeSeconds), BeganPoint: formatPoint(first.position()), EndPoint: formatPoint(last.position()),
		IsValid: 1, PlanRouteName: track.field.Name, ModementMode: strconv.Itoa(track.field.SportType), RouteID: strconv.Itoa(track.field.ID),
		Indoor: 0, PhoneVersion: androidPhoneVersion,
		AlreadyPassPoint: "", StepCount: last.Status, IsValidReason: "", Pace: pace,
		AvgPace: officialPaceFromSpeed(avgSpeed),
		// 平台用此字段展示最后不足一公里的耗时，起点是最后一个整公里边界。
		LastOdometerTime: formatDuration(activeSeconds - lastKMSeconds),
		MinuteSpeed:      minuteSpeed, MaxSpeedPerHour: javaDouble(maxSpeed), MinSpeedPerHour: javaDouble(minSpeed),
		StepMinute: javaDouble(round(float64(last.Status)/round(float64(activeSeconds)/60, 2), 2)),
		AlreadyPassPointResult: "", NeedPassPointCount: "0",
		Coordinate: points,
	}
	raw, err := json.Marshal(payload)
	return raw, end, err
}

// officialSpeedWindows 复刻官方 max/minSpeedPerHour 的采样缺陷（m2251 只被 10 秒周期的
// m2270 调用，窗口内仅累计 1 个样本却除以 5）：每 10 秒取当时瞬时速度，窗口值 = round(v/5, 2)。
// min 只在严格小于当前 max 时才记录，否则保持 0，由调用方兜底为 0.10（build() 的官方行为）。
func officialSpeedWindows(points []coordinate, lastOffsetMs int64, fieldMaxKMH float64) (maximum, minimum float64) {
	sample := func(tick int64) float64 {
		index := 0
		for index+1 < len(points) && points[index+1].Time <= tick {
			index++
		}
		if index == 0 {
			return 0
		}
		return round(points[index].Speed/5, 2)
	}
	for tick := int64(10000); tick <= lastOffsetMs; tick += 10000 {
		w := sample(tick)
		if w > maximum {
			maximum = w
		}
		if minimum == 0 {
			if w > 0 && w < maximum {
				minimum = w
			}
		} else if w < minimum {
			minimum = w
		}
	}
	if w := sample(lastOffsetMs); w > 0 { // 结束时 m2270 再采样一次
		if w > maximum {
			maximum = w
		}
		if minimum == 0 {
			if w > 0 && w < maximum {
				minimum = w
			}
		} else if w < minimum {
			minimum = w
		}
	}
	if minimum >= maximum {
		minimum = 0.10
	}
	// build() 的服务端限速封顶：达到或超过场地最大速度时用配置值。
	if fieldMaxKMH > 0 && maximum >= fieldMaxKMH {
		maximum = round(fieldMaxKMH, 2)
	}
	return maximum, minimum
}

// officialPace 用官方口径计算每公里配速：整公里穿越按秒计数器向上取整登记（m2249），
// 每段耗时字符串按 C0813.m5236（分钟两位小数、秒向下取整）。
func officialPace(points []coordinate) ([]map[string]string, int) {
	pace := make([]map[string]string, 0, int(points[len(points)-1].Total/1000))
	previousKMSeconds, nextKM := 0, 1000.0
	for i := 1; i < len(points); i++ {
		point, previous := points[i], points[i-1]
		for point.Total >= nextKM {
			crossingMs := float64(previous.Time) + (nextKM-previous.Total)/(point.Total-previous.Total)*float64(point.Time-previous.Time)
			crossingSeconds := int(math.Ceil(crossingMs / 1000))
			pace = append(pace, map[string]string{"km": strconv.Itoa(len(pace) + 1), "t": officialPaceFromSeconds(crossingSeconds - previousKMSeconds)})
			previousKMSeconds, nextKM = crossingSeconds, nextKM+1000
		}
	}
	return pace, previousKMSeconds
}

// officialMinuteSpeed 复刻 m2202：整分钟边界记录当时瞬时速度（km/h），无不足一分钟的末段条目。
func officialMinuteSpeed(points []coordinate, activeSeconds int) []map[string]string {
	minuteSpeed := make([]map[string]string, 0, activeSeconds/60)
	for minute := 1; minute <= activeSeconds/60; minute++ {
		tick := int64(minute) * 60000
		index := 1
		for index+1 < len(points) && points[index+1].Time <= tick {
			index++
		}
		minuteSpeed = append(minuteSpeed, map[string]string{"min": strconv.Itoa(minute), "v": javaDouble(points[index].Speed)})
	}
	return minuteSpeed
}

// officialCalorie 复刻 HandlerC1135：每 5 秒按段累加 round(体重×Δkm×1.036,1)，体重默认 55.0。
func officialCalorie(points []coordinate) float64 {
	calorie, previousTotal, index := 0.0, 0.0, 0
	lastOffset := points[len(points)-1].Time
	for tick := int64(5000); tick <= lastOffset; tick += 5000 {
		for index+1 < len(points) && points[index+1].Time <= tick {
			index++
		}
		calorie = round(calorie+round(55.0*(points[index].Total-previousTotal)/1000*1.036, 1), 1)
		previousTotal = points[index].Total
	}
	return calorie
}

// officialPaceFromSpeed 复刻 C0813.m5230：60/速度保留两位小数后按位拆分，秒向下取整。
func officialPaceFromSpeed(speedKMH float64) string {
	if speedKMH <= 0.7 {
		return "00'00''"
	}
	return paceFromDecimalMinutes(round(60/speedKMH, 2))
}

// officialPaceFromSeconds 复刻 C0813.m5236：秒数转分钟保留两位小数后按位拆分。
func officialPaceFromSeconds(seconds int) string {
	return paceFromDecimalMinutes(round(float64(seconds)/60, 2))
}

func paceFromDecimalMinutes(minutes float64) string {
	hundredths := int(math.Round(minutes * 100))
	minute, fraction := hundredths/100, hundredths%100
	return fmt.Sprintf("%02d'%02d''", minute, fraction*60/100)
}

func formatPoint(point TrackPoint) string { return javaDouble(point.Lat) + "|" + javaDouble(point.Lon) }

func formatDuration(seconds int) string {
	return fmt.Sprintf("%02d:%02d:%02d", seconds/3600, (seconds%3600)/60, seconds%60)
}

func validPoint(point TrackPoint) bool {
	return finite(point.Lat) && finite(point.Lon) && point.Lat >= -90 && point.Lat <= 90 && point.Lon >= -180 && point.Lon <= 180
}

func finite(value float64) bool { return !math.IsNaN(value) && !math.IsInf(value, 0) }

func round(value float64, places int) float64 {
	scale := math.Pow10(places)
	return math.Round(value*scale) / scale
}

func roundedPoint(point TrackPoint) TrackPoint {
	return TrackPoint{Lat: round(point.Lat, 6), Lon: round(point.Lon, 6)}
}

func normalizeLon(longitude float64) float64 { return math.Mod(longitude+540, 360) - 180 }

func distance(a, b TrackPoint) float64 {
	lat1, lat2 := a.Lat*math.Pi/180, b.Lat*math.Pi/180
	dlat, dlon := lat2-lat1, (b.Lon-a.Lon)*math.Pi/180
	h := math.Sin(dlat/2)*math.Sin(dlat/2) + math.Cos(lat1)*math.Cos(lat2)*math.Sin(dlon/2)*math.Sin(dlon/2)
	return 2 * earthRadius * math.Asin(math.Sqrt(math.Max(0, math.Min(1, h))))
}

func offsetPoint(point TrackPoint, north, east float64) TrackPoint {
	length := math.Hypot(north, east)
	if length == 0 {
		return point
	}
	angular, bearing := length/earthRadius, math.Atan2(east, north)
	lat, lon := point.Lat*math.Pi/180, point.Lon*math.Pi/180
	newLat := math.Asin(math.Sin(lat)*math.Cos(angular) + math.Cos(lat)*math.Sin(angular)*math.Cos(bearing))
	newLon := lon + math.Atan2(math.Sin(bearing)*math.Sin(angular)*math.Cos(lat), math.Cos(angular)-math.Sin(lat)*math.Sin(newLat))
	return TrackPoint{Lat: newLat * 180 / math.Pi, Lon: normalizeLon(newLon * 180 / math.Pi)}
}

func wgs84ToGCJ02(point TrackPoint) TrackPoint {
	if point.Lat <= 0.8246 || point.Lat >= 55.8272 || point.Lon <= 72.004 || point.Lon >= 137.8347 {
		return point
	}
	x, y := point.Lon-105, point.Lat-35
	lat := -100 + 2*x + 3*y + 0.2*y*y + 0.1*x*y + 0.2*math.Sqrt(math.Abs(x))
	lat += (20*math.Sin(6*x*math.Pi) + 20*math.Sin(2*x*math.Pi)) * 2 / 3
	lat += (20*math.Sin(y*math.Pi) + 40*math.Sin(y/3*math.Pi)) * 2 / 3
	lat += (160*math.Sin(y/12*math.Pi) + 320*math.Sin(y*math.Pi/30)) * 2 / 3
	lon := 300 + x + 2*y + 0.1*x*x + 0.1*x*y + 0.1*math.Sqrt(math.Abs(x))
	lon += (20*math.Sin(6*x*math.Pi) + 20*math.Sin(2*x*math.Pi)) * 2 / 3
	lon += (20*math.Sin(x*math.Pi) + 40*math.Sin(x/3*math.Pi)) * 2 / 3
	lon += (160*math.Sin(x/12*math.Pi) + 320*math.Sin(x/30*math.Pi)) * 2 / 3
	radLat := point.Lat * math.Pi / 180
	magic := 1 - 0.00669342162296594323*math.Sin(radLat)*math.Sin(radLat)
	root := math.Sqrt(magic)
	lat = lat * 180 / ((6378245 * (1 - 0.00669342162296594323)) / (magic * root) * math.Pi)
	lon = lon * 180 / (6378245 / root * math.Cos(radLat) * math.Pi)
	return TrackPoint{Lat: point.Lat + lat, Lon: point.Lon + lon}
}

func validateBoundary(points []TrackPoint, boundary string) error {
	if strings.TrimSpace(boundary) == "" {
		return nil
	}
	var polygon []TrackPoint
	for _, pair := range strings.Split(boundary, ";") {
		if strings.TrimSpace(pair) == "" {
			continue
		}
		parts := strings.Split(pair, ",")
		if len(parts) != 2 {
			return errors.New("运动场地围栏格式无效")
		}
		lat, latErr := strconv.ParseFloat(strings.TrimSpace(parts[0]), 64)
		lon, lonErr := strconv.ParseFloat(strings.TrimSpace(parts[1]), 64)
		point := TrackPoint{Lat: lat, Lon: lon}
		if latErr != nil || lonErr != nil || !validPoint(point) || len(polygon) >= 2048 {
			return errors.New("运动场地围栏包含无效坐标")
		}
		polygon = append(polygon, point)
	}
	if len(polygon) < 3 {
		return errors.New("运动场地围栏至少需要三个点")
	}
	area := 0.0
	origin := polygon[0]
	for i, a := range polygon {
		b := polygon[(i+1)%len(polygon)]
		area += (a.Lon-origin.Lon)*(b.Lat-origin.Lat) - (b.Lon-origin.Lon)*(a.Lat-origin.Lat)
	}
	if math.Abs(area) < 1e-15 {
		return errors.New("运动场地围栏不能是退化的多边形")
	}
	for _, point := range points {
		if !boundaryContains(point, polygon) {
			return errors.New("上传的轨迹超出所选场地围栏，请检查场地和坐标系")
		}
	}
	// 凹多边形不能只检查顶点；按围栏交点切分路线，逐段检查。
	for i := 1; i < len(points); i++ {
		a, b := points[i-1], points[i]
		rx, ry := b.Lon-a.Lon, b.Lat-a.Lat
		cuts := []float64{0, 1}
		for j, c := range polygon {
			d := polygon[(j+1)%len(polygon)]
			sx, sy := d.Lon-c.Lon, d.Lat-c.Lat
			denominator := rx*sy - ry*sx
			if math.Abs(denominator) < 1e-18 {
				continue
			}
			qx, qy := c.Lon-a.Lon, c.Lat-a.Lat
			fraction, edgeFraction := (qx*sy-qy*sx)/denominator, (qx*ry-qy*rx)/denominator
			if fraction > 0 && fraction < 1 && edgeFraction >= 0 && edgeFraction <= 1 {
				cuts = append(cuts, fraction)
			}
		}
		sort.Float64s(cuts)
		for j := 1; j < len(cuts); j++ {
			fraction := (cuts[j-1] + cuts[j]) / 2
			point := TrackPoint{Lat: a.Lat + ry*fraction, Lon: a.Lon + rx*fraction}
			if !boundaryContains(point, polygon) {
				return errors.New("轨迹的部分线段超出所选场地围栏，请调整路线")
			}
		}
	}
	return nil
}

func boundaryContains(point TrackPoint, polygon []TrackPoint) bool {
	inside, nearEdge := false, false
	for i, a := range polygon {
		b := polygon[(i+1)%len(polygon)]
		if (a.Lat > point.Lat) != (b.Lat > point.Lat) && point.Lon < (b.Lon-a.Lon)*(point.Lat-a.Lat)/(b.Lat-a.Lat)+a.Lon {
			inside = !inside
		}
		// 两米容差用于容纳 GPS 漂移。
		scale := math.Cos(point.Lat * math.Pi / 180)
		ax, ay := (a.Lon-point.Lon)*scale, a.Lat-point.Lat
		bx, by := (b.Lon-point.Lon)*scale, b.Lat-point.Lat
		dx, dy := bx-ax, by-ay
		fraction := 0.0
		if dx*dx+dy*dy > 0 {
			fraction = math.Max(0, math.Min(1, -(ax*dx+ay*dy)/(dx*dx+dy*dy)))
		}
		if math.Hypot(ax+fraction*dx, ay+fraction*dy)*math.Pi/180*earthRadius <= 2 {
			nearEdge = true
		}
	}
	return inside || nearEdge
}

func validateTrackBoundary(track []coordinate, boundary string) error {
	if strings.TrimSpace(boundary) == "" {
		return nil
	}
	points := make([]TrackPoint, len(track))
	for i, point := range track {
		points[i] = point.position()
	}
	return validateBoundary(points, boundary)
}
