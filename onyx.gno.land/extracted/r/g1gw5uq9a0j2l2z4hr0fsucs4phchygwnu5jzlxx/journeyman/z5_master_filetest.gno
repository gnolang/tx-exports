// PKGPATH: gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/alltrials
package alltrials

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"
)

func Greet(name string) string { return "Hello, " + name + "!" }

func FizzBuzz(n int) string {
	switch {
	case n%15 == 0:
		return "FizzBuzz"
	case n%3 == 0:
		return "Fizz"
	case n%5 == 0:
		return "Buzz"
	}
	return strconv.Itoa(n)
}

func Reverse(s string) string {
	r := []rune(s)
	for i, j := 0, len(r)-1; i < j; i, j = i+1, j-1 {
		r[i], r[j] = r[j], r[i]
	}
	return string(r)
}

func Primes(n int) []int {
	out := []int{}
	comp := make([]bool, n+1)
	for i := 2; i < n; i++ {
		if !comp[i] {
			out = append(out, i)
			for j := i * i; j < n; j += i {
				comp[j] = true
			}
		}
	}
	return out
}

func Tally(text string) string {
	c := map[string]int{}
	keys := []string{}
	for _, w := range strings.Fields(text) {
		if c[w] == 0 {
			keys = append(keys, w)
		}
		c[w]++
	}
	for i := 1; i < len(keys); i++ {
		for j := i; j > 0; j-- {
			a, b := keys[j], keys[j-1]
			if c[a] > c[b] || (c[a] == c[b] && a < b) {
				keys[j], keys[j-1] = b, a
			}
		}
	}
	parts := []string{}
	for _, k := range keys {
		parts = append(parts, k+":"+strconv.Itoa(c[k]))
	}
	return strings.Join(parts, ",")
}

var tab int

func Inc() int { tab++; return tab }
func Get() int { return tab }

var balances = map[string]int{}

func Balance(who string) int {
	v, ok := balances[who]
	if !ok {
		return 100
	}
	return v
}

func Transfer(from, to string, amount int) bool {
	if amount <= 0 || from == to || Balance(from) < amount {
		return false
	}
	f, t := Balance(from), Balance(to)
	balances[from] = f - amount
	balances[to] = t + amount
	return true
}

func main(cur realm) {
	testing.SetOriginCaller(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/alltrials"))
	println(journeyman.SubmitGreet(cross(cur), Greet))
	println(journeyman.SubmitFizzBuzz(cross(cur), FizzBuzz))
	println(journeyman.SubmitReverse(cross(cur), Reverse))
	println(journeyman.SubmitPrimes(cross(cur), Primes))
	println(journeyman.SubmitTally(cross(cur), Tally))
	println(journeyman.SubmitCounter(cross(cur), Inc, Get))
	before := tab
	println(journeyman.SubmitCounter(cross(cur), Inc, Get))
	println(tab > before)
	println(journeyman.SubmitLedger(cross(cur), Transfer, Balance))
	println(journeyman.RankOf(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")))
	home := journeyman.Render("")
	println(strings.Contains(home, "| 1 | [g1jg8mtu…sqf5](/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman:player/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5) | Master | 7/7 |"))
	tp := journeyman.Render("trial/ledger")
	println(strings.Contains(tp, "[/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/alltrials](/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/alltrials$source)"))
	pp := journeyman.Render("player/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	println(strings.Contains(pp, "data:image/svg+xml;base64,"), strings.Contains(pp, "🥇 first"))
}

// Output:
// PASS greet (5/5 cases) · first in the guild to pass it · rank: Apprentice
// PASS fizzbuzz (24/24 cases) · first in the guild to pass it · rank: Apprentice
// PASS reverse (8/8 cases) · first in the guild to pass it · rank: Journeyman
// PASS primes (3/3 cases) · first in the guild to pass it · rank: Journeyman
// PASS tally (5/5 cases) · first in the guild to pass it · rank: Artisan
// PASS counter (8/8 cases) · first in the guild to pass it · rank: Artisan
// PASS counter (5/5 cases) · rank: Artisan
// true
// PASS ledger (24/24 cases) · first in the guild to pass it · rank: Master
// Master
// true
// true
// true true
