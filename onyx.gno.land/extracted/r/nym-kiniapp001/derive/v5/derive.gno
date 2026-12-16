// Package derive works out a new fact from two others, such as reserves as a
// percentage of supply. The idea comes from Chainlink's Proof of Reserve.
//
// Anyone can define one, and anyone can report it, also in a moment when one input
// is new and the other is up to maxAge blocks old. Where that matters, report both
// inputs first, and do not hang money on the result of a moment. The sources stay visible: the
// value is only as honest as the two realms behind it.
package derive

import (
	"chain"
	"chain/runtime"
	"math/bits"
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nym-kiniapp001/claim/v5"
	"gno.land/r/nym-kiniapp001/kini/v5"
)

const (
	digits       = 6       // after the point, kept of an input
	unit   int64 = 1000000 // 10^digits
	limit  int64 = 1000000000000
	places       = 4 // after the point, in a percentage or a ratio

	maxName  = 120
	pageSize = 20
)

type rule struct {
	id       int
	name     string
	a, op, b string
	maxAge   int64
}

var rules = bptree.NewBPTree32() // id -> *rule

// Define names a new fact, made from the facts with the keys a and b. op is
// "percent-of" (100 a / b), "per" (a / b), "plus" or "minus". Neither input may be
// older than maxAge blocks when it is reported, so that old data cannot come back
// looking fresh.
func Define(cur realm, name, a, op, b string, maxAge int64) int {
	if !oneLine(name) {
		panic("the name must be one line of 1 to " + strconv.Itoa(maxName) + " bytes")
	}
	switch op {
	case "percent-of", "per", "plus", "minus":
	default:
		panic(`op must be "percent-of", "per", "plus" or "minus"`)
	}
	if maxAge < 1 {
		panic("maxAge must be at least 1 block")
	}
	self := cur.Address()
	for _, key := range []string{a, b} {
		path, _, _ := strings.Cut(key, ":")
		if chain.PackageAddress(path) == self {
			panic("a fact made here cannot be an input, because its age would be lost")
		}
	}
	r := &rule{id: rules.Size() + 1, name: name, a: a, op: op, b: b, maxAge: maxAge}
	r.value() // both facts must be there and be numbers
	rules.Set(key(r.id), r)
	return r.id
}

// Report works the fact out again and records it as "d-<id>".
func Report(cur realm, id int) string {
	r, ok := rules.Get(key(id)).(*rule)
	if !ok {
		panic("no such rule")
	}
	out := r.value()
	if !kini.RecordWithNote(cross(cur), "d-"+strconv.Itoa(id), out, r.name) {
		panic("Kini refused the value")
	}
	return out
}

func (r *rule) value() string {
	a, b := r.input(r.a), r.input(r.b)
	switch r.op {
	case "plus":
		return format(a+b, digits)
	case "minus":
		return format(a-b, digits)
	case "per":
		return format(divide(a, 10000, b), places)
	}
	return format(divide(a, 1000000, b), places) // a percentage
}

func (r *rule) input(key string) int64 {
	value, height, ok := kini.Fact(key)
	if !ok {
		panic("nothing was reported for " + key)
	}
	if runtime.ChainHeight()-height > r.maxAge {
		panic(key + " is older than " + strconv.FormatInt(r.maxAge, 10) + " blocks, report it first")
	}
	n, ok := parse(value)
	if !ok {
		panic(key + " is not a number between -10^12 and 10^12")
	}
	return n
}

// parse reads a plain decimal as millionths. Further digits are cut off.
func parse(s string) (int64, bool) {
	if !claim.IsNumber(s) {
		return 0, false
	}
	minus := strings.HasPrefix(s, "-")
	whole, part, _ := strings.Cut(strings.TrimPrefix(s, "-"), ".")
	part = (part + "000000")[:digits]
	w, err := strconv.ParseInt(whole, 10, 64)
	if err != nil || w > limit {
		return 0, false
	}
	p, _ := strconv.ParseInt(part, 10, 64)
	n := w*unit + p
	if minus {
		n = -n
	}
	return n, true
}

// divide is a * scale / b without overflow on the way, cut off towards zero.
func divide(a int64, scale uint64, b int64) int64 {
	if b == 0 {
		panic("cannot divide by zero")
	}
	minus := (a < 0) != (b < 0)
	hi, lo := bits.Mul64(abs(a), scale)
	if hi >= abs(b) {
		panic("the result is too large")
	}
	q, _ := bits.Div64(hi, lo, abs(b))
	if q > 1<<62 {
		panic("the result is too large")
	}
	if minus {
		return -int64(q)
	}
	return int64(q)
}

func abs(n int64) uint64 {
	if n < 0 {
		return uint64(-n)
	}
	return uint64(n)
}

// format writes n, counted in 10^-after, as a plain decimal.
func format(n int64, after int) string {
	s := strconv.FormatUint(abs(n), 10)
	for len(s) <= after {
		s = "0" + s
	}
	s = strings.TrimSuffix(strings.TrimRight(s[:len(s)-after]+"."+s[len(s)-after:], "0"), ".")
	if n < 0 {
		return "-" + s
	}
	return s
}

// Render lists the rules, newest first.
func Render(_ string) string {
	self := "/r/nym-kiniapp001/derive/v5"
	out := "# Derived facts\n\nEach of these is worked out from two other facts, and is a fact itself that [Kini](/r/nym-kiniapp001/kini/v5) articles can use.\n\n" +
		"<gno-button href=\"" + self + "$help&func=Define\" label=\"Define one\" />\n\n"
	if rules.Size() == 0 {
		return out + "There is none yet.\n"
	}
	// ponytail: newest 20 only; page this when there are more.
	rules.ReverseIterateByOffset(0, pageSize, func(_ string, v any) bool {
		r := v.(*rule)
		id := strconv.Itoa(r.id)
		fact := "gno.land" + self + ":d-" + id
		value, _, ok := kini.Fact(fact)
		if !ok {
			value = "not reported yet"
		}
		out += "### " + id + ". " + sanitize.InlineText(r.name) + "\n\n**" + value + "**\n\n- " + sanitize.InlineText(r.a) + " " + r.op + " " + sanitize.InlineText(r.b) +
			"\n- Fact: `" + fact + "`\n- [Report it again](" + self + "$help&func=Report&id=" + id + ")\n\n"
		return false
	})
	return out
}

func oneLine(s string) bool {
	if len(s) > maxName || strings.TrimSpace(s) == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < ' ' || s[i] == 0x7f {
			return false
		}
	}
	return true
}

func key(id int) string { return seqid.ID(id).String() }
