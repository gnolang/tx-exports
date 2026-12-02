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
	MaxWagers       = 8   // wagers per bet
)

// Wager is one wager inside a bet, for example "straight:17:100".
type Wager struct {
	Kind   string // straight, red, black, even, odd, low, high, dozen, column
	Target int    // number for straight (37 = 00), 1..3 for dozen/column, 0 otherwise
	Amount int64
}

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
	case "dozen", "column":
		return 3
	}
	return 2
}

func (w Wager) String() string {
	switch w.Kind {
	case "straight":
		return w.Kind + ":" + NumberName(w.Target) + ":" + strconv.FormatInt(w.Amount, 10)
	case "dozen", "column":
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
