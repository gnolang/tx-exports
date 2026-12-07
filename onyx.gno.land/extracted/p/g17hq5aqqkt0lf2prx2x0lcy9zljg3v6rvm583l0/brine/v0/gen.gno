package brine

import "chain"

// Gen produces random values of one kind and knows how to make a failing
// value simpler. Values are passed around as `any`; use the typed helpers
// (Arg*) inside properties to read them back.
type Gen struct {
	Name string
	// Make builds a value. size grows from 0 to Config.MaxSize over a run,
	// so early cases are small and later ones are bigger.
	Make func(r *Rand, size int) any
	// Shrink returns strictly simpler candidates for v, simplest first.
	// May be nil (value cannot shrink).
	Shrink func(v any) []any
}

// Int generates ints in [lo, hi]. Shrinks toward 0 (or the bound nearest 0).
func Int(lo, hi int) Gen {
	if hi < lo {
		lo, hi = hi, lo
	}
	target := 0
	if target < lo {
		target = lo
	}
	if target > hi {
		target = hi
	}
	return Gen{
		Name: "int",
		Make: func(r *Rand, size int) any {
			// Magnitude grows with size (about 2^size), so early cases are
			// small; one case in ten is uniform over the whole range.
			l, h := lo, hi
			if size < 62 {
				if w := target - 1<<uint(size); w > l {
					l = w
				}
				if w := target + 1<<uint(size); w < h {
					h = w
				}
			}
			// Hit the edges often: they hide most bugs.
			switch r.Intn(10) {
			case 0:
				return lo
			case 1:
				return hi
			case 2:
				return r.Range(lo, hi)
			}
			return r.Range(l, h)
		},
		// Candidates, simplest first: the target, then x moved toward it by
		// half the distance, a quarter, ... one. Because the shrinker restarts
		// after every success this is a binary search for the boundary.
		Shrink: func(v any) []any {
			x := v.(int)
			var out []any
			if x == target {
				return out
			}
			out = append(out, target)
			for d := (x - target) / 2; d != 0; d /= 2 {
				out = append(out, x-d)
			}
			return out
		},
	}
}

// Uint64 generates full-range uint64 values, with the edges (0, 1, 2^63-1,
// 2^63, max) hit often. Shrinks toward 0 by binary search. Values are uint64.
func Uint64() Gen {
	return Gen{
		Name: "uint64",
		Make: func(r *Rand, size int) any {
			switch r.Intn(10) {
			case 0:
				return uint64(0)
			case 1:
				return uint64(1)
			case 2:
				return ^uint64(0)
			case 3:
				return uint64(1) << 63
			case 4:
				return uint64(1)<<63 - 1
			}
			if r.Intn(10) == 0 || size >= 64 {
				return r.Next()
			}
			return r.Next() >> uint(64-size) // about `size` bits
		},
		Shrink: func(v any) []any {
			x := v.(uint64)
			var out []any
			if x == 0 {
				return out
			}
			out = append(out, uint64(0))
			for d := x / 2; d != 0; d /= 2 {
				out = append(out, x-d)
			}
			return out
		},
	}
}

// Amount generates token amounts (for example ugnot) in [0, max].
func Amount(max int) Gen {
	g := Int(0, max)
	g.Name = "amount"
	return g
}

// Coin generates chain.Coin values of one denom with an amount in [0, max].
// Shrinks the amount toward 0.
func Coin(denom string, max int) Gen {
	return Map(Amount(max), func(v any) any { return chain.NewCoin(denom, int64(v.(int))) },
		func(v any) any { return int(v.(chain.Coin).Amount) })
}

// Ugnot generates ugnot coins (1 GNOT = 1,000,000 ugnot) in [0, max].
func Ugnot(max int) Gen { return Coin("ugnot", max) }

// Map transforms the values of g with f. To shrink, Map needs inv, the inverse
// of f (it turns a value back into what g made, so g can simplify it). With
// inv == nil the mapped values do not shrink.
func Map(g Gen, f func(any) any, inv func(any) any) Gen {
	m := Gen{
		Name: g.Name,
		Make: func(r *Rand, size int) any { return f(g.Make(r, size)) },
	}
	if inv != nil && g.Shrink != nil {
		m.Shrink = func(v any) []any {
			var out []any
			for _, c := range g.Shrink(inv(v)) {
				out = append(out, f(c))
			}
			return out
		}
	}
	return m
}

// Filter keeps only values of g for which keep returns true (it redraws up to
// 100 times, then panics: loosen the predicate). Shrink candidates that fail
// keep are dropped.
func Filter(g Gen, keep func(any) bool) Gen {
	return Gen{
		Name: g.Name,
		Make: func(r *Rand, size int) any {
			for i := 0; i < 100; i++ {
				if v := g.Make(r, size); keep(v) {
					return v
				}
			}
			panic("brine.Filter: predicate rejected 100 values in a row")
		},
		Shrink: func(v any) []any {
			if g.Shrink == nil {
				return nil
			}
			var out []any
			for _, c := range g.Shrink(v) {
				if keep(c) {
					out = append(out, c)
				}
			}
			return out
		},
	}
}

// Bool generates true/false and shrinks to false.
func Bool() Gen {
	return Gen{
		Name: "bool",
		Make: func(r *Rand, size int) any { return r.Intn(2) == 1 },
		Shrink: func(v any) []any {
			if v.(bool) {
				return []any{false}
			}
			return nil
		},
	}
}

// OneOf picks from fixed choices. Shrinks toward the first choice.
func OneOf(choices ...any) Gen {
	return Gen{
		Name: "oneof",
		Make: func(r *Rand, size int) any { return choices[r.Intn(len(choices))] },
		Shrink: func(v any) []any {
			for i, c := range choices {
				if c == v {
					if i == 0 {
						return nil
					}
					return []any{choices[0]}
				}
			}
			return nil
		},
	}
}

const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789 -_"

// String generates strings up to maxLen bytes long. Shrinks by dropping
// characters, then by replacing them with 'a'.
func String(maxLen int) Gen {
	return Gen{
		Name: "string",
		Make: func(r *Rand, size int) any {
			n := r.Intn(imin(size, maxLen) + 1)
			b := make([]byte, n)
			for i := range b {
				b[i] = alphabet[r.Intn(len(alphabet))]
			}
			return string(b)
		},
		Shrink: func(v any) []any {
			s := v.(string)
			var out []any
			if s == "" {
				return out
			}
			out = append(out, "")
			if len(s) > 1 {
				out = append(out, s[:len(s)/2], s[len(s)/2:])
			}
			if len(s) > 1 { // for len 1 the drop is "" again
				for i := 0; i < len(s); i++ {
					out = append(out, s[:i]+s[i+1:])
				}
			}
			for i := 0; i < len(s); i++ {
				if s[i] != 'a' {
					out = append(out, s[:i]+"a"+s[i+1:])
				}
			}
			return out
		},
	}
}

// addrPool is how many distinct addresses Address can produce. A small pool
// makes collisions (same account twice) likely, which is where bugs live.
const addrPool = 5

// AddressN returns the i-th test address (stable across runs and chains).
func AddressN(i int) address {
	return chain.PackageAddress("brine.test/addr" + itoa(i))
}

// Address generates one of a small pool of valid addresses. Shrinks to the
// lowest-indexed pool address.
func Address() Gen {
	return Gen{
		Name: "address",
		Make: func(r *Rand, size int) any { return AddressN(r.Intn(addrPool)) },
		Shrink: func(v any) []any {
			a := v.(address)
			if a == AddressN(0) {
				return nil
			}
			return []any{AddressN(0)}
		},
	}
}

// SliceOf generates slices ([]any) of up to maxLen elements from elem.
// Shrinks by cutting the slice, then by shrinking single elements.
func SliceOf(elem Gen, maxLen int) Gen {
	return Gen{
		Name: "[]" + elem.Name,
		Make: func(r *Rand, size int) any {
			n := r.Intn(imin(size, maxLen) + 1)
			out := make([]any, n)
			for i := range out {
				out[i] = elem.Make(r, size)
			}
			return out
		},
		Shrink: func(v any) []any {
			xs := v.([]any)
			var out []any
			if len(xs) == 0 {
				return out
			}
			out = append(out, []any{})
			// remove chunks, biggest first (half, quarter, ... one element)
			for n := len(xs) / 2; n >= 1; n /= 2 {
				for at := 0; at+n <= len(xs); at += n {
					c := append(clone(xs[:at]), xs[at+n:]...)
					if len(c) > 0 {
						out = append(out, c)
					}
				}
			}
			if elem.Shrink != nil {
				for i := range xs {
					for _, s := range elem.Shrink(xs[i]) {
						c := clone(xs)
						c[i] = s
						out = append(out, c)
					}
				}
			}
			return out
		},
	}
}

// Zip combines gens into one that yields a []any tuple (a "struct" of
// values). Each component shrinks independently.
func Zip(gens ...Gen) Gen {
	return Gen{
		Name: "tuple",
		Make: func(r *Rand, size int) any {
			out := make([]any, len(gens))
			for i, g := range gens {
				out[i] = g.Make(r, size)
			}
			return out
		},
		// Candidates are interleaved across components so none starves.
		Shrink: func(v any) []any {
			xs := v.([]any)
			lists := make([][]any, len(gens))
			longest := 0
			for i, g := range gens {
				if g.Shrink != nil {
					lists[i] = g.Shrink(xs[i])
				}
				longest = imax(longest, len(lists[i]))
			}
			var out []any
			for k := 0; k < longest; k++ {
				for i, l := range lists {
					if k < len(l) {
						c := clone(xs)
						c[i] = l[k]
						out = append(out, c)
					}
				}
			}
			return out
		},
	}
}

func clone(xs []any) []any {
	c := make([]any, len(xs))
	copy(c, xs)
	return c
}

func imin(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func imax(a, b int) int {
	if a > b {
		return a
	}
	return b
}
