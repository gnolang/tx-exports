package cosmos

// isqrt returns floor(sqrt(n)) using Newton's method on integers.
func isqrt(n uint64) int64 {
	if n < 2 {
		return int64(n)
	}
	// Start above the root: 2^(ceil(bits/2)).
	x := uint64(1)
	for t := n; t > 0; t >>= 2 {
		x <<= 1
	}
	for {
		y := (x + n/x) / 2
		if y >= x {
			return int64(x)
		}
		x = y
	}
}

// sinTable[d] = sin(d degrees) * 10000, for d = 0..90.
var sinTable = [91]int64{
	0, 175, 349, 523, 698, 872, 1045, 1219, 1392, 1564,
	1736, 1908, 2079, 2250, 2419, 2588, 2756, 2924, 3090, 3256,
	3420, 3584, 3746, 3907, 4067, 4226, 4384, 4540, 4695, 4848,
	5000, 5150, 5299, 5446, 5592, 5736, 5878, 6018, 6157, 6293,
	6428, 6561, 6691, 6820, 6947, 7071, 7193, 7314, 7431, 7547,
	7660, 7771, 7880, 7986, 8090, 8192, 8290, 8387, 8480, 8572,
	8660, 8746, 8829, 8910, 8988, 9063, 9135, 9205, 9272, 9336,
	9397, 9455, 9511, 9563, 9613, 9659, 9703, 9744, 9781, 9816,
	9848, 9877, 9903, 9925, 9945, 9962, 9976, 9986, 9994, 9998,
	10000,
}

// Sin returns sin(deg) * 10000 for any whole number of degrees.
func Sin(deg int64) int64 {
	d := deg % 360
	if d < 0 {
		d += 360
	}
	switch {
	case d <= 90:
		return sinTable[d]
	case d <= 180:
		return sinTable[180-d]
	case d <= 270:
		return -sinTable[d-180]
	default:
		return -sinTable[360-d]
	}
}

// Cos returns cos(deg) * 10000.
func Cos(deg int64) int64 { return Sin(deg + 90) }

// Isqrt returns floor(sqrt(n)) for renderers and other packages.
func Isqrt(n uint64) int64 { return isqrt(n) }
