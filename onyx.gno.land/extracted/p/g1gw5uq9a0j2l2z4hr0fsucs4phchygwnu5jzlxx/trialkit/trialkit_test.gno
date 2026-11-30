package trialkit

import (
	"strconv"
	"strings"
	"testing"
)

func TestRandDeterministic(t *testing.T) {
	a, b := NewRand(42), NewRand(42)
	for i := 0; i < 10; i++ {
		if a.Next() != b.Next() {
			t.Fatal("same seed must give same stream")
		}
	}
	if Seed("a", "b") == Seed("ab") {
		t.Fatal("seed parts must be separated")
	}
	if NewRand(1).Next() == NewRand(2).Next() {
		t.Fatal("different seeds should differ")
	}
}

func TestGreet(t *testing.T) {
	if !CheckGreet(WantGreet, 7).OK() {
		t.Fatal("reference should pass")
	}
	bad := CheckGreet(func(n string) string { return "hello " + n }, 7)
	if bad.OK() || bad.Fail == nil || bad.Passed != 0 {
		t.Fatalf("wrong answer should fail on case 1: %+v", bad)
	}
	if !strings.Contains(bad.Summary(), "FAIL greet") {
		t.Fatal(bad.Summary())
	}
}

func TestFizzBuzz(t *testing.T) {
	for s := uint64(0); s < 5; s++ {
		if r := CheckFizzBuzz(WantFizzBuzz, s); !r.OK() {
			t.Fatal(r.Summary())
		}
	}
	// forgetting FizzBuzz must be caught (case 0 always forces a multiple of 15)
	noFB := func(n int) string {
		if n%3 == 0 {
			return "Fizz"
		}
		if n%5 == 0 {
			return "Buzz"
		}
		return strconv.Itoa(n)
	}
	if CheckFizzBuzz(noFB, 3).OK() {
		t.Fatal("missing FizzBuzz branch must fail")
	}
}

func TestReverse(t *testing.T) {
	if WantReverse("¡Hola, 世界!") != "!界世 ,aloH¡" {
		t.Fatal(WantReverse("¡Hola, 世界!"))
	}
	if !CheckReverse(WantReverse, 9).OK() {
		t.Fatal("reference should pass")
	}
	byteRev := func(s string) string {
		b := []byte(s)
		for i, j := 0, len(b)-1; i < j; i, j = i+1, j-1 {
			b[i], b[j] = b[j], b[i]
		}
		return string(b)
	}
	if CheckReverse(byteRev, 9).OK() {
		t.Fatal("byte reversal must fail on unicode")
	}
}

func TestPrimes(t *testing.T) {
	if JoinInts(WantPrimes(20)) != "[2 3 5 7 11 13 17 19]" {
		t.Fatal(JoinInts(WantPrimes(20)))
	}
	if JoinInts(WantPrimes(2)) != "[]" {
		t.Fatal("no primes below 2")
	}
	if !CheckPrimes(WantPrimes, 11).OK() {
		t.Fatal("reference should pass")
	}
	if CheckPrimes(func(n int) []int { return []int{2, 3, 5, 7} }, 11).OK() {
		t.Fatal("hard-coded list must fail")
	}
}

func TestTally(t *testing.T) {
	if got := WantTally("b a b c a b"); got != "b:3,a:2,c:1" {
		t.Fatal(got)
	}
	if WantTally("   ") != "" {
		t.Fatal("empty")
	}
	if !CheckTally(WantTally, 5).OK() {
		t.Fatal("reference should pass")
	}
}

func TestCounter(t *testing.T) {
	n := 10
	inc := func() int { n++; return n }
	get := func() int { return n }
	if r := CheckCounter(inc, get, 1); !r.OK() {
		t.Fatal(r.Summary())
	}
	if r := CheckCounter(inc, get, 2); !r.OK() {
		t.Fatal("state carried over should still pass: " + r.Summary())
	}
	m := 0
	broken := func() int { return m + 1 } // never stores
	if CheckCounter(broken, func() int { return m }, 1).OK() {
		t.Fatal("stateless counter must fail")
	}
}

type bank struct{ b map[string]int }

func (k *bank) bal(w string) int {
	v, ok := k.b[w]
	if !ok {
		return LedgerStart
	}
	return v
}

func (k *bank) transfer(f, to string, a int) bool {
	if a <= 0 || f == to || k.bal(f) < a {
		return false
	}
	fb, tb := k.bal(f), k.bal(to)
	k.b[f] = fb - a
	k.b[to] = tb + a
	return true
}

func TestLedger(t *testing.T) {
	k := &bank{b: map[string]int{}}
	for s := uint64(0); s < 4; s++ {
		if r := CheckLedger(k.transfer, k.bal, s); !r.OK() {
			t.Fatal(r.Summary())
		}
	}
	naive := map[string]int{}
	tr := func(f, to string, a int) bool { naive[f] -= a; naive[to] += a; return true }
	if CheckLedger(tr, func(w string) int { return naive[w] }, 1).OK() {
		t.Fatal("naive ledger must fail")
	}
}

func TestCatalogAndRank(t *testing.T) {
	if len(Trials) != 7 {
		t.Fatal("expected 7 trials")
	}
	for i, tr := range Trials {
		if tr.Num != i+1 {
			t.Fatalf("trial %s numbered %d", tr.ID, tr.Num)
		}
		if _, ok := Find(tr.ID); !ok {
			t.Fatal("find " + tr.ID)
		}
	}
	if Rank(0) != "Visitor" || Rank(1) != "Apprentice" || Rank(3) != "Journeyman" || Rank(5) != "Artisan" || Rank(7) != "Master" {
		t.Fatal("ranks")
	}
}

func TestBadge(t *testing.T) {
	svg := BadgeSVG("g1<x>", "Artisan", []bool{true, false, true})
	if !strings.HasPrefix(svg, "<svg") || strings.Contains(svg, "g1<x>") {
		t.Fatal("svg must escape handle")
	}
	if !strings.HasPrefix(BadgeImage("a", "Master", []bool{true}), "![Master badge](data:image/svg+xml;base64,") {
		t.Fatal("image")
	}
}

func TestClip(t *testing.T) {
	long := strings.Repeat("é", 60) // 120 bytes
	c := Clip(long)
	if len(c) > 84 || !strings.HasSuffix(c, "…") {
		t.Fatal(c)
	}
}
