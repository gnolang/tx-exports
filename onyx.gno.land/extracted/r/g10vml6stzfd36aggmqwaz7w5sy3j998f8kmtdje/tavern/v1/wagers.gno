package tavern

import (
	"strconv"
	"strings"
)

// American roulette: 38 pockets, 0 and 00. Internally 00 is the number 37
// (DoubleZero). If 0 or 00 comes out, every outside bet loses. House edge:
// 2/38 ≈ 5.26% on every bet.

const (
	Pockets    = 38 // 0..36 plus 00
	DoubleZero = 37 // internal value of "00"
)

// NumberName returns the label of a pocket: "00" for DoubleZero.
func NumberName(n int) string {
	if n == DoubleZero {
		return "00"
	}
	return strconv.Itoa(n)
}

const (
	MinWager  int64 = 1
	MaxStake  int64 = 500 // sum of all wagers of one bet
	MaxWagers       = 12  // wagers per bet
)

// Wager is one wager inside a bet, for example "straight:17:100".
//
// Inside bets: straight (1 number, 35:1), split (2 adjacent numbers, 17:1,
// "split:17-20") and corner (4 numbers, 8:1, named by its lowest number:
// "corner:16" covers 16, 17, 19 and 20), street (3 numbers of one layout
// column, 11:1, "street:13" = 13, 14, 15) and line (two streets, 5:1,
// "line:13" = 13..18). Outside bets: red, black, even,
// odd, low, high (1:1), dozen and column (2:1).
type Wager struct {
	Kind    string // straight, split, corner, street, line, red, black, even, odd, low, high, dozen, column
	Target  int    // straight: number (37 = 00); split, corner, street, line: lowest number; dozen/column: 1..3
	Target2 int    // split: higher number
	Amount  int64
}

// zeroSplits are the splits that touch 0 or 00 on an American layout.
var zeroSplits = [][2]int{{0, DoubleZero}, {0, 1}, {0, 2}, {2, DoubleZero}, {3, DoubleZero}}

// validSplit reports whether a < b are adjacent on the layout: side by side
// in a row (b = a+3) or one above the other in a column (b = a+1, same
// column), or one of the zeroSplits.
func validSplit(a, b int) bool {
	for _, z := range zeroSplits {
		if a == z[0] && b == z[1] {
			return true
		}
	}
	if a < 1 || b > 36 {
		return false
	}
	return b == a+3 || (b == a+1 && a%3 != 0)
}

// validCorner reports whether a is the lowest number of a 2x2 block
// (a, a+1, a+3, a+4): not in the top row and not in the last column.
func validCorner(a int) bool { return a >= 1 && a <= 32 && a%3 != 0 }

// validStreet reports whether a starts a street (a, a+1, a+2): 1, 4, …, 34.
func validStreet(a int) bool { return a >= 1 && a <= 34 && a%3 == 1 }

// validLine reports whether a starts a line of two streets (a..a+5): 1, 4, …, 31.
func validLine(a int) bool { return a >= 1 && a <= 31 && a%3 == 1 }

var redNumbers = [Pockets]bool{
	1: true, 3: true, 5: true, 7: true, 9: true, 12: true, 14: true, 16: true, 18: true,
	19: true, 21: true, 23: true, 25: true, 27: true, 30: true, 32: true, 34: true, 36: true,
}

// IsRed reports whether n is a red number.
func IsRed(n int) bool { return n >= 1 && n <= 36 && redNumbers[n] }

// covers reports whether the wager wins when n comes out.
func (w Wager) covers(n int) bool {
	switch w.Kind {
	case "straight":
		return n == w.Target
	case "split":
		return n == w.Target || n == w.Target2
	case "corner":
		return n == w.Target || n == w.Target+1 || n == w.Target+3 || n == w.Target+4
	case "street":
		return n >= w.Target && n <= w.Target+2
	case "line":
		return n >= w.Target && n <= w.Target+5
	case "red":
		return IsRed(n)
	}
	// Every outside bet loses on 0 and 00.
	if n < 1 || n > 36 {
		return false
	}
	switch w.Kind {
	case "black":
		return !IsRed(n)
	case "even":
		return n%2 == 0
	case "odd":
		return n%2 == 1
	case "low":
		return n <= 18
	case "high":
		return n >= 19
	case "dozen":
		return (n-1)/12+1 == w.Target
	case "column":
		return (n-1)%3+1 == w.Target
	}
	return false
}

// multiplier is what the wager returns per chip when it wins, stake
// included (35:1 returns 36, 2:1 returns 3, 1:1 returns 2).
func (w Wager) multiplier() int64 {
	switch w.Kind {
	case "straight":
		return 36
	case "split":
		return 18
	case "corner":
		return 9
	case "street":
		return 12
	case "line":
		return 6
	case "dozen", "column":
		return 3
	}
	return 2
}

func (w Wager) String() string {
	switch w.Kind {
	case "straight":
		return w.Kind + ":" + NumberName(w.Target) + ":" + strconv.FormatInt(w.Amount, 10)
	case "split":
		return w.Kind + ":" + NumberName(w.Target) + "-" + NumberName(w.Target2) + ":" + strconv.FormatInt(w.Amount, 10)
	case "corner", "street", "line", "dozen", "column":
		return w.Kind + ":" + strconv.Itoa(w.Target) + ":" + strconv.FormatInt(w.Amount, 10)
	}
	return w.Kind + ":" + strconv.FormatInt(w.Amount, 10)
}

// ParseWagers parses "straight:17:100,straight:00:5,red:50,dozen:2:25" and returns the
// wagers and their total stake. It panics on any invalid input.
func ParseWagers(s string) ([]Wager, int64) {
	if s == "" {
		panic("no wagers")
	}
	parts := strings.Split(s, ",")
	if len(parts) > MaxWagers {
		panic("too many wagers (max " + strconv.Itoa(MaxWagers) + ")")
	}
	var (
		out   []Wager
		stake int64
	)
	for _, part := range parts {
		w := parseWager(strings.TrimSpace(part))
		stake += w.Amount
		if stake > MaxStake {
			panic("stake above the maximum of " + strconv.FormatInt(MaxStake, 10))
		}
		out = append(out, w)
	}
	return out, stake
}

func parseWager(s string) Wager {
	f := strings.Split(s, ":")
	var w Wager
	switch f[0] {
	case "straight", "dozen", "column":
		if len(f) != 3 {
			panic("invalid wager " + strconv.Quote(s) + ": expected kind:target:amount")
		}
		var t int
		if f[0] == "straight" && f[1] == "00" {
			t = DoubleZero
		} else {
			var err error
			t, err = strconv.Atoi(f[1])
			if err != nil {
				panic("invalid target in " + strconv.Quote(s))
			}
			max := 3
			min := 1
			if f[0] == "straight" {
				min, max = 0, 36
			}
			if t < min || t > max {
				panic("target out of range in " + strconv.Quote(s))
			}
		}
		w = Wager{Kind: f[0], Target: t, Amount: parseAmount(f[2], s)}
	case "split":
		if len(f) != 3 {
			panic("invalid wager " + strconv.Quote(s) + ": expected split:a-b:amount")
		}
		ab := strings.Split(f[1], "-")
		if len(ab) != 2 {
			panic("invalid split in " + strconv.Quote(s))
		}
		a, b := parseNumber(ab[0], s), parseNumber(ab[1], s)
		if a > b {
			a, b = b, a
		}
		if !validSplit(a, b) {
			panic("numbers are not adjacent in " + strconv.Quote(s))
		}
		w = Wager{Kind: "split", Target: a, Target2: b, Amount: parseAmount(f[2], s)}
	case "corner", "street", "line":
		if len(f) != 3 {
			panic("invalid wager " + strconv.Quote(s) + ": expected " + f[0] + ":lowest:amount")
		}
		a, err := strconv.Atoi(f[1])
		valid := map[string]func(int) bool{"corner": validCorner, "street": validStreet, "line": validLine}[f[0]]
		if err != nil || !valid(a) {
			panic("invalid " + f[0] + " in " + strconv.Quote(s))
		}
		w = Wager{Kind: f[0], Target: a, Amount: parseAmount(f[2], s)}
	case "red", "black", "even", "odd", "low", "high":
		if len(f) != 2 {
			panic("invalid wager " + strconv.Quote(s) + ": expected kind:amount")
		}
		w = Wager{Kind: f[0], Amount: parseAmount(f[1], s)}
	default:
		panic("unknown wager kind in " + strconv.Quote(s))
	}
	return w
}

// parseNumber parses a pocket: "0".."36" or "00".
func parseNumber(t, s string) int {
	if t == "00" {
		return DoubleZero
	}
	n, err := strconv.Atoi(t)
	if err != nil || n < 0 || n > 36 {
		panic("invalid number in " + strconv.Quote(s))
	}
	return n
}

func parseAmount(a, s string) int64 {
	n, err := strconv.ParseInt(a, 10, 64)
	if err != nil || n < MinWager || n > MaxStake {
		panic("invalid amount in " + strconv.Quote(s))
	}
	return n
}

// Payout returns the total chips returned when n comes out (stake included).
func Payout(wagers []Wager, n int) int64 {
	var total int64
	for _, w := range wagers {
		if w.covers(n) {
			total += w.Amount * w.multiplier()
		}
	}
	return total
}

// MaxPayout returns the largest Payout over the 38 possible numbers. It is
// what the bank reserves for the bet and what a timeout pays.
func MaxPayout(wagers []Wager) int64 {
	var max int64
	for n := 0; n < Pockets; n++ {
		if p := Payout(wagers, n); p > max {
			max = p
		}
	}
	return max
}

func wagersString(ws []Wager) string {
	parts := make([]string, len(ws))
	for i, w := range ws {
		parts[i] = w.String()
	}
	return strings.Join(parts, ",")
}
