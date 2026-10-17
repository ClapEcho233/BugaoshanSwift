package chingao

import (
	"bytes"
	cryptorand "crypto/rand"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"math/rand"
	"sort"
	"strconv"
)

// 沿用用户提供的 Android 逆向说明与 ZIP 的 10Hz 合模值约定。
// 下面的合成步态模型不使用 Python 示例中按 iOS 抓包拟合的近恒定波形。
const sensorRate = 10

// SensorSamples 按载荷时长、速度和步数生成 10Hz、最多六位小数的加速度数组。
func SensorSamples(payload json.RawMessage) ([]byte, error) {
	var run struct {
		ActiveTime  string `json:"activeTime"`
		StepCount   int    `json:"stepCount"`
		AvgSpeed    string `json:"avgSpeed"`
		MinuteSpeed []struct {
			V string `json:"v"`
		} `json:"minuteSpeed"`
	}
	if err := json.Unmarshal(payload, &run); err != nil {
		return nil, errors.New("运动记录格式错误")
	}
	var hours, minutes, seconds int
	_, err := fmt.Sscanf(run.ActiveTime, "%d:%d:%d", &hours, &minutes, &seconds)
	duration := hours*3600 + minutes*60 + seconds
	if err != nil || formatDuration(duration) != run.ActiveTime || duration < trackInterval || duration > 7200 {
		return nil, errors.New("运动记录缺少有效的运动时长")
	}
	if run.StepCount <= 0 || run.StepCount > duration*300/60 {
		return nil, errors.New("运动记录缺少有效的步数")
	}
	speed := func(text string) (float64, error) {
		value, err := strconv.ParseFloat(text, 64)
		if err != nil || !finite(value) || value < 0 || value > 40 {
			return 0, errors.New("运动记录缺少有效的速度")
		}
		return value, nil
	}
	average, err := speed(run.AvgSpeed)
	if err != nil {
		return nil, err
	}
	perMinute := make([]float64, len(run.MinuteSpeed))
	for i, minute := range run.MinuteSpeed {
		if perMinute[i], err = speed(minute.V); err != nil {
			return nil, err
		}
	}
	at := sensorSpeedCurve(duration, average, perMinute)
	var seed [8]byte
	if _, err := cryptorand.Read(seed[:]); err != nil {
		return nil, fmt.Errorf("生成传感器随机数失败: %w", err)
	}
	samples, _ := sensorSamples(duration, run.StepCount, at, rand.New(rand.NewSource(int64(binary.LittleEndian.Uint64(seed[:])))))
	return samples, nil
}

// 分钟均速放在该分钟的中心插值，避免跨分钟时加速度模型突然切换。
// 最后不足一分钟按实际长度定位；缺失分钟使用载荷平均速度。
func sensorSpeedCurve(duration int, average float64, perMinute []float64) func(float64) float64 {
	count := (duration + 59) / 60
	centers, values := make([]float64, count), make([]float64, count)
	for i := range count {
		centers[i] = float64(i*60) + float64(min(60, duration-i*60))/2
		values[i] = average
		if i < len(perMinute) {
			values[i] = perMinute[i]
		}
	}
	return func(seconds float64) float64 {
		i := sort.SearchFloat64s(centers, seconds)
		if i == 0 {
			return values[0]
		}
		if i >= count {
			return values[count-1]
		}
		fraction := (seconds - centers[i-1]) / (centers[i] - centers[i-1])
		return values[i-1] + (values[i]-values[i-1])*fraction
	}
}

// landingArea 为着地冲击在接触阶段的积分。
var landingArea = 0.02 * math.Sqrt(math.Pi) * (math.Erf((1-0.08)/0.04) + math.Erf(0.08/0.04))

// contactForce 以重力加速度为单位，用半正弦支撑力叠加着地冲击。
func contactForce(x, peak, impact float64) float64 {
	return peak*math.Sin(math.Pi*x) + impact*math.Exp(-math.Pow((x-0.08)/0.04, 2))
}

// supportPeak 使一个完整步周期的平均支撑力为一倍重力。
func supportPeak(contact, impact float64) float64 {
	return math.Pi / 2 * (1/contact - impact*landingArea)
}

// 静止模拟器样本不能代表跑步。此处模拟支撑、腾空、摆臂和噪声，
// 总步数严格跟随已保存载荷，步频随过程衰减。
func sensorSamples(duration, steps int, speed func(seconds float64) float64, random *rand.Rand) ([]byte, int) {
	gravity := 9.80665 * (1 + random.NormFloat64()*0.004) // 模拟设备校准误差
	carry := 0.1 + random.Float64()*0.2                   // 设备摆动幅度
	asymmetry := 0.02 + random.Float64()*0.04             // 左右步态差异
	swing := [3]float64{random.Float64() * 2 * math.Pi, random.Float64() * 2 * math.Pi, random.Float64() * 2 * math.Pi}
	// 缩放每步时长，使所有步数恰好覆盖运动全程。
	lengths := make([]float64, steps)
	total := 0.0
	stepNoise := correlatedNoise{retention: 0.97, diffusion: 0.003, limit: 0.025}
	referenceSpeed := math.Max(0.1, speed(0))
	for i := range lengths {
		progress := float64(i) / float64(steps)
		speedFactor := math.Pow(math.Max(0.1, speed(float64(duration)*progress))/referenceSpeed, 0.25)
		lengths[i] = 1 / ((1 - 0.04*progress) * speedFactor * (1 + stepNoise.next(random) + random.NormFloat64()*0.008))
		total += lengths[i]
	}
	scale := float64(duration) / total
	type step struct {
		start, length, contact, peak, impact, side float64
		index                                      int
	}
	next := func(index int, start float64) step {
		v := speed(start)
		// 速度越快，触地时间越短，着地冲击越强。
		contact := math.Max(0.55, math.Min(0.85, 0.95-0.02*v)) * (1 + random.NormFloat64()*0.03)
		side := 1.0
		if index%2 == 1 {
			side = -1
		}
		impact := math.Max(0, math.Min(1, 0.3+0.05*(v-8))*(1+random.NormFloat64()*0.15))
		peak := supportPeak(contact, impact) * (1 + side*asymmetry + random.NormFloat64()*0.06)
		return step{start, lengths[index] * scale, contact, peak, impact, side, index}
	}
	current := next(0, 0)
	count := duration * sensorRate
	var out bytes.Buffer
	out.Grow(count*10 + 2)
	out.WriteByte('[')
	for i := range count {
		t := float64(i) / sensorRate
		for t >= current.start+current.length && current.index+1 < steps {
			current = next(current.index+1, current.start+current.length)
		}
		u := (t - current.start) / current.length
		var vertical, forward, lateral float64
		if u < current.contact {
			x := u / current.contact
			vertical = contactForce(x, current.peak, current.impact)
			forward = -0.35 * math.Sin(2*math.Pi*x)
			lateral = 0.12 * current.side * math.Sin(math.Pi*x)
		}
		stride := math.Pi * (float64(current.index) + u)
		vertical += carry * 0.3 * math.Sin(stride+swing[0])
		forward += carry * math.Sin(stride+swing[1])
		lateral += carry * 0.5 * math.Sin(stride+swing[2])
		// 起步两秒内从静止平滑过渡。
		if t < 2 {
			w := t / 2
			vertical, forward, lateral = 1-w+w*vertical, w*forward, w*lateral
		}
		vertical += random.NormFloat64() * 0.004
		forward += random.NormFloat64() * 0.004
		lateral += random.NormFloat64() * 0.004
		if i > 0 {
			out.WriteByte(',')
		}
		magnitude := gravity * math.Sqrt(vertical*vertical+forward*forward+lateral*lateral)
		out.WriteString(strconv.FormatFloat(round(magnitude, 6), 'f', -1, 64))
	}
	out.WriteByte(']')
	return out.Bytes(), current.index + 1
}
