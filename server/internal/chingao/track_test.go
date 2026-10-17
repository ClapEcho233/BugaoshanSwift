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
		if i <= quarter {
			early += track[i].Speed
		}
		if i >= len(track)-quarter {
			late += track[i].Speed
		}
		if i > 1 {
			maxChange = math.Max(maxChange, math.Abs(track[i].Speed-track[i-1].Speed)*3.6)
		}
		total += track[i].Distance
	}
	if (early-late)/float64(quarter)*3.6 < 0.6 {
		t.Fatalf("fatigue not visible: early %.4f m/s, late %.4f m/s", early/float64(quarter), late/float64(quarter))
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
			if math.Abs(points[i].Accuracy-points[i-1].Accuracy) > 0.5 {
				t.Fatal("定位精度噪声不应每两秒独立跳变")
			}
		}
		// 检查输出坐标反算的速度，避免只放大配置值、最终轨迹却仍过于平滑。
		// 去掉疲劳趋势后测波动；两秒差分同时拦住退化成近匀速或独立白噪声。
		residualSquares, deltaSquares := 0.0, 0.0
		for i := 1; i < len(points); i++ {
			baseline := targetSpeed(opts.SpeedKMH, float64(i*trackInterval)/float64(opts.DurationSeconds), 0, field)
			residual := points[i].Speed*3.6 - baseline
			if math.Abs(residual) > speedNoiseLimitKMH+0.15 {
				t.Fatal("实际速度扰动超出噪声与坐标舍入误差上界")
			}
			residualSquares += residual * residual
			if i > 1 {
				delta := (points[i].Speed - points[i-1].Speed) * 3.6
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
		if err != nil || end.Unix() != int64(track.duration) {
			t.Fatal("结束时刻未跟随实际时长")
		}
		if seed == 0 {
			samples, err := SensorSamples(raw)
			if err != nil || len(decodeSensor(t, samples)) != track.duration*10 {
				t.Fatal("传感器采样必须跟随距离驱动的实际时长")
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
				if point.position() != track.points[i].position() || point.Time != begin.UnixMilli()+track.points[i].Time {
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

func TestPayloadConsistency(t *testing.T) {
	opts, field := trackTestOptions(), trackTestField()
	account := &Account{Info: UserInfo{XH: "2025141530001", Name: "张三"}}
	begin := time.Date(2026, 10, 15, 3, 47, 10, 432000000, time.UTC)
	generated, err := GenerateTrack(trackTestRoute(), opts, field)
	if err != nil {
		t.Fatal(err)
	}
	raw, end, err := generated.Payload(account, "sport-id", begin)
	if err != nil {
		t.Fatal(err)
	}
	var payload map[string]json.RawMessage
	if err := json.Unmarshal(raw, &payload); err != nil {
		t.Fatal(err)
	}
	required := []string{"xh", "sportId", "currentDate", "calorie", "odometer", "avgSpeed", "activeTime", "beganPoint", "endPoint", "isValid", "planRouteName", "modementMode", "routePolylineBh", "beginTime", "endTime", "routeId", "indoor", "phoneVersion", "alreadyPassPoint", "name", "stepCount", "isValidReason", "pace", "avgPace", "lastOdometerTime", "minuteSpeed", "maxSpeedPerHour", "minSpeedPerHour", "stepMinute", "alreadyPassPointResult", "needPassPointCount", "randomPointStr", "virtualGps", "coordinate"}
	if len(payload) != len(required) {
		t.Fatalf("payload has %d fields, want %d", len(payload), len(required))
	}
	for _, key := range required {
		if _, ok := payload[key]; !ok {
			t.Errorf("missing upstream field %s", key)
		}
	}
	var track []coordinate
	if err := json.Unmarshal(payload["coordinate"], &track); err != nil {
		t.Fatal(err)
	}
	if len(track) != opts.DurationSeconds/2+1 || string(payload["virtualGps"]) != strconv.Itoa(len(track)) {
		t.Fatalf("coordinate sample count = %d", len(track))
	}
	if track[0].Distance != 0 || track[0].Total != 0 || track[0].Speed != 0 {
		t.Fatal("initial GPS fix contains movement")
	}
	if !end.Equal(begin.Truncate(time.Second).Add(time.Duration(opts.DurationSeconds) * time.Second)) {
		t.Fatalf("end = %v", end)
	}
	total, maximum := 0.0, 0.0
	for i := 1; i < len(track); i++ {
		if track[i].Time-track[i-1].Time != 2000 {
			t.Fatalf("point %d timestamp interval is not two seconds", i)
		}
		actualDistance := distance(track[i-1].position(), track[i].position())
		if math.Abs(actualDistance-track[i].Distance) > 0.006 || math.Abs(track[i].Speed-track[i].Distance/2) > 1e-9 {
			t.Fatalf("point %d distance/speed disagree with coordinates: %+v", i, track[i])
		}
		total += track[i].Distance
		if math.Abs(total-track[i].Total) > 0.001 {
			t.Fatalf("point %d cumulative distance = %f, want %f", i, track[i].Total, total)
		}
		maximum = math.Max(maximum, track[i].Speed*3.6)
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
	if getString("activeTime") != "00:20:40" {
		t.Fatal("duration field mismatch")
	}
	if getString("beginTime") != "2026-10-15 11:47:10" || getString("currentDate") != getString("beginTime") || getString("endTime") != "2026-10-15 12:07:50" {
		t.Fatal("date fields do not use China time")
	}
	if track[0].Time != begin.Truncate(time.Second).UnixMilli() || track[len(track)-1].Time != end.UnixMilli() {
		t.Fatal("date fields and GPS timestamps disagree")
	}
	for key, value := range map[string]float64{"odometer": total / 1000, "avgSpeed": total / float64(opts.DurationSeconds) * 3.6, "maxSpeedPerHour": maximum, "minSpeedPerHour": 0} {
		if getString(key) != fmt.Sprintf("%.2f", value) {
			t.Errorf("%s = %s, want %.2f", key, getString(key), value)
		}
	}
	if getString("beganPoint") != fmt.Sprintf("%.6f|%.6f", track[0].Lat, track[0].Lon) || getString("endPoint") != fmt.Sprintf("%.6f|%.6f", track[len(track)-1].Lat, track[len(track)-1].Lon) {
		t.Fatal("start/end point strings disagree with GPS coordinates")
	}
	var steps int
	if err := json.Unmarshal(payload["stepCount"], &steps); err != nil {
		t.Fatal(err)
	}
	if getString("stepMinute") != fmt.Sprintf("%.2f", float64(steps)*60/float64(opts.DurationSeconds)) {
		t.Fatal("average cadence is inconsistent with the number of steps")
	}
	var minuteSpeed, pace []map[string]string
	if err := json.Unmarshal(payload["minuteSpeed"], &minuteSpeed); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(payload["pace"], &pace); err != nil {
		t.Fatal(err)
	}
	if len(minuteSpeed) != 21 || len(pace) != int(total/1000) {
		t.Fatalf("summary counts: minute=%d, pace=%d, distance=%.2f", len(minuteSpeed), len(pace), total)
	}
	distanceFromMinutes := 0.0
	for i, minute := range minuteSpeed {
		if minute["min"] != strconv.Itoa(i+1) {
			t.Fatal("minute indices are not consecutive")
		}
		seconds := math.Min(60, float64(opts.DurationSeconds-i*60))
		speed, err := strconv.ParseFloat(minute["v"], 64)
		if err != nil {
			t.Fatal(err)
		}
		distanceFromMinutes += speed / 3.6 * seconds
	}
	if math.Abs(distanceFromMinutes-total) > 1 {
		t.Fatalf("minute speeds integrate to %.2f metres, track travelled %.2f", distanceFromMinutes, total)
	}
	previousKMTime := 0
	for i, segmentPace := range pace {
		if segmentPace["km"] != strconv.Itoa(i+1) {
			t.Fatal("kilometre indices are not consecutive")
		}
		target := float64(i+1) * 1000
		for pointIndex := 1; pointIndex < len(track); pointIndex++ {
			if track[pointIndex].Total >= target {
				a, b := track[pointIndex-1], track[pointIndex]
				crossing := int(math.Round(float64(pointIndex-1)*2 + (target-a.Total)/(b.Total-a.Total)*2))
				seconds := crossing - previousKMTime
				if segmentPace["t"] != fmt.Sprintf("%02d'%02d''", seconds/60, seconds%60) {
					t.Fatalf("kilometre %d pace = %s", i+1, segmentPace["t"])
				}
				previousKMTime = crossing
				break
			}
		}
	}
	if getString("lastOdometerTime") != formatDuration(opts.DurationSeconds-previousKMTime) {
		t.Fatal("末段耗时应从最后一个整公里边界起算")
	}
}

func TestSummarizeTrackLastPartialKilometre(t *testing.T) {
	for _, test := range []struct {
		name   string
		totals []float64
		paces  []string
		tail   int
	}{
		{"不足一公里", []float64{0, 200, 450, 900}, nil, 6},
		{"终点恰好一公里", []float64{0, 250, 750, 1000}, []string{"00'06''"}, 0},
		{"整公里位于相邻采样中间", []float64{0, 200, 600, 1100, 1350}, []string{"00'06''"}, 2},
		{"共享边界舍入保证总时长闭合", []float64{0, 1250, 2500, 3750, 4000}, []string{"00'02''", "00'01''", "00'02''", "00'03''"}, 0},
		{"一次采样跨多个整公里", []float64{0, 2500, 3100}, []string{"00'01''", "00'01''", "00'02''"}, 0},
		{"整公里后停留也计入末段", []float64{0, 1000, 1000, 1500}, []string{"00'02''"}, 4},
	} {
		t.Run(test.name, func(t *testing.T) {
			points := make([]coordinate, len(test.totals))
			for i, total := range test.totals {
				points[i].Total = total
			}
			duration := (len(points) - 1) * trackInterval
			_, paces, tail := summarizeTrack(points, duration)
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
			if totalSeconds != duration {
				t.Fatalf("整公里与末段之和=%d，总时长=%d", totalSeconds, duration)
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

func TestPayloadIncludesShortFinalMinute(t *testing.T) {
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
		MinuteSpeed []map[string]string `json:"minuteSpeed"`
		Coordinate  []coordinate        `json:"coordinate"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		t.Fatal(err)
	}
	if len(payload.MinuteSpeed) != 3 {
		t.Fatalf("minute count = %d, want 3 including final two seconds", len(payload.MinuteSpeed))
	}
	last := payload.Coordinate[len(payload.Coordinate)-1]
	if payload.MinuteSpeed[2]["v"] != fmt.Sprintf("%.2f", last.Distance/2*3.6) {
		t.Fatal("last minute averaged over sixty seconds instead of two")
	}
}
