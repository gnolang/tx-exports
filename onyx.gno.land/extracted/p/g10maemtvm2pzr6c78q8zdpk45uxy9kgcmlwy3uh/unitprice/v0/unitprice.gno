// Package unitprice decides whether a bigger pack is a worse deal.
//
// Shoppers assume the bigger pack is cheaper per gram. A pack trap is when it
// is not. Judge compares two packs of the same product with exact integer
// cross-multiplication, so a verdict never depends on rounding:
//
//	small 500 g at Rs 269, big 900 g at Rs 538
//	big is dearer per gram  <=>  538 * 500 > 269 * 900
//
// Money is always an integer count of minor units (paise, cents).
package unitprice

import (
	"errors"
	"strconv"
	"strings"
)

// Limits keep every product below in int64 range: price * size * 10000.
const (
	MaxPrice = 1_000_000_000 // minor units, e.g. Rs 1 crore
	MaxSize  = 100_000       // e.g. 100 kg in grams, or 100,000 pieces
)

// Units a pack can be measured in.
const (
	Gram       = "g"
	Millilitre = "ml"
	Piece      = "pc"
)

// Kinds of verdict.
const (
	Structural = "structural" // dearer per unit even at the printed MRP
	Promo      = "promo"      // dearer only at today's selling price
	Trap       = "trap"       // dearer at the selling price; MRP unknown
	Fair       = "fair"       // the bigger pack is cheaper or equal per unit
)

var (
	ErrUnit  = errors.New("unitprice: both packs must use the same unit (g, ml or pc)")
	ErrSize  = errors.New("unitprice: pack sizes must be positive and different")
	ErrPrice = errors.New("unitprice: prices must be positive")
	ErrLimit = errors.New("unitprice: value too large")
)

// Pack is one size of a product as seen on a shelf or an app.
type Pack struct {
	Size  int64  // in Unit
	Unit  string // Gram, Millilitre or Piece
	Price int64  // what you pay now, minor units
	MRP   int64  // printed maximum retail price; 0 if unknown
}

// Verdict is the outcome of comparing two packs.
type Verdict struct {
	Kind     string // Structural, Promo, Trap or Fair
	ExtraBps int64  // extra paid per unit by buying big, in basis points (1% = 100); 0 if fair
	Small    Pack   // the smaller pack
	Big      Pack   // the bigger pack
}

// IsTrap reports whether the bigger pack is the worse deal.
func (v Verdict) IsTrap() bool { return v.Kind != Fair }

// Judge compares two packs of the same product. Order does not matter.
func Judge(a, b Pack) (Verdict, error) {
	if err := check(a); err != nil {
		return Verdict{}, err
	}
	if err := check(b); err != nil {
		return Verdict{}, err
	}
	if a.Unit != b.Unit {
		return Verdict{}, ErrUnit
	}
	if a.Size == b.Size {
		return Verdict{}, ErrSize
	}
	if a.Size > b.Size {
		a, b = b, a
	}
	v := Verdict{Kind: Fair, Small: a, Big: b}
	if !dearer(a.Price, a.Size, b.Price, b.Size) {
		return v, nil
	}
	v.ExtraBps = extraBps(a.Price, a.Size, b.Price, b.Size)
	switch {
	case a.MRP == 0 || b.MRP == 0:
		v.Kind = Trap
	case dearer(a.MRP, a.Size, b.MRP, b.Size):
		v.Kind = Structural
	default:
		v.Kind = Promo
	}
	return v, nil
}

// dearer reports whether the big pack costs more per unit than the small one.
func dearer(smallPrice, smallSize, bigPrice, bigSize int64) bool {
	return bigPrice*smallSize > smallPrice*bigSize
}

// extraBps is how much more, per unit, the big pack costs, in basis points,
// rounded down.
func extraBps(smallPrice, smallSize, bigPrice, bigSize int64) int64 {
	return bigPrice*smallSize*10000/(smallPrice*bigSize) - 10000
}

func check(p Pack) error {
	if p.Unit != Gram && p.Unit != Millilitre && p.Unit != Piece {
		return ErrUnit
	}
	if p.Size <= 0 {
		return ErrSize
	}
	if p.Price <= 0 || p.MRP < 0 {
		return ErrPrice
	}
	if p.Size > MaxSize || p.Price > MaxPrice || p.MRP > MaxPrice {
		return ErrLimit
	}
	return nil
}

// ParseMoney reads "45", "45.5", "45.50" or "1,299.00" as minor units
// (4500, 4550, 4550, 129900). At most two decimals; no sign.
func ParseMoney(s string) (int64, error) {
	s = strings.ReplaceAll(strings.TrimSpace(s), ",", "")
	if s == "" {
		return 0, ErrPrice
	}
	whole, frac := s, ""
	if i := strings.IndexByte(s, '.'); i >= 0 {
		whole, frac = s[:i], s[i+1:]
	}
	if whole == "" || len(frac) > 2 || len(whole) > 10 {
		return 0, ErrPrice
	}
	for len(frac) < 2 {
		frac += "0"
	}
	for _, r := range whole + frac {
		if r < '0' || r > '9' {
			return 0, ErrPrice
		}
	}
	w, _ := strconv.ParseInt(whole, 10, 64)
	f, _ := strconv.ParseInt(frac, 10, 64)
	v := w*100 + f
	if v > MaxPrice {
		return 0, ErrLimit
	}
	return v, nil
}

// FormatMoney writes minor units with a symbol: 26900 -> "Rs 269", 4550 -> "Rs 45.50".
func FormatMoney(v int64, symbol string) string {
	neg := ""
	if v < 0 {
		neg, v = "-", -v
	}
	out := neg + symbol + strconv.FormatInt(v/100, 10)
	if c := v % 100; c != 0 {
		out += "." + pad2(c)
	}
	return out
}

// PerUnit is the price per kilogram, per litre or per piece, in minor units,
// rounded to the nearest minor unit. For display only: verdicts use Judge.
func PerUnit(p Pack) int64 {
	per := int64(1000)
	if p.Unit == Piece {
		per = 1
	}
	return (p.Price*per*2 + p.Size) / (2 * p.Size)
}

// PerUnitText is PerUnit with its unit: "Rs 538/kg", "Rs 15.50/pc".
func PerUnitText(p Pack, symbol string) string {
	label := map[string]string{Gram: "/kg", Millilitre: "/L", Piece: "/pc"}[p.Unit]
	return FormatMoney(PerUnit(p), symbol) + label
}

// PercentText writes basis points as a percentage: 1117 -> "11.17%".
func PercentText(bps int64) string {
	return strconv.FormatInt(bps/100, 10) + "." + pad2(bps%100) + "%"
}

func pad2(v int64) string {
	if v < 10 {
		return "0" + strconv.FormatInt(v, 10)
	}
	return strconv.FormatInt(v, 10)
}
