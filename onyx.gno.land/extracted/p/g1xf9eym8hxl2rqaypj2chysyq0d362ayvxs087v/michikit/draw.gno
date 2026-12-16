package michikit

// Seats is how many projects each judge receives.
const Seats = 9

// Draw spreads projects among judges without storing a list per judge.
//
// Judge number j receives, for each of the nine offsets o, the project at
// position (a*(j+o) + b) mod n. Because a has no common factor with n and the
// offsets are all different, every judge gets nine different projects, every
// project appears the same number of times (give or take one) and each time
// next to different rivals.
type Draw struct {
	N    int
	A, B int
	Offs [Seats]int
}

// NewDraw makes a draw of n projects, at least Seats, from a random source.
func NewDraw(n int, next func() uint64) Draw {
	below := func(n int) int { return int(next() % uint64(n)) }
	d := Draw{N: n, B: below(n)}
	for {
		d.A = 1 + below(n)
		if gcd(d.A, n) == 1 {
			break
		}
	}
	for i := 0; i < Seats; i++ {
	again:
		o := below(n)
		for k := 0; k < i; k++ {
			if d.Offs[k] == o {
				goto again
			}
		}
		d.Offs[i] = o
	}
	return d
}

// Positions returns the nine positions assigned to a judge.
func (d Draw) Positions(seat int) []int {
	out := make([]int, Seats)
	for i, o := range d.Offs {
		out[i] = (d.A*((seat+o)%d.N) + d.B) % d.N
	}
	return out
}

func gcd(a, b int) int {
	for b != 0 {
		a, b = b, a%b
	}
	return a
}

// Mix is the splitmix64 finalizer.
func Mix(z uint64) uint64 {
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb
	return z ^ (z >> 31)
}
