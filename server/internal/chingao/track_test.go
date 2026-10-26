package chingao

import (
	"encoding/json"
	"fmt"
	"math"
	"math/rand"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestParseTrackFormats(t *testing.T) {
	tests := []struct {
		name, format, input string
		want                []TrackPoint
	}{
		{
			name: "GPX namespaced track with duplicate vertices", format: "gpx",
			input: `<gpx xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg><trkpt lat="30.55" lon="104"><ele>20</ele></trkpt><trkpt lat="30.55" lon="104"/><trkpt lat="30.551" lon="104.001"/></trkseg></trk></gpx>`,
			want:  []TrackPoint{{30.55, 104}, {30.551, 104.001}},
		},
		{
			name: "GPX connected segments", format: ".GPX",
			input: `<gpx><trk><trkseg><trkpt lat="30.55" lon="104"/><trkpt lat="30.551" lon="104"/></trkseg><trkseg><trkpt lat="30.551" lon="104"/><trkpt lat="30.552" lon="104"/></trkseg></trk></gpx>`,
			want:  []TrackPoint{{30.55, 104}, {30.551, 104}, {30.552, 104}},
		},
		{
			name: "GPX route", format: "gpx",
			input: `<gpx><rte><rtept lat="30.55" lon="104"/><rtept lat="30.551" lon="104"/></rte></gpx>`,
			want:  []TrackPoint{{30.55, 104}, {30.551, 104}},
		},
		{
			name: "KML line with altitude and unrelated Point", format: "kml",
			input: `<kml xmlns="http://www.opengis.net/kml/2.2"><Document><Placemark><Point><coordinates>105,31,0</coordinates></Point></Placemark><Placemark><LineString><coordinates>104,30.55,12
104.001,30.551,13 104.001,30.551,13</coordinates></LineString></Placemark></Document></kml>`,
			want: []TrackPoint{{30.55, 104}, {30.551, 104.001}},
		},
		{
			name: "KML with a byte order mark, declaration and CRLF line ends", format: "kml",
			input: "\xef\xbb\xbf<?xml version=\"1.0\" encoding=\"UTF-8\"?>\r\n<kml><Placemark><LineString><coordinates>104,30.55 104,30.551</coordinates></LineString></Placemark></kml>\r\n",
			want:  []TrackPoint{{30.55, 104}, {30.551, 104}},
		},
		{
			name: "GPX with a byte order mark", format: "gpx",
			input: "\xef\xbb\xbf<gpx><rte><rtept lat=\"30.55\" lon=\"104\"/><rtept lat=\"30.551\" lon=\"104\"/></rte></gpx>",
			want:  []TrackPoint{{30.55, 104}, {30.551, 104}},
		},
		{
			name: "KML connected line geometries", format: "kml",
			input: `<kml><MultiGeometry><LineString><coordinates>104,30.55 104,30.551</coordinates></LineString><LineString><coordinates>104,30.551 104,30.552</coordinates></LineString></MultiGeometry></kml>`,
			want:  []TrackPoint{{30.55, 104}, {30.551, 104}, {30.552, 104}},
		},
		{
			name: "KML ordered point markers", format: "kml",
			input: `<kml><Folder><Placemark><Point><coordinates>104,30.55</coordinates></Point></Placemark><Placemark><Point><coordinates>104.001,30.551</coordinates></Point></Placemark></Folder></kml>`,
			want:  []TrackPoint{{30.55, 104}, {30.551, 104.001}},
		},
		{
			name: "KML ring retains explicit closure", format: "kml",
			input: `<kml><Polygon><outerBoundaryIs><LinearRing><coordinates>104,30.55 104.001,30.55 104.001,30.551 104,30.55</coordinates></LinearRing></outerBoundaryIs></Polygon></kml>`,
			want:  []TrackPoint{{30.55, 104}, {30.55, 104.001}, {30.551, 104.001}, {30.55, 104}},
		},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			points, err := ParseTrack(strings.NewReader(test.input), test.format)
			if err != nil {
				t.Fatal(err)
			}
			if len(points) != len(test.want) {
				t.Fatalf("points = %v, want %v", points, test.want)
			}
			for i := range points {
				if points[i] != test.want[i] {
					t.Fatalf("point %d = %v, want %v", i, points[i], test.want[i])
				}
			}
		})
	}
}

func TestParseTrackRejectsMalformedOrDisjointRoutes(t *testing.T) {
	tests := []struct{ name, format, input string }{
		{"empty", "gpx", ""},
		{"unsupported", "csv", "1,2"},
		{"wrong root", "gpx", `<kml/>`},
		{"two roots", "gpx", `<gpx/><gpx/>`},
		{"text outside root", "gpx", `<gpx/>bad`},
		{"truncated XML", "gpx", `<gpx><trk>`},
		{"unclosed track point", "gpx", `<gpx><trk><trkseg><trkpt lat="30" lon="104"></trkseg></trk></gpx>`},
		{"missing longitude", "gpx", `<gpx><rte><rtept lat="30"/><rtept lat="31" lon="104"/></rte></gpx>`},
		{"duplicate latitude attribute", "gpx", `<gpx><rte><rtept lat="30" lat="31" lon="104"/><rtept lat="31" lon="104"/></rte></gpx>`},
		{"nonfinite latitude", "gpx", `<gpx><rte><rtept lat="NaN" lon="104"/><rtept lat="31" lon="104"/></rte></gpx>`},
		{"out of range latitude", "gpx", `<gpx><rte><rtept lat="91" lon="104"/><rtept lat="31" lon="104"/></rte></gpx>`},
		{"misplaced track segment", "gpx", `<gpx><trkseg><trkpt lat="30" lon="104"/><trkpt lat="31" lon="104"/></trkseg></gpx>`},
		{"only duplicates", "gpx", `<gpx><rte><rtept lat="30" lon="104"/><rtept lat="30" lon="104"/></rte></gpx>`},
		{"disjoint GPX", "gpx", `<gpx><trk><trkseg><trkpt lat="30.55" lon="104"/><trkpt lat="30.551" lon="104"/></trkseg><trkseg><trkpt lat="30.6" lon="104"/><trkpt lat="30.61" lon="104"/></trkseg></trk></gpx>`},
		{"disjoint KML", "kml", `<kml><LineString><coordinates>104,30.55 104,30.551</coordinates></LineString><LineString><coordinates>104,30.6 104,30.61</coordinates></LineString></kml>`},
		{"bad KML coordinate", "kml", `<kml><LineString><coordinates>104,30.55 invalid,31</coordinates></LineString></kml>`},
		{"nonfinite longitude", "kml", `<kml><LineString><coordinates>104,30.55 Inf,31</coordinates></LineString></kml>`},
		{"out of range longitude", "kml", `<kml><LineString><coordinates>104,30.55 181,31</coordinates></LineString></kml>`},
		{"missing latitude", "kml", `<kml><LineString><coordinates>104,30.55 104</coordinates></LineString></kml>`},
		{"nonfinite altitude", "kml", `<kml><LineString><coordinates>104,30.55 104,31,NaN</coordinates></LineString></kml>`},
		{"extra coordinate component", "kml", `<kml><LineString><coordinates>104,30.55 104,31,0,0</coordinates></LineString></kml>`},
		{"nested coordinates element", "kml", `<kml><LineString><coordinates><value>104,30.55</value></coordinates></LineString></kml>`},
		{"multiple coordinates in Point", "kml", `<kml><Point><coordinates>104,30.55 104,31</coordinates></Point></kml>`},
		{"external entity", "gpx", `<!DOCTYPE gpx [<!ENTITY route SYSTEM "file:///etc/passwd">]><gpx>&route;</gpx>`},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			if points, err := ParseTrack(strings.NewReader(test.input), test.format); err == nil {
				t.Fatalf("accepted invalid input: %v", points)
			}
		})
	}
	if _, err := ParseTrack(nil, "gpx"); err == nil {
		t.Fatal("accepted nil reader")
	}
}

func TestParseTrackLimits(t *testing.T) {
	tooMany := `<gpx><rte>` + strings.Repeat(`<rtept lat="30" lon="104"/>`, MaxTrackPoints+1) + `</rte></gpx>`
	if _, err := ParseTrack(strings.NewReader(tooMany), "gpx"); err == nil || !strings.Contains(err.Error(), "点数") {
		t.Fatalf("point-limit error = %v", err)
	}
	tooLarge := `<gpx><!--` + strings.Repeat("a", MaxTrackFileBytes) + `--></gpx>`
	if _, err := ParseTrack(strings.NewReader(tooLarge), "gpx"); err == nil || !strings.Contains(err.Error(), "MiB") {
		t.Fatalf("size-limit error = %v", err)
	}
	tooDeep := `<gpx>` + strings.Repeat(`<extension>`, 130) + strings.Repeat(`</extension>`, 130) + `</gpx>`
	if _, err := ParseTrack(strings.NewReader(tooDeep), "gpx"); err == nil || !strings.Contains(err.Error(), "嵌套") {
		t.Fatalf("depth-limit error = %v", err)
	}
}

func trackTestRoute() []TrackPoint {
	return []TrackPoint{{30.5525, 103.9965}, {30.5525, 103.9985}, {30.5545, 103.9985}, {30.5545, 103.9965}, {30.5525, 103.9965}}
}

func trackTestOptions() Options {
	return Options{SpeedKMH: 11.5, Cadence: 170, DurationSeconds: 1240, CoordinateSystem: "gcj02"}
}

func trackTestField() Field {
	return Field{ID: 27, SportType: 2, Name: "江安校区2号运动场", MinDistanceKM: 3, MinMinutes: 2, MinSpeedKMH: 1, MaxSpeedKMH: 17}
}

func TestValidateTrackFieldConstraints(t *testing.T) {
	tests := []struct {
		name   string
		change func(*Options, *Field, *[]TrackPoint)
	}{
		{"nonfinite speed", func(o *Options, _ *Field, _ *[]TrackPoint) { o.SpeedKMH = math.NaN() }},
		{"zero speed", func(o *Options, _ *Field, _ *[]TrackPoint) { o.SpeedKMH = 0 }},
		{"negative cadence", func(o *Options, _ *Field, _ *[]TrackPoint) { o.Cadence = -1 }},
		{"nonfinite cadence", func(o *Options, _ *Field, _ *[]TrackPoint) { o.Cadence = math.Inf(1) }},
		{"odd duration", func(o *Options, _ *Field, _ *[]TrackPoint) { o.DurationSeconds = 121 }},
		{"long duration", func(o *Options, _ *Field, _ *[]TrackPoint) { o.DurationSeconds = 7202 }},
		{"short duration", func(o *Options, _ *Field, _ *[]TrackPoint) { o.DurationSeconds = 60 }},
		{"insufficient fatigue-adjusted distance", func(o *Options, _ *Field, _ *[]TrackPoint) { o.DurationSeconds = 1080 }},
		{"speed above field limit", func(o *Options, _ *Field, _ *[]TrackPoint) { o.SpeedKMH = 17.01 }},
		{"speed below field limit", func(o *Options, _ *Field, _ *[]TrackPoint) { o.SpeedKMH = 0.99 }},
		{"unsupported random waypoints", func(_ *Options, f *Field, _ *[]TrackPoint) { f.RandomWaypoints = true }},
		{"bad field ID", func(_ *Options, f *Field, _ *[]TrackPoint) { f.ID = 0 }},
		{"bad sport type", func(_ *Options, f *Field, _ *[]TrackPoint) { f.SportType = 0 }},
		{"nonfinite field limit", func(_ *Options, f *Field, _ *[]TrackPoint) { f.MinMinutes = math.NaN() }},
		{"negative field limit", func(_ *Options, f *Field, _ *[]TrackPoint) { f.MinDistanceKM = -1 }},
		{"inverted speed limits", func(_ *Options, f *Field, _ *[]TrackPoint) { f.MaxSpeedKMH = 0.5 }},
		{"unknown coordinate system", func(o *Options, _ *Field, _ *[]TrackPoint) { o.CoordinateSystem = "bd09" }},
		{"invalid route coordinate", func(_ *Options, _ *Field, p *[]TrackPoint) { (*p)[0].Lat = math.NaN() }},
		{"tiny route", func(_ *Options, _ *Field, p *[]TrackPoint) { *p = []TrackPoint{{30.55, 104}, {30.55001, 104}} }},
		{"degenerate route", func(_ *Options, _ *Field, p *[]TrackPoint) { *p = []TrackPoint{{30.55, 104}, {30.55, 104}} }},
		{"outside field boundary", func(_ *Options, f *Field, _ *[]TrackPoint) {
			f.Boundary = "30.56,104;30.56,104.001;30.561,104.001;30.561,104"
		}},
		{"malformed boundary", func(_ *Options, f *Field, _ *[]TrackPoint) { f.Boundary = "invalid" }},
		{"nonfinite boundary", func(_ *Options, f *Field, _ *[]TrackPoint) { f.Boundary = "NaN,104;30,104;31,104" }},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			opts, field, points := trackTestOptions(), trackTestField(), trackTestRoute()
			test.change(&opts, &field, &points)
			if _, err := GenerateTrack(points, opts, field); err == nil {
				t.Fatal("accepted invalid track request")
			}
		})
	}
	if _, err := GenerateTrack(trackTestRoute(), trackTestOptions(), trackTestField()); err != nil {
		t.Fatal(err)
	}
	// isUseSensor 计步补距开关不增加上传要求。
	sensor := trackTestField()
	sensor.UseSensor = true
	if _, err := GenerateTrack(trackTestRoute(), trackTestOptions(), sensor); err != nil {
		t.Fatalf("rejected a field with the step-counter aid: %v", err)
	}
}

func TestWGS84ConversionAndGCJ02Preservation(t *testing.T) {
	// 向量来自提供的 example.py 在四川大学校区的坐标转换。
	point := wgs84ToGCJ02(TrackPoint{Lat: 30.55, Lon: 104})
	if math.Abs(point.Lat-30.54737386848625) > 1e-8 || math.Abs(point.Lon-104.00226931774046) > 1e-8 {
		t.Fatalf("converted coordinate = %.12f, %.12f", point.Lat, point.Lon)
	}
	outside := TrackPoint{Lat: 51.5, Lon: -0.12}
	if got := wgs84ToGCJ02(outside); got != outside {
		t.Fatalf("outside-China coordinate changed: %v", got)
	}
	path, err := prepareRoute(trackTestRoute(), Options{CoordinateSystem: "gcj02"})
	if err != nil {
		t.Fatal(err)
	}
	if path.points[0] != trackTestRoute()[0] {
		t.Fatal("GCJ02 input was converted a second time")
	}
	wgs, err := prepareRoute(trackTestRoute(), Options{})
	if err != nil {
		t.Fatal(err)
	}
	if distance(wgs.points[0], trackTestRoute()[0]) < 200 {
		t.Fatal("default coordinate system did not apply WGS84 conversion")
	}
}

func TestTrackBoundaryChecksCoordinateSystemAndEdges(t *testing.T) {
	boundary := "30.552,103.996;30.552,103.999;30.555,103.999;30.555,103.996;"
	field, opts := trackTestField(), trackTestOptions()
	field.Boundary = boundary
	if _, err := GenerateTrack(trackTestRoute(), opts, field); err != nil {
		t.Fatal(err)
	}
	opts.CoordinateSystem = "wgs84"
	if _, err := GenerateTrack(trackTestRoute(), opts, field); err == nil {
		t.Fatal("WGS84 input passed the GCJ02 fence without correction")
	}
	if err := validateBoundary([]TrackPoint{{30.552, 103.997}}, boundary); err != nil {
		t.Fatalf("point on edge rejected: %v", err)
	}
	if err := validateBoundary([]TrackPoint{{30.55199, 103.997}}, boundary); err != nil {
		t.Fatalf("one metre of GPS tolerance rejected: %v", err)
	}
	if err := validateBoundary([]TrackPoint{{30.5519, 103.997}}, boundary); err == nil {
		t.Fatal("point eleven metres outside the field was accepted")
	}
	concave := "30,104;30,104.003;30.003,104.003;30.003,104.002;30.001,104.002;30.001,104.001;30.003,104.001;30.003,104"
	points := []TrackPoint{{30.002, 104.0005}, {30.002, 104.0025}}
	if err := validateBoundary(points[:1], concave); err != nil {
		t.Fatal("start vertex should be inside concave polygon")
	}
	if err := validateBoundary(points[1:], concave); err != nil {
		t.Fatal("end vertex should be inside concave polygon")
	}
	if err := validateBoundary(points, concave); err == nil {
		t.Fatal("route crossing outside a concave polygon was accepted")
	}
	if err := validateBoundary([]TrackPoint{{30, 104}}, "30,104;31,104;32,104"); err == nil {
		t.Fatal("degenerate polygon was accepted")
	}
}

func TestOpenRouteRoundTripsAndClosedRouteLoops(t *testing.T) {
	open := []TrackPoint{{30.55, 104}, {30.55, 104.001}}
	path, err := prepareRoute(open, Options{CoordinateSystem: "gcj02"})
	if err != nil {
		t.Fatal(err)
	}
	if path.closed || distance(path.at(path.length()), open[1]) > 0.001 || distance(path.at(path.length()*2), open[0]) > 0.001 {
		t.Fatal("open route did not reverse at its endpoint")
	}
	if distance(path.at(path.length()*1.5), path.at(path.length()*0.5)) > 0.001 {
		t.Fatal("open route's return did not use the same path")
	}
	closed, err := prepareRoute(trackTestRoute(), Options{CoordinateSystem: "gcj02"})
	if err != nil {
		t.Fatal(err)
	}
	if !closed.closed || distance(closed.at(1), closed.at(closed.length()+1)) > 0.001 {
		t.Fatal("closed route did not wrap continuously")
	}
	field := trackTestField()
	field.MinDistanceKM = 0
	for _, route := range []routePath{path, closed} {
		for _, initialSpeed := range []float64{1, 17} {
			opts := Options{SpeedKMH: initialSpeed, Cadence: 180, DurationSeconds: 600, CoordinateSystem: "gcj02"}
			for seed := int64(0); seed < 10; seed++ {
				track, _, err := simulateCoordinates(route, opts, field, rand.New(rand.NewSource(seed)))
				if err != nil {
					t.Fatalf("speed %.2f seed %d: %v", initialSpeed, seed, err)
				}
				for i := 1; i < len(track); i++ {
					speed := distance(track[i-1].position(), track[i].position()) / 2 * 3.6
					if speed < field.MinSpeedKMH || speed > field.MaxSpeedKMH {
						t.Fatalf("coordinate speed %.5f outside limits at point %d", speed, i)
					}
				}
			}
		}
	}
}

func TestTrackFatigueAndSmoothRandomNoise(t *testing.T) {
	opts, field := trackTestOptions(), trackTestField()
	path, err := prepareRoute(trackTestRoute(), opts)
	if err != nil {
		t.Fatal(err)
	}
	track, steps, err := simulateCoordinates(path, opts, field, rand.New(rand.NewSource(7)))
	if err != nil {
		t.Fatal(err)
	}
	quarter := len(track) / 4
	early, late, maxChange, total := 0.0, 0.0, 0.0, 0.0
	for i := 1; i < len(track); i++ {
		modelSpeed := track[i].Distance / trackInterval * 3.6 // 位移反算速度（km/h）
		if i <= quarter {
			early += track[i].Speed
		}
		if i >= len(track)-quarter {
			late += track[i].Speed
		}
		if i > 1 {
			maxChange = math.Max(maxChange, math.Abs(modelSpeed-track[i-1].Distance/trackInterval*3.6))
		}
		// 官方 s 来自 AMap 瞬时速度（km/h），与位移速度独立，只差测量噪声与两位小数舍入。
		if math.Abs(track[i].Speed-modelSpeed) > 1.0 {
			t.Fatalf("point %d reported speed %.2f disagrees with displacement %.2f", i, track[i].Speed, modelSpeed)
		}
		total += track[i].Distance
	}
	if (early-late)/float64(quarter) < 0.6 {
		t.Fatalf("fatigue not visible: early %.4f km/h, late %.4f km/h", early/float64(quarter), late/float64(quarter))
	}
	if maxChange > 1.2 {
		t.Fatalf("speed noise is not smooth: largest change %.3f km/h", maxChange)
	}
	if steps < 3300 || steps > 3550 {
		t.Fatalf("cadence integration over %d seconds produced %d steps", opts.DurationSeconds, steps)
	}
	second, _, err := simulateCoordinates(path, opts, field, rand.New(rand.NewSource(8)))
	if err != nil {
		t.Fatal(err)
	}
	if math.Abs(total-second[len(second)-1].Total) < 0.01 {
		t.Fatal("speed noise was unchanged by a different random seed")
	}
	// 在起始东西向直线上，纬度偏移可独立测量横向坐标噪声。
	// 检查一段时间，避免刚好挑中两个舍入后相同的坐标而误判没有噪声。
	latitudes := map[float64]bool{}
	for _, point := range track[:30] {
		latitudes[point.Lat] = true
	}
	if len(latitudes) < 2 {
		t.Fatal("generated positions have no lateral coordinate noise")
	}
}

func TestMotionNoiseIsReproducibleAndVariesAcrossRuns(t *testing.T) {
	opts, field := trackTestOptions(), trackTestField()
	path, err := prepareRoute(trackTestRoute(), opts)
	if err != nil {
		t.Fatal(err)
	}
	stepCounts, distances := map[int]bool{}, map[float64]bool{}
	for seed := int64(0); seed < 32; seed++ {
		points, steps, err := simulateCoordinates(path, opts, field, rand.New(rand.NewSource(seed)))
		if err != nil {
			t.Fatal(err)
		}
		stepCounts[steps] = true
		distances[points[len(points)-1].Total] = true
		early, late := 0.0, 0.0
		quarter := (len(points) - 1) / 4
		for i := 1; i <= quarter; i++ {
			early += points[i].Speed
			late += points[len(points)-i].Speed
		}
		if early <= late {
			t.Fatalf("种子 %d 没有整体疲劳减速", seed)
		}
		for i := 1; i < len(points); i++ {
			// 首点是官方的零值占位（ac=0），精度比较从第二个移动点开始。
			if i >= 2 && math.Abs(points[i].Accuracy-points[i-1].Accuracy) > 1.5 {
				t.Fatal("定位精度噪声不应每两秒独立跳变")
			}
			if points[i].Time <= points[i-1].Time || points[i].Time-points[i-1].Time > 4300 {
				t.Fatal("时间戳必须单调且间隔在真实回调抖动范围内")
			}
		}
		// 检查输出坐标反算的速度，避免只放大配置值、最终轨迹却仍过于平滑。
		// 去掉疲劳趋势后测波动；两秒差分同时拦住退化成近匀速或独立白噪声。
		residualSquares, deltaSquares := 0.0, 0.0
		for i := 1; i < len(points); i++ {
			baseline := targetSpeed(opts.SpeedKMH, float64(i*trackInterval)/float64(opts.DurationSeconds), 0, field)
			residual := points[i].Distance/trackInterval*3.6 - baseline
			if math.Abs(residual) > speedNoiseLimitKMH+0.15 {
				t.Fatal("实际速度扰动超出噪声与坐标舍入误差上界")
			}
			residualSquares += residual * residual
			if i > 1 {
				delta := (points[i].Distance - points[i-1].Distance) / trackInterval * 3.6
				deltaSquares += delta * delta
			}
		}
		residualRMS := math.Sqrt(residualSquares / float64(len(points)-1))
		deltaRMS := math.Sqrt(deltaSquares / float64(len(points)-2))
		if residualRMS < 0.15 || residualRMS > 0.5 || deltaRMS < 0.12 || deltaRMS > 0.35 {
			t.Fatalf("种子 %d 速度扰动异常：偏差 RMS %.3f，两秒差分 RMS %.3f km/h", seed, residualRMS, deltaRMS)
		}
		if points[len(points)-1].Total < ConservativeDistanceMeters(opts, field) {
			t.Fatal("保守估算不能高于生成轨迹的实际距离")
		}
		if seed == 0 {
			repeated, repeatedSteps, err := simulateCoordinates(path, opts, field, rand.New(rand.NewSource(seed)))
			originalJSON, _ := json.Marshal(points)
			repeatedJSON, _ := json.Marshal(repeated)
			if err != nil || repeatedSteps != steps || string(originalJSON) != string(repeatedJSON) {
				t.Fatal("固定种子必须能复现同一运动，方便离线诊断")
			}
		}
	}
	if len(stepCounts) < 10 || len(distances) < 20 {
		t.Fatalf("随机扰动退化：32 次运行只有 %d 种步数、%d 种距离", len(stepCounts), len(distances))
	}

}

func TestConservativeDistanceWithLargerSpeedNoise(t *testing.T) {
	// 同一数值供 Swift ChingaoTests 校验，扩大噪声后不能继续高估时限内的最低里程。
	for _, test := range []struct{ speed, want float64 }{{11.5, 3239.5256492746153}, {9, 2451.729935084476}} {
		opts := Options{SpeedKMH: test.speed, Cadence: 170, DurationSeconds: 1200}
		if got := ConservativeDistanceMeters(opts, trackTestField()); math.Abs(got-test.want) > 0.001 {
			t.Fatalf("起步速度 %.1f: 保守里程 %.6f，期望 %.6f", test.speed, got, test.want)
		}
	}
}

func TestDistanceDrivenTrackStopsAtFirstTargetCrossing(t *testing.T) {
	opts, field := trackTestOptions(), trackTestField()
	opts.SpeedKMH, opts.DurationSeconds = 11.5, 1200
	field.MinMinutes = 0
	for seed := int64(0); seed < 32; seed++ {
		target := 3020 + float64(seed%31)
		track, err := generateTrackUntil(trackTestRoute(), opts, field, rand.New(rand.NewSource(seed)), target)
		if err != nil {
			t.Fatal(err)
		}
		last := len(track.points) - 1
		if track.points[last].Total < target || track.points[last-1].Total >= target {
			t.Fatal("应在首个超过目标的采样点结束")
		}
		if track.points[last].Total-target > field.MaxSpeedKMH/3.6*trackInterval+0.01 {
			t.Fatal("只能多出至多一个采样间隔的距离")
		}
		if track.duration >= 1200 || track.duration < 900 || track.duration != last*trackInterval {
			t.Fatalf("实际时长不应等于配置上限: %d", track.duration)
		}
		raw, end, err := track.Payload(&Account{Info: UserInfo{XH: "offline", Name: "测试"}}, "distance-run", time.Unix(0, 0))
		// 结束时刻 = 末点 + 按停延迟（0.5~2.4s），略晚于名义时长。
		if err != nil || end.Unix() < int64(track.duration) || end.Unix() > int64(track.duration)+20 {
			t.Fatalf("结束时刻未跟随实际时长: %v (duration=%d, end=%d)", end, track.duration, end.Unix())
		}
		if seed == 0 {
			samples, err := SensorSamples(raw)
			var summary struct {
				ActiveTime string `json:"activeTime"`
			}
			if err := json.Unmarshal(raw, &summary); err != nil {
				t.Fatal(err)
			}
			activeSeconds := parseDuration(summary.ActiveTime)
			if err != nil || len(decodeSensor(t, samples)) != activeSeconds*10 {
				t.Fatal("传感器采样必须跟随按停前的实际时长")
			}
		}
	}
}

func TestDistanceDrivenTrackHonorsMinimumTimeAndMaximumBudget(t *testing.T) {
	opts, field := trackTestOptions(), trackTestField()
	opts.SpeedKMH, opts.DurationSeconds, field.MinMinutes = 11.5, 1200, 20
	track, err := generateTrackUntil(trackTestRoute(), opts, field, rand.New(rand.NewSource(0)), 3030)
	if err != nil || track.DurationSeconds() != 1200 {
		t.Fatal("达到距离后仍应满足场地最短时间")
	}
	field.MinMinutes, opts.DurationSeconds = 0, 600
	if _, err := GenerateTrackToDistance(trackTestRoute(), opts, field, 3030); err == nil {
		t.Fatal("安全时限内跑不满时不能生成可提交任务")
	}
	for _, target := range []float64{0, 3000, math.NaN(), math.Inf(1)} {
		if _, err := GenerateTrackToDistance(trackTestRoute(), opts, field, target); err == nil {
			t.Fatal("应拒绝无效或没有余量的目标")
		}
	}
}

func TestTrackIsFinalBeforeSportID(t *testing.T) {
	// 路线在围栏外 1.4 米虽在容差内，但坐标噪声仍可能使最终轨迹越界。
	lat, offset := 30.5525, 1.4/earthRadius*180/math.Pi
	route := []TrackPoint{{lat, 103.9965}, {lat, 103.9985}}
	field := trackTestField()
	field.MinDistanceKM = 0
	field.Boundary = fmt.Sprintf("%.9f,103.99;%.9f,104.01;30.56,104.01;30.56,103.99", lat+offset, lat+offset)
	opts := Options{SpeedKMH: 10, Cadence: 170, DurationSeconds: 120, CoordinateSystem: "gcj02"}
	account := &Account{Info: UserInfo{XH: "123", Name: "测试"}}
	accepted, rejected := 0, 0
	for seed := int64(1); seed <= 50; seed++ {
		track, err := generateTrack(route, opts, field, rand.New(rand.NewSource(seed)))
		if err != nil {
			rejected++
			continue
		}
		accepted++
		// 无论何时开始，载荷必须使用已经完成校验的坐标。
		for _, begin := range []time.Time{time.Unix(1, 0), time.Unix(1791987078, 0)} {
			raw, _, err := track.Payload(account, "id", begin)
			if err != nil {
				t.Fatal(err)
			}
			var payload struct {
				Coordinate []coordinate `json:"coordinate"`
			}
			if err := json.Unmarshal(raw, &payload); err != nil {
				t.Fatal(err)
			}
			for i, point := range payload.Coordinate {
				// 官方首点 t 为零值占位，其余点为 begin + 相对偏移。
				wantTime := begin.UnixMilli() + track.points[i].Time
				if i == 0 {
					wantTime = 0
				}
				if point.position() != track.points[i].position() || point.Time != wantTime {
					t.Fatalf("seed %d: payload point %d differs from the generated track", seed, i)
				}
			}
			if err := validateTrackBoundary(payload.Coordinate, field.Boundary); err != nil {
				t.Fatalf("seed %d: %v", seed, err)
			}
		}
	}
	if accepted == 0 || rejected == 0 {
		t.Fatalf("accepted %d and rejected %d runs, want both", accepted, rejected)
	}
}


func TestClosedRouteLapsTakeDistinctLines(t *testing.T) {
	// 闭环路线（操场绕圈）每一圈的走线必须不同：横向「走线慢漂移」让同一点位在不同圈
	// 的横向位置差典型 ~2m（真实跑者在跑道上左右换线），且固定种子可复现。
	radius := 63.66 // 周长 400m
	center := TrackPoint{30.5565, 103.9948}
	loop := make([]TrackPoint, 0, 37)
	for i := 0; i <= 36; i++ {
		angle := 2 * math.Pi * float64(i) / 36
		loop = append(loop, TrackPoint{
			Lat: center.Lat + radius/111320*math.Sin(angle),
			Lon: center.Lon + radius/(111320*math.Cos(center.Lat*math.Pi/180))*math.Cos(angle),
		})
	}
	path, err := prepareRoute(loop, Options{CoordinateSystem: "gcj02"})
	if err != nil || !path.closed {
		t.Fatalf("环形路线准备失败: closed=%v %v", path.closed, err)
	}
	field := trackTestField()
	field.MinDistanceKM = 3
	opts := Options{SpeedKMH: 11.5, Cadence: 170, DurationSeconds: 1200, CoordinateSystem: "gcj02"}
	track, err := generateTrackUntil(loop, opts, field, rand.New(rand.NewSource(42)), 3040)
	if err != nil {
		t.Fatal(err)
	}
	// 按沿路径相位（mod 周长）分桶，桶内到中线横向距离的极差 = 不同圈的走线差。
	buckets := map[int][]float64{}
	for _, p := range track.points {
		phase := int(math.Mod(p.Total, path.length()) / 5)
		buckets[phase] = append(buckets[phase], signedLateralDistance(p.position(), loop))
	}
	sumSpread, maxSpread, count := 0.0, 0.0, 0
	for _, values := range buckets {
		if len(values) < 2 {
			continue
		}
		min, max := values[0], values[0]
		for _, v := range values {
			min, max = math.Min(min, v), math.Max(max, v)
		}
		sumSpread, count = sumSpread+max-min, count+1
		if max-min > maxSpread {
			maxSpread = max - min
		}
	}
	if count < 60 || sumSpread/float64(count) < 1.2 || maxSpread < 2.0 {
		t.Fatalf("闭环逐圈走线差异不足: 桶=%d 平均=%.2fm 最大=%.2fm", count, sumSpread/float64(count), maxSpread)
	}
	repeated, err := generateTrackUntil(loop, opts, field, rand.New(rand.NewSource(42)), 3040)
	if err != nil {
		t.Fatal(err)
	}
	firstJSON, _ := json.Marshal(track.points)
	secondJSON, _ := json.Marshal(repeated.points)
	if string(firstJSON) != string(secondJSON) {
		t.Fatal("固定种子必须复现同一走线")
	}
}

// signedLateralDistance 计算点到环形路线中线的有符号横向距离（叉积定向）。
func signedLateralDistance(p TrackPoint, loop []TrackPoint) float64 {
	min, signed := math.Inf(1), 0.0
	for i := 0; i+1 < len(loop); i++ {
		a, b := loop[i], loop[i+1]
		ax, ay := (b.Lon-a.Lon)*111320*math.Cos(p.Lat*math.Pi/180), (b.Lat-a.Lat)*111320
		bx, by := (p.Lon-a.Lon)*111320*math.Cos(p.Lat*math.Pi/180), (p.Lat-a.Lat)*111320
		length := math.Hypot(ax, ay)
		if length == 0 {
			continue
		}
		t := math.Max(0, math.Min(1, (ax*bx+ay*by)/(length*length)))
		d := math.Hypot(bx-ax*t, by-ay*t)
		if d < min {
			min = d
			signed = d
			if ax*by-ay*bx < 0 {
				signed = -d
			}
		}
	}
	return signed
}

func TestPayloadConsistency(t *testing.T) {
	opts, field := trackTestOptions(), trackTestField()
	account := &Account{Info: UserInfo{XH: "2025141530001", Name: "张三"}}
	begin := time.Date(2026, 10, 15, 3, 47, 10, 432000000, time.UTC)
	generated, err := GenerateTrack(trackTestRoute(), opts, field)
	if err != nil {
		t.Fatal(err)
	}
	raw, _, err := generated.Payload(account, "sport-id", begin)
	if err != nil {
		t.Fatal(err)
	}
	var payload map[string]json.RawMessage
	if err := json.Unmarshal(raw, &payload); err != nil {
		t.Fatal(err)
	}
	assertAndroidPayloadSchema(t, raw)
	var track []coordinate
	if err := json.Unmarshal(payload["coordinate"], &track); err != nil {
		t.Fatal(err)
	}
	if len(track) != opts.DurationSeconds/2+1 {
		t.Fatalf("coordinate sample count = %d", len(track))
	}
	// 官方首点：三参构造器，t/s/ac/d/da/st/sta 全为零值。
	if track[0].Distance != 0 || track[0].Total != 0 || track[0].Speed != 0 || track[0].Accuracy != 0 || track[0].Time != 0 {
		t.Fatalf("initial fix is not the official zero placeholder: %+v", track[0])
	}
	total := 0.0
	for i := 1; i < len(track); i++ {
		actualDistance := distance(track[i-1].position(), track[i].position())
		if math.Abs(actualDistance-track[i].Distance) > 0.006 {
			t.Fatalf("point %d distance disagrees with coordinates: %+v", i, track[i])
		}
		total += track[i].Distance
		if math.Abs(total-track[i].Total) > 1e-6 {
			t.Fatalf("point %d cumulative distance = %f, want %f", i, track[i].Total, total)
		}
		if track[i].Time <= track[i-1].Time {
			t.Fatalf("point %d timestamps not monotonic", i)
		}
		if track[i].Status < track[i-1].Status || track[i].State < 0 {
			t.Fatalf("point %d step counters not monotonic: %d/%d", i, track[i].State, track[i].Status)
		}
	}
	if firstDelay := track[1].Time - begin.In(time.FixedZone("Asia/Shanghai", 8*60*60)).UnixMilli(); firstDelay < 900 || firstDelay > 3000 {
		t.Fatalf("first moving point should land about one second after start: %d", firstDelay)
	}
	getString := func(key string) string {
		t.Helper()
		var value string
		if err := json.Unmarshal(payload[key], &value); err != nil {
			t.Fatalf("%s is not a string: %v", key, err)
		}
		return value
	}
	if getString("name") != account.Info.Name || getString("planRouteName") != field.Name || getString("xh") != account.Info.XH || getString("routeId") != "27" {
		t.Fatal("user or field identity is inconsistent")
	}
	// activeTime = 末点时刻 + 按停延迟（官方 dlTime 秒计数器含按停前的收尾）。
	activeSeconds := parseDuration(getString("activeTime"))
	beijing := time.FixedZone("Asia/Shanghai", 8*60*60)
	lastOffset := track[len(track)-1].Time - begin.In(beijing).UnixMilli()
	if activeSeconds < int(lastOffset/1000) || activeSeconds > int(lastOffset/1000)+5 {
		t.Fatalf("activeTime %d does not cover last point offset %d plus stop delay", activeSeconds, lastOffset/1000)
	}
	if getString("beginTime") != begin.In(beijing).Format("2006-01-02 15:04:05") {
		t.Fatalf("beginTime = %s", getString("beginTime"))
	}
	endTime, err := time.ParseInLocation("2006-01-02 15:04:05", getString("endTime"), beijing)
	if err != nil {
		t.Fatal(err)
	}
	endMs := endTime.UnixMilli() - begin.In(beijing).UnixMilli()
	if endMs <= lastOffset || endMs > lastOffset+2500 {
		t.Fatalf("endTime should trail the last fix by 0.5~2.4s, gap = %dms", endMs-lastOffset)
	}
	// 时间字符串为秒精度，允许 1 秒内的显示舍入差。
	if math.Abs(float64(endMs)/1000-float64(activeSeconds)) > 1.5 {
		t.Fatalf("endTime %dms disagrees with activeTime %ds", endMs, activeSeconds)
	}
	// 官方数值字符串是 Java Double.toString 形态（最短表示，整数补 .0）。
	if getString("odometer") != javaDouble(round(total/1000, 2)) {
		t.Errorf("odometer = %s, want %s", getString("odometer"), javaDouble(round(total/1000, 2)))
	}
	if getString("avgSpeed") != javaDouble(round(total/float64(activeSeconds)*3.6, 2)) {
		t.Errorf("avgSpeed = %s", getString("avgSpeed"))
	}
	maximum, minimum := officialSpeedWindows(generated.points, lastOffset, field.MaxSpeedKMH)
	if getString("maxSpeedPerHour") != javaDouble(maximum) || getString("minSpeedPerHour") != javaDouble(minimum) {
		t.Errorf("speed extremes = %s/%s, want %s/%s", getString("maxSpeedPerHour"), getString("minSpeedPerHour"), javaDouble(maximum), javaDouble(minimum))
	}
	if minimum < 0.10-1e-9 {
		t.Errorf("官方 minSpeedPerHour 兜底为 0.10，得到 %s", getString("minSpeedPerHour"))
	}
	if getString("beganPoint") != javaDouble(track[0].Lat)+"|"+javaDouble(track[0].Lon) || getString("endPoint") != javaDouble(track[len(track)-1].Lat)+"|"+javaDouble(track[len(track)-1].Lon) {
		t.Fatal("start/end point strings disagree with GPS coordinates")
	}
	var steps int
	if err := json.Unmarshal(payload["stepCount"], &steps); err != nil {
		t.Fatal(err)
	}
	if steps != track[len(track)-1].Status {
		t.Fatal("stepCount must equal the final cumulative step counter")
	}
	stepSum := 0
	for _, point := range track {
		stepSum += point.State
	}
	if stepSum != steps {
		t.Fatal("segment steps must add up to stepCount")
	}
	if getString("stepMinute") != javaDouble(round(float64(steps)/round(float64(activeSeconds)/60, 2), 2)) {
		t.Fatal("average cadence is inconsistent with the number of steps")
	}
	if getString("avgPace") != officialPaceFromSpeed(round(total/float64(activeSeconds)*3.6, 2)) {
		t.Fatalf("avgPace = %s", getString("avgPace"))
	}
	var minuteSpeed, pace []map[string]string
	if err := json.Unmarshal(payload["minuteSpeed"], &minuteSpeed); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(payload["pace"], &pace); err != nil {
		t.Fatal(err)
	}
	// 官方 minuteSpeed 只记整分钟边界的瞬时速度，没有不足一分钟的末段条目。
	if len(minuteSpeed) != activeSeconds/60 || len(pace) != int(total/1000) {
		t.Fatalf("summary counts: minute=%d, pace=%d, distance=%.2f", len(minuteSpeed), len(pace), total)
	}
	for i, minute := range minuteSpeed {
		if minute["min"] != strconv.Itoa(i+1) {
			t.Fatal("minute indices are not consecutive")
		}
		value, err := strconv.ParseFloat(minute["v"], 64)
		if err != nil || value < field.MinSpeedKMH-1 || value > field.MaxSpeedKMH+1 {
			t.Fatalf("minute %d speed %q outside field limits", i+1, minute["v"])
		}
	}
	paceSeconds := 0
	for i, segmentPace := range pace {
		if segmentPace["km"] != strconv.Itoa(i+1) {
			t.Fatal("kilometre indices are not consecutive")
		}
		var minutes, seconds int
		if _, err := fmt.Sscanf(segmentPace["t"], "%d'%d''", &minutes, &seconds); err != nil {
			t.Fatal(err)
		}
		paceSeconds += minutes*60 + seconds
	}
	if paceSeconds+parseDuration(getString("lastOdometerTime")) > activeSeconds {
		t.Fatalf("配速分段 %ds + 末段 %s 超过总时长 %ds", paceSeconds, getString("lastOdometerTime"), activeSeconds)
	}
	if parseDuration(getString("lastOdometerTime")) < activeSeconds-paceSeconds-4 {
		t.Fatalf("末段 %s 与配速分段之和偏离总时长 %ds 过多", getString("lastOdometerTime"), activeSeconds)
	}
}

func parseDuration(text string) int {
	var hours, minutes, seconds int
	if _, err := fmt.Sscanf(text, "%d:%d:%d", &hours, &minutes, &seconds); err != nil {
		return -1 << 30
	}
	return hours*3600 + minutes*60 + seconds
}

func TestSummarizeTrackLastPartialKilometre(t *testing.T) {
	// 官方口径（m2249/C0813.m5236）：整公里按秒计数器 ceil 登记、配速分钟两位小数拆位取整秒。
	for _, test := range []struct {
		name   string
		totals []float64
		paces  []string
		tail   int
	}{
		{"不足一公里", []float64{0, 200, 450, 900}, nil, 6},
		{"终点恰好一公里", []float64{0, 250, 750, 1000}, []string{"00'06''"}, 0},
		{"整公里位于相邻采样中间", []float64{0, 200, 600, 1100, 1350}, []string{"00'06''"}, 2},
		{"官方显示截断后配速之和不超过总时长", []float64{0, 1250, 2500, 3750, 4000}, []string{"00'01''", "00'01''", "00'01''", "00'03''"}, 0},
		{"一次采样跨多个整公里", []float64{0, 2500, 3100}, []string{"00'01''", "00'01''", "00'01''"}, 0},
		{"整公里后停留也计入末段", []float64{0, 1000, 1000, 1500}, []string{"00'01''"}, 4},
	} {
		t.Run(test.name, func(t *testing.T) {
			points := make([]coordinate, len(test.totals))
			for i, total := range test.totals {
				points[i].Total = total
				points[i].Time = int64(i * trackInterval * 1000)
			}
			duration := (len(points) - 1) * trackInterval
			paces, lastKMSeconds := officialPace(points)
			tail := duration - lastKMSeconds
			if len(paces) != len(test.paces) || tail != test.tail {
				t.Fatalf("配速=%v，末段=%d；期望配速=%v，末段=%d", paces, tail, test.paces, test.tail)
			}
			totalSeconds := tail
			for i, pace := range paces {
				if pace["km"] != strconv.Itoa(i+1) || pace["t"] != test.paces[i] {
					t.Fatalf("第 %d 公里配速=%v，期望 %s", i+1, pace, test.paces[i])
				}
				var minutes, seconds int
				if _, err := fmt.Sscanf(pace["t"], "%d'%d''", &minutes, &seconds); err != nil {
					t.Fatal(err)
				}
				totalSeconds += minutes*60 + seconds
			}
			// 官方显示公式（分钟两位小数、秒位截断）会丢失不足 0.6 秒/段，只保证不超过总时长。
			if totalSeconds > duration {
				t.Fatalf("整公里与末段之和=%d，超过总时长=%d", totalSeconds, duration)
			}
		})
	}
}

func TestPayloadLastPartialKilometreFromRecordedSummary(t *testing.T) {
	// 只保留 2026-10-17 联调的累计里程，不包含账号、姓名或经纬度。
	raw, err := os.ReadFile("testdata/summary-20261017.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct {
		DurationSeconds          int       `json:"duration_seconds"`
		CumulativeMeters         []float64 `json:"cumulative_meters"`
		ExpectedPace             []string  `json:"expected_pace"`
		ExpectedLastOdometerTime string    `json:"expected_last_odometer_time"`
	}
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatal(err)
	}
	points := make([]coordinate, len(fixture.CumulativeMeters))
	for i, total := range fixture.CumulativeMeters {
		points[i] = coordinate{Time: int64(i * trackInterval * 1000), Total: total}
	}
	track := &Track{field: trackTestField(), duration: fixture.DurationSeconds, points: points, steps: 3332}
	payload, _, err := track.Payload(&Account{Info: UserInfo{XH: "offline", Name: "测试"}}, "offline-run", time.Unix(0, 0))
	if err != nil {
		t.Fatal(err)
	}
	var result struct {
		LastOdometerTime string              `json:"lastOdometerTime"`
		Pace             []map[string]string `json:"pace"`
	}
	if err := json.Unmarshal(payload, &result); err != nil {
		t.Fatal(err)
	}
	if result.LastOdometerTime != fixture.ExpectedLastOdometerTime || len(result.Pace) != len(fixture.ExpectedPace) {
		t.Fatalf("末段耗时=%s，配速=%v", result.LastOdometerTime, result.Pace)
	}
	for i, pace := range result.Pace {
		if pace["t"] != fixture.ExpectedPace[i] {
			t.Fatalf("第 %d 公里配速=%s，期望 %s", i+1, pace["t"], fixture.ExpectedPace[i])
		}
	}
}

func TestPayloadMinuteSpeedWholeMinutesOnly(t *testing.T) {
	// 官方 m2202 只在整分钟边界记录瞬时速度，不足一分钟的末段不产生条目。
	field := trackTestField()
	field.MinDistanceKM = 0
	opts := trackTestOptions()
	opts.DurationSeconds = 122
	track, err := GenerateTrack(trackTestRoute(), opts, field)
	if err != nil {
		t.Fatal(err)
	}
	raw, _, err := track.Payload(&Account{Info: UserInfo{XH: "123", Name: "测试"}}, "id", time.Unix(0, 0))
	if err != nil {
		t.Fatal(err)
	}
	var payload struct {
		ActiveTime  string              `json:"activeTime"`
		MinuteSpeed []map[string]string `json:"minuteSpeed"`
		Coordinate  []coordinate        `json:"coordinate"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		t.Fatal(err)
	}
	activeSeconds := parseDuration(payload.ActiveTime)
	if len(payload.MinuteSpeed) != activeSeconds/60 {
		t.Fatalf("minute count = %d, want %d whole minutes only", len(payload.MinuteSpeed), activeSeconds/60)
	}
	// 每条应是该分钟边界当时最新的瞬时速度（km/h），而非分钟均值。
	for i, minute := range payload.MinuteSpeed {
		if minute["min"] != strconv.Itoa(i+1) {
			t.Fatalf("minute %d index = %s", i+1, minute["min"])
		}
		value, err := strconv.ParseFloat(minute["v"], 64)
		if err != nil || value < field.MinSpeedKMH-1 || value > field.MaxSpeedKMH+1 {
			t.Fatalf("minute %d speed %q outside limits", i+1, minute["v"])
		}
	}
}
