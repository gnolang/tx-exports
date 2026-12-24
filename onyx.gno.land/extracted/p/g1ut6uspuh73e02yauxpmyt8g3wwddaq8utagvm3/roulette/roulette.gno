// Package roulette is the rules of European roulette, with a single zero: where chips can
// lie, what each place pays, and the most a layout of chips can win. It holds no coins,
// reads no chain state and has no source of randomness.
//
// # Places
//
// There are 157 places for a chip, numbered so that each exists once:
//
//	  0..36   one number                                       35 to 1
//	 37..60   split of n and n+1, for i = place-37:
//	          n = 3*(i/2) + 1 + i%2                            17 to 1
//	 61..93   split of n and n+3, n = place-60                 17 to 1
//	 94..96   split of 0 and 1, 2 or 3                         17 to 1
//	 97..108  street of three from 3*(place-97) + 1            11 to 1
//	109, 110  0-1-2 and 0-2-3                                  11 to 1
//	111..132  corner n, n+1, n+3, n+4, n as for 37..60          8 to 1
//	133       0-1-2-3                                           8 to 1
//	134..144  six numbers from 3*(place-134) + 1                5 to 1
//	145..147  dozen 1-12, 13-24, 25-36                          2 to 1
//	148..150  column of 1, of 2, of 3                           2 to 1
//	151..156  red, black, even, odd, 1-18, 19-36                1 to 1
//
// A place on k numbers pays 36/k times its chips, the chips included, and k always divides
// 36. So nothing is ever rounded, and the house keeps 1/37 of every bet, 2.70%. Zero is not
// even, not low and not red: it wins only for places that name it.
//
// # Layouts
//
// All chips of one spin are written as "place:chips,place:chips", with the places in rising
// order and no needless zeros. So every layout has exactly one spelling, see [Parse].
package roulette

import "strconv"

const (
	// Pockets is how many numbers the wheel has: 0 to 36.
	Pockets = 37
	// Places is how many places a chip can lie on.
	Places = 157

	// MaxEntries bounds the places of one layout and MaxLen its text.
	MaxEntries = 40
	MaxLen     = 512

	// MaxChips bounds one layout, so that no sum can overflow.
	MaxChips = int64(1_000_000_000_000)
)

// reds has a bit for every red number.
const reds = uint64(1<<1 | 1<<3 | 1<<5 | 1<<7 | 1<<9 | 1<<12 | 1<<14 | 1<<16 | 1<<18 |
	1<<19 | 1<<21 | 1<<23 | 1<<25 | 1<<27 | 1<<30 | 1<<32 | 1<<34 | 1<<36)

// Bet is a number of chips on one place.
type Bet struct {
	Place int
	Chips int64
}

// Red reports whether a number is red. Zero is neither red nor black.
func Red(number int) bool {
	assertNumber(number)
	return reds>>uint(number)&1 == 1
}

// Numbers returns the numbers a place covers, in rising order.
func Numbers(place int) []int {
	i := place
	switch {
	case place < 0 || place >= Places:
		panic("roulette: a place is 0.." + strconv.Itoa(Places-1))
	case place <= 36:
		return []int{place}
	case place <= 60:
		n := pairFrom(i - 37)
		return []int{n, n + 1}
	case place <= 93:
		return []int{i - 60, i - 57}
	case place <= 96:
		return []int{0, i - 93}
	case place <= 108:
		return run(3*(i-97)+1, 3)
	case place == 109:
		return []int{0, 1, 2}
	case place == 110:
		return []int{0, 2, 3}
	case place <= 132:
		n := pairFrom(i - 111)
		return []int{n, n + 1, n + 3, n + 4}
	case place == 133:
		return run(0, 4)
	case place <= 144:
		return run(3*(i-134)+1, 6)
	case place <= 147:
		return run(12*(i-145)+1, 12)
	}
	var out []int
	for n := 1; n < Pockets; n++ {
		if outside(place, n) {
			out = append(out, n)
		}
	}
	return out
}

// pairFrom returns the lower number of the i-th pair of neighbours in a row: 1, 2, 4, 5, ...
func pairFrom(i int) int { return 3*(i/2) + 1 + i%2 }

func run(from, count int) []int {
	out := make([]int, count)
	for i := range out {
		out[i] = from + i
	}
	return out
}

// outside reports whether a column or an even chance covers n, which is not zero.
func outside(place, n int) bool {
	switch place {
	case 148, 149, 150:
		return (n-1)%3 == place-148
	case 151:
		return Red(n)
	case 152:
		return !Red(n)
	case 153:
		return n%2 == 0
	case 154:
		return n%2 == 1
	case 155:
		return n <= 18
	}
	return n > 18
}

// Odds returns what a place pays to 1.
func Odds(place int) int64 { return int64(36/len(Numbers(place))) - 1 }

// Parse reads a layout and panics unless it is the one correct spelling of chips that make
// exactly total.
func Parse(layout string, total int64) []Bet {
	if len(layout) > MaxLen {
		panic("roulette: the layout is too long")
	}
	var out []Bet
	last, sum := int64(-1), int64(0)
	for i := 0; ; i++ {
		var place, chips int64
		place, i = number(layout, i)
		if i >= len(layout) || layout[i] != ':' {
			panic("roulette: write each bet as place:chips")
		}
		chips, i = number(layout, i+1)
		if place <= last || place >= Places {
			panic("roulette: places are 0.." + strconv.Itoa(Places-1) + ", each once and in rising order")
		}
		if sum += chips; chips < 1 || sum > MaxChips {
			panic("roulette: too few or too many chips")
		}
		last = place
		out = append(out, Bet{int(place), chips})
		if len(out) > MaxEntries {
			panic("roulette: at most " + strconv.Itoa(MaxEntries) + " places in one spin")
		}
		if i == len(layout) {
			break
		}
		if layout[i] != ',' {
			panic("roulette: separate bets with a comma")
		}
	}
	if sum != total {
		panic("roulette: the layout has " + strconv.FormatInt(sum, 10) + " chips, not " + strconv.FormatInt(total, 10))
	}
	return out
}

// number reads digits from s at i, at most 13 and without a needless zero in front, and
// returns where they end.
func number(s string, i int) (n int64, end int) {
	for end = i; end < len(s) && s[end] >= '0' && s[end] <= '9'; end++ {
		if end-i >= 13 || end > i && s[i] == '0' {
			panic("roulette: not a number")
		}
		n = n*10 + int64(s[end]-'0')
	}
	if end == i {
		panic("roulette: not a number")
	}
	return n, end
}

// Returns says for every number what a layout gets back if the ball lands there, the
// winning chips included.
func Returns(bets []Bet) (back [Pockets]int64) {
	for _, b := range bets {
		on := Numbers(b.Place)
		each := b.Chips * int64(36/len(on))
		for _, n := range on {
			back[n] += each
		}
	}
	return back
}

// Payout returns what a layout gets back if the ball lands on number.
func Payout(bets []Bet, number int) int64 {
	assertNumber(number)
	return Returns(bets)[number]
}

// Best returns the most a layout can get back.
func Best(bets []Bet) int64 {
	best := int64(0)
	for _, x := range Returns(bets) {
		if x > best {
			best = x
		}
	}
	return best
}

func assertNumber(n int) {
	if n < 0 || n >= Pockets {
		panic("roulette: a number is 0..36")
	}
}
