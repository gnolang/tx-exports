package faraid

import "strconv"

// Frac is a non-negative fraction N/D kept in lowest terms.
type Frac struct {
	N, D int64
}

func F(n, d int64) Frac {
	if d == 0 {
		panic("faraid: zero denominator")
	}
	return Frac{n, d}.norm()
}

func gcd(a, b int64) int64 {
	if a < 0 {
		a = -a
	}
	if b < 0 {
		b = -b
	}
	for b != 0 {
		a, b = b, a%b
	}
	if a == 0 {
		return 1
	}
	return a
}

func (f Frac) norm() Frac {
	if f.N == 0 {
		return Frac{0, 1}
	}
	g := gcd(f.N, f.D)
	return Frac{f.N / g, f.D / g}
}

func (f Frac) Add(o Frac) Frac { return Frac{f.N*o.D + o.N*f.D, f.D * o.D}.norm() }
func (f Frac) Sub(o Frac) Frac { return Frac{f.N*o.D - o.N*f.D, f.D * o.D}.norm() }
func (f Frac) Mul(o Frac) Frac { return Frac{f.N * o.N, f.D * o.D}.norm() }
func (f Frac) Div(o Frac) Frac {
	if o.N == 0 {
		panic("faraid: divide by zero")
	}
	return Frac{f.N * o.D, f.D * o.N}.norm()
}
func (f Frac) MulInt(k int64) Frac { return Frac{f.N * k, f.D}.norm() }
func (f Frac) DivInt(k int64) Frac { return Frac{f.N, f.D * k}.norm() }
func (f Frac) Cmp(o Frac) int {
	l, r := f.N*o.D, o.N*f.D
	if l < r {
		return -1
	}
	if l > r {
		return 1
	}
	return 0
}
func (f Frac) IsZero() bool { return f.N == 0 }

func (f Frac) String() string {
	if f.N == 0 {
		return "0"
	}
	if f.D == 1 {
		return strconv.FormatInt(f.N, 10)
	}
	return strconv.FormatInt(f.N, 10) + "/" + strconv.FormatInt(f.D, 10)
}

// Of applies the fraction to an integer amount, rounding down.
func (f Frac) Of(amount int64) int64 {
	// amount * N / D without overflowing for realistic estates
	q := amount / f.D
	r := amount % f.D
	return q*f.N + r*f.N/f.D
}
