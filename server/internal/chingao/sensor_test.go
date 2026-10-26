package chingao

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"math/cmplx"
	"math/rand"
	"mime"
	"mime/multipart"
	"net/http"
	"sort"
	"strings"
	"testing"
	"time"
)

func decodeSensor(t *testing.T, raw []byte) []float64 {
	t.Helper()
	if bytes.ContainsAny(raw, " eE") {
		t.Fatalf("samples contain spaces or exponents: %.80s", raw)
	}
	var samples []float64
	if err := json.Unmarshal(raw, &samples); err != nil {
		t.Fatal(err)
	}
	for _, text := range strings.Split(strings.Trim(string(raw), "[]"), ",") {
		if _, decimals, _ := strings.Cut(text, "."); len(decimals) > 6 {
			t.Fatalf("sample %s has more than six decimals", text)
		}
	}
	return samples
}

func percentile(samples []float64, share float64) float64 {
	sorted := append([]float64(nil), samples...)
	sort.Float64s(sorted)
	return sorted[int(share*float64(len(sorted)-1))]
}

func TestSensorSamplesModelARunner(t *testing.T) {
	cadence := 170.0
	raw, steps := sensorSamples(1200, 3400, func(float64) float64 { return 10 }, rand.New(rand.NewSource(1)))
	samples := decodeSensor(t, raw)
	if len(samples) != 12000 {
		t.Fatalf("got %d samples, want 10 per second", len(samples))
	}
	if math.Abs(samples[0]-9.81) > 0.3 {
		t.Errorf("the run starts at %.3f, want gravity alone", samples[0])
	}
	if steps != 3400 {
		t.Errorf("took %d steps, want the payload's 3400", steps)
	}
	sum, squares := 0.0, 0.0
	for _, value := range samples {
		if value < 0 || value > 40 {
			t.Fatalf("magnitude %.3f is outside a phone's range", value)
		}
		sum += value
		squares += value * value
	}
	mean := sum / float64(len(samples))
	if spread := math.Sqrt(squares/float64(len(samples)) - mean*mean); mean < 9.8 || mean > 12 || spread < 5 || spread > 11 {
		t.Errorf("mean %.2f and deviation %.2f m/s² do not look like running", mean, spread)
	}
	// 着地约两倍重力，腾空阶段接近自由落体。
	if low, high := percentile(samples, 0.15), percentile(samples, 0.95); low > 4.9 || high < 17.6 {
		t.Errorf("15th percentile %.2f and 95th %.2f m/s², want flight and landings", low, high)
	}
	// 对十秒窗口的频谱取平均，主峰应为步频。
	best, bestPower := 0.0, 0.0
	for frequency := 0.5; frequency < 5; frequency += 0.1 {
		power := 0.0
		for start := 0; start+100 <= len(samples); start += 100 {
			mean := 0.0
			for _, value := range samples[start : start+100] {
				mean += value / 100
			}
			var sum complex128
			for i, value := range samples[start : start+100] {
				sum += complex(value-mean, 0) * cmplx.Exp(complex(0, -2*math.Pi*frequency*float64(i)/sensorRate))
			}
			power += cmplx.Abs(sum) * cmplx.Abs(sum)
		}
		if power > bestPower {
			best, bestPower = frequency, power
		}
	}
	if math.Abs(best-cadence/60) > 0.2 {
		t.Errorf("magnitude peaks at %.1f Hz, want the %.2f Hz step frequency", best, cadence/60)
	}
}

func TestSensorSamplesTakeTheSavedSteps(t *testing.T) {
	for seed := int64(0); seed < 20; seed++ {
		if _, steps := sensorSamples(1240, 3443, func(float64) float64 { return 10 }, rand.New(rand.NewSource(seed))); steps != 3443 {
			t.Fatalf("seed %d took %d steps, want the payload's 3443", seed, steps)
		}
	}
	for _, run := range []struct{ duration, steps int }{{2, 1}, {2, 10}, {7200, 36000}} {
		if _, steps := sensorSamples(run.duration, run.steps, func(float64) float64 { return 12 }, rand.New(rand.NewSource(1))); steps != run.steps {
			t.Errorf("%d seconds took %d steps, want %d", run.duration, steps, run.steps)
		}
	}
}

func TestContactAveragesOneG(t *testing.T) {
	// 匀速跑步每步的平均垂直支撑力应为一倍重力。
	for _, contact := range []struct{ share, impact float64 }{{0.75, 0.4}, {0.55, 1}, {0.85, 0}, {0.6, 0.65}} {
		peak := supportPeak(contact.share, contact.impact)
		const n = 100000
		sum := 0.0
		for i := range n {
			sum += contactForce((float64(i)+0.5)/n, peak, contact.impact)
		}
		if mean := contact.share * sum / n; math.Abs(mean-1) > 1e-6 {
			t.Errorf("contact %.2f with impact %.2f averages %.6f g over its step", contact.share, contact.impact, mean)
		}
	}
}

func TestSensorSamplesReadSavedPayload(t *testing.T) {
	opts, field := trackTestOptions(), trackTestField()
	account := &Account{Info: UserInfo{XH: "2025141530001", Name: "张三"}}
	track, err := GenerateTrack(trackTestRoute(), opts, field)
	if err != nil {
		t.Fatal(err)
	}
	payload, _, err := track.Payload(account, "sport-id", time.Unix(1791987078, 0))
	if err != nil {
		t.Fatal(err)
	}
	raw, err := SensorSamples(payload)
	if err != nil {
		t.Fatal(err)
	}
	var summary struct {
		ActiveTime string `json:"activeTime"`
	}
	if err := json.Unmarshal(payload, &summary); err != nil {
		t.Fatal(err)
	}
	var hours, minutes, seconds int
	if _, err := fmt.Sscanf(summary.ActiveTime, "%d:%d:%d", &hours, &minutes, &seconds); err != nil {
		t.Fatal(err)
	}
	activeSeconds := hours*3600 + minutes*60 + seconds
	// 传感器覆盖首定位到按停的墙上时长（官方口径），略多于名义运动时长。
	if samples := decodeSensor(t, raw); len(samples) != activeSeconds*sensorRate || activeSeconds < opts.DurationSeconds {
		t.Errorf("got %d samples for %d seconds (nominal %d)", len(samples), activeSeconds, opts.DurationSeconds)
	}
	// 各分钟的冲击随速度变化；缺失分钟速度时使用平均速度。
	raw, err = SensorSamples(json.RawMessage(`{"activeTime":"00:03:00","stepCount":510,"avgSpeed":"16.00","minuteSpeed":[{"min":"1","v":"8.00"}]}`))
	if err != nil {
		t.Fatal(err)
	}
	samples := decodeSensor(t, raw)
	if slow, fast := percentile(samples[:600], 0.95), percentile(samples[1200:], 0.95); fast < slow+1.5 {
		t.Errorf("95th percentile %.2f at 8 km/h and %.2f at 16 km/h", slow, fast)
	}
	for _, invalid := range []string{
		`{"stepCount":3300,"avgSpeed":"9.00"}`,
		`{"activeTime":"0:20:00","stepCount":3300,"avgSpeed":"9.00"}`,
		`{"activeTime":"00:20:60","stepCount":3300,"avgSpeed":"9.00"}`,
		`{"activeTime":"00:00:01","stepCount":3300,"avgSpeed":"9.00"}`,
		`{"activeTime":"02:00:02","stepCount":3300,"avgSpeed":"9.00"}`,
		`{"activeTime":"00:20:00","stepCount":0,"avgSpeed":"9.00"}`,
		`{"activeTime":"00:20:00","stepCount":-1,"avgSpeed":"9.00"}`,
		`{"activeTime":"00:20:00","stepCount":3300.5,"avgSpeed":"9.00"}`,
		`{"activeTime":"00:20:00","stepCount":"3300","avgSpeed":"9.00"}`,
		`{"activeTime":"00:20:00","stepCount":6001,"avgSpeed":"9.00"}`,
		`{"activeTime":"00:20:00","avgSpeed":"9.00"}`,
		`{"activeTime":"00:20:00","stepCount":3300}`,
		`{"activeTime":"00:20:00","stepCount":3300,"avgSpeed":"41"}`,
		`{"activeTime":"00:20:00","stepCount":3300,"avgSpeed":"9.00","minuteSpeed":[{"v":"-1"}]}`,
		`[]`,
	} {
		if _, err := SensorSamples(json.RawMessage(invalid)); err == nil {
			t.Errorf("accepted %s", invalid)
		}
	}
}

func TestSensorSpeedCurveHasNoMinuteBoundaryJump(t *testing.T) {
	curve := sensorSpeedCurve(130, 9, []float64{12, 10, 8})
	for _, point := range []struct{ seconds, speed float64 }{{0, 12}, {30, 12}, {60, 11}, {90, 10}, {125, 8}, {130, 8}} {
		if math.Abs(curve(point.seconds)-point.speed) > 1e-9 {
			t.Fatalf("时刻 %.3f 的速度=%.4f，期望 %.4f", point.seconds, curve(point.seconds), point.speed)
		}
	}
	for _, boundary := range []float64{60, 120} {
		if math.Abs(curve(boundary+0.001)-curve(boundary-0.001)) > 0.001 {
			t.Fatal("不能在分钟交界突然切换传感器速度模型")
		}
	}
	if fallback := sensorSpeedCurve(180, 16, []float64{8}); fallback(150) != 16 {
		t.Fatal("缺失分钟仍应使用平均速度")
	}
}

func TestUploadSensor(t *testing.T) {
	now := time.UnixMilli(1791987078000)
	const sportID = "b6485595-bc65-42ef-96b4-773ecfddf335"
	samples := []byte(`[9.85471,9.852068,9.851337]`)
	signed := func(t *testing.T, request *http.Request, business string) {
		t.Helper()
		path := strings.TrimPrefix(request.URL.Path, "/cgapp-server")
		want, timestamp, clientHeader, err := signedHeaders(testSecret, path, business, now.UnixMilli())
		if err != nil {
			t.Fatal(err)
		}
		if request.Header.Get("Sign") != want || request.Header.Get("Timestamp") != timestamp || request.Header.Get("cgAuthorization") != "p0.p1.p2" || request.Header.Get("Client") != clientHeader || request.Header.Get("app-key") != appKey {
			t.Errorf("invalid signed headers for %s", path)
		}
	}
	checkZip := func(t *testing.T, request *http.Request) {
		t.Helper()
		mediaType, params, err := mime.ParseMediaType(request.Header.Get("Content-Type"))
		if err != nil || mediaType != "multipart/form-data" {
			t.Fatalf("content type %q", request.Header.Get("Content-Type"))
		}
		// 官方 Android：sportId/sensorZipFile 走 query，正文只有一个文件部件（octet-stream）。
		file := sportID + ".txt"
		if request.URL.Query().Get("sensorZipFile") != file || request.URL.Query().Get("sportId") != sportID {
			t.Errorf("query %v", request.URL.Query())
		}
		reader := multipart.NewReader(request.Body, params["boundary"])
		part, err := reader.NextPart()
		if err != nil {
			t.Fatal(err)
		}
		body, _ := io.ReadAll(part)
		if part.FormName() != file || part.FileName() != file || part.Header.Get("Content-Type") != "application/octet-stream" {
			t.Errorf("part %q %q %q", part.FormName(), part.FileName(), part.Header.Get("Content-Type"))
		}
		compressed, err := base64.StdEncoding.DecodeString(string(body))
		if err != nil {
			t.Fatal(err)
		}
		unzipper, err := gzip.NewReader(bytes.NewReader(compressed))
		if err != nil {
			t.Fatal(err)
		}
		if plain, _ := io.ReadAll(unzipper); !bytes.Equal(plain, samples) {
			t.Errorf("file holds %s", plain)
		}
		part.Close()
		if _, err = reader.NextPart(); err != io.EOF {
			t.Error("multipart 含额外部件")
		}
		signed(t, request, querySignValues(queryString(request.URL.Query())))
	}
	checkForm := func(t *testing.T, request *http.Request) {
		t.Helper()
		if err := request.ParseForm(); err != nil {
			t.Fatal(err)
		}
		if request.PostForm.Get("sportId") != sportID || !bytes.Equal(decryptTestECB(t, request.PostForm.Get("sensorFile"), []byte(testSecret[:16])), samples) {
			t.Error("sensorFile form did not match")
		}
		signed(t, request, sortedValues(request.PostForm, true))
	}
	for _, testCase := range []struct {
		name, want string
		zipCode    int
		formCode   int
		calls      int
	}{
		{"gzip file", "zip", 200, 0, 1},
		{"form fallback", "form", 500, 200, 2},
		{"both rejected", "", 500, 500, 2},
		{"session expired", "", 2001, 200, 1},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			calls := 0
			server := newFixtureServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				calls++
				code := testCase.formCode
				switch request.URL.Path {
				case "/cgapp-server/api/l/v7/upload/sensorZipFile":
					checkZip(t, request)
					code = testCase.zipCode
				case "/cgapp-server/api/l/v7/upload/sensorFile":
					checkForm(t, request)
				default:
					t.Errorf("unexpected request %s", request.URL)
				}
				fmt.Fprintf(writer, `{"code":%d,"data":"-1","message":"OK"}`, code)
			}))
			client := NewClientWithHTTP(server.URL+"/cgapp-server/", server.URL+"/cgapp/", server.Client())
			client.now = func() time.Time { return now }
			method, err := client.UploadSensor(context.Background(), fixtureAccount(now), sportID, samples)
			if method != testCase.want || (err == nil) != (testCase.want != "") || calls != testCase.calls {
				t.Errorf("upload = %q, %v after %d calls", method, err, calls)
			}
		})
	}
	client := NewClientWithHTTP(SCUBaseURL, OfficialBaseURL, &http.Client{Transport: handlerTransport{http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		t.Error("an invalid upload reached the server")
	})}})
	client.now = func() time.Time { return now }
	for _, id := range []string{"", `run"; filename="x`, "run\r\nX: y", strings.Repeat("a", 129)} {
		if _, err := client.UploadSensor(context.Background(), fixtureAccount(now), id, samples); err == nil {
			t.Errorf("accepted sport ID %q", id)
		}
	}
	if _, err := client.UploadSensor(context.Background(), fixtureAccount(now), sportID, []byte("[9.85,")); err == nil {
		t.Error("accepted malformed samples")
	}
}
