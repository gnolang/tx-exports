// Package costcard keeps cost cards for realms: what each function costs to
// call (gas, storage deposit) and how fast that cost grows as the realm fills
// up. The costcard CLI measures a card on a fresh in-memory node, so anyone can
// re-run the same scenario and check a published card number for number.
//
// Open costcard:<realm path> in gnoweb to see a realm's cost before you sign.
package costcard

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Row is one measured call.
type Row struct {
	Call    string // function and arguments, as the CLI labels them
	Calls   int    // how many times it was called in the run
	Gas1    int64  // gas of the first call
	GasLast int64  // gas of the last call
	Growth  int64  // gas added per call, from call 2 on
	Bytes   int64  // storage written per later call
	Ugnot   int64  // deposit locked per later call
}

// Card is one publisher's latest report for one realm.
type Card struct {
	Realm  string
	By     address
	Gno    string // gno version the numbers were measured on
	Height int64
	Rows   []Row
}

// cards maps "realm publisher" to *Card. A space never appears in a package
// path, so the realm part is a clean prefix for Iterate.
var cards avl.Tree

// maxRows keeps one card from filling the realm.
const maxRows = 50

// Publish stores the caller's card for target, replacing their earlier one.
// rows holds one line per call: call|calls|gas1|gasLast|growth|bytes|ugnot.
// Each publisher keeps their own card, so nobody can overwrite another's.
func Publish(cur realm, target, gno, rows string) int {
	if !strings.HasPrefix(target, "gno.land/") || strings.ContainsAny(target, " |") {
		panic("target must be a package path like gno.land/r/demo/counter")
	}
	parsed := parseRows(rows)
	by := cur.Previous().Address()
	cards.Set(target+" "+by.String(), &Card{
		Realm:  target,
		By:     by,
		Gno:    gno,
		Height: runtime.ChainHeight(),
		Rows:   parsed,
	})
	return len(parsed)
}

func parseRows(rows string) []Row {
	var out []Row
	for _, line := range strings.Split(strings.TrimSpace(rows), "\n") {
		f := strings.Split(strings.TrimSpace(line), "|")
		if len(f) != 7 || f[0] == "" {
			panic("bad row (want call|calls|gas1|gasLast|growth|bytes|ugnot): " + line)
		}
		n := make([]int64, 6)
		for i := range n {
			v, err := strconv.ParseInt(f[i+1], 10, 64)
			if err != nil {
				panic("bad number in row: " + line)
			}
			n[i] = v
		}
		out = append(out, Row{f[0], int(n[0]), n[1], n[2], n[3], n[4], n[5]})
	}
	if len(out) > maxRows {
		panic(ufmt.Sprintf("at most %d rows per card", maxRows))
	}
	return out
}

// Lookup returns the gas and deposit of the first call of fn on target from
// any published card, the numbers a wallet would show before signing.
// ok is false when no card has fn. Call it read-only through vm/qeval.
func Lookup(target, fn string) (gas, ugnot int64, ok bool) {
	forRealm(target, func(c *Card) bool {
		for _, r := range c.Rows {
			if r.Call == fn || strings.HasPrefix(r.Call, fn+"(") {
				gas, ugnot, ok = r.Gas1, r.Ugnot, true
				return true
			}
		}
		return false
	})
	return
}

func forRealm(target string, cb func(*Card) bool) {
	// "!" is the byte right after " ", so this walks every "target <addr>" key.
	cards.Iterate(target+" ", target+"!", func(_ string, v any) bool {
		return cb(v.(*Card))
	})
}

func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	return renderRealm(path)
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# Cost cards\n\n")
	b.WriteString("What each function of a realm costs to call, and whether that cost climbs as the realm fills up. ")
	b.WriteString("Every card was measured on a fresh node by the costcard CLI, so you can re-run it and get the same numbers.\n\n")
	if cards.Size() == 0 {
		b.WriteString("No cards yet.\n")
		return b.String()
	}
	b.WriteString("| Realm | Calls measured | Publisher | Block |\n|---|---:|---|---:|\n")
	cards.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Card)
		b.WriteString(ufmt.Sprintf("| [%s](%s) | %d | %s | %d |\n",
			c.Realm, ":"+c.Realm, len(c.Rows), short(c.By), c.Height))
		return false
	})
	return b.String()
}

func renderRealm(target string) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Cost card: %s\n\n", target))
	found := false
	forRealm(target, func(c *Card) bool {
		found = true
		b.WriteString(ufmt.Sprintf("Published by %s at block %d, measured on gno %s.\n\n", c.By, c.Height, c.Gno))
		b.WriteString("| Call | Calls | Gas, 1st call | Gas, last call | Gas added per call | Gas doubles after | Storage per call | Deposit per call |\n")
		b.WriteString("|---|---:|---:|---:|---:|---:|---:|---:|\n")
		for _, r := range c.Rows {
			b.WriteString(ufmt.Sprintf("| `%s` | %d | %d | %d | %s | %s | %d B | %s GNOT |\n",
				r.Call, r.Calls, r.Gas1, r.GasLast, signed(r.Growth), doubles(r), r.Bytes, gnot(r.Ugnot)))
		}
		b.WriteString("\n")
		return false
	})
	if !found {
		b.WriteString("No card for this realm yet. Measure one with `costcard run` and publish it.\n")
		return b.String()
	}
	b.WriteString("Gas doubles after is a straight-line guess from the calls measured. A deposit is locked while the data exists and refunded when it is freed.\n")
	return b.String()
}

// doubles is how many more calls it takes, at the measured growth, before a
// call costs twice its first call. "flat" when the gas does not climb.
func doubles(r Row) string {
	if r.Growth <= 0 {
		return "flat"
	}
	return "~" + strconv.FormatInt(r.Gas1/r.Growth, 10) + " calls"
}

func signed(n int64) string {
	if n > 0 {
		return "+" + strconv.FormatInt(n, 10)
	}
	return strconv.FormatInt(n, 10)
}

// gnot prints ugnot as GNOT with 4 decimals, without floats.
func gnot(u int64) string {
	frac := strconv.FormatInt(u%1000000/100, 10)
	for len(frac) < 4 {
		frac = "0" + frac
	}
	return strconv.FormatInt(u/1000000, 10) + "." + frac
}

func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:7] + "..." + s[len(s)-4:]
}
