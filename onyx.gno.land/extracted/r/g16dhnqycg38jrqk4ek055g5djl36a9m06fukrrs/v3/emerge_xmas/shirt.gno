// Package emerge_xmas gives a numbered Christmas shirt to everyone who plays Emerge during the 2026 event.
//
// How to get one, both before 7 January 2027 (UTC):
//  1. CheckIn: needs an Emerge profile. Remembers how many matches you have played so far.
//  2. Play 3 more matches (saved to Emerge as usual), then Claim. The shirt is numbered and stays with your
//     address; it cannot be sent or sold. After the event nobody can check in or claim again.
package emerge_xmas

import (
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g16dhnqycg38jrqk4ek055g5djl36a9m06fukrrs/v3/emerge"
)

const Need = 3 // matches to play after checking in

var (
	opens  int64 = 1797811200 // 2026-12-21 00:00 UTC
	closes int64 = 1799280000 // 2027-01-07 00:00 UTC
	now          = func() int64 { return time.Now().Unix() }
	// how many matches an address has saved in Emerge; a test can swap this out
	matchesOf = func(a address) (int, bool) { return parseMatches(emergeProfile(a)) }

	checkins avl.Tree // address -> int, matches at check-in
	shirts   avl.Tree // address -> int, shirt number
	numbered avl.Tree // padded number -> address

	ErrClosed  = errors.New("emerge_xmas: the Christmas event is not on")
	ErrProfile = errors.New("emerge_xmas: make an Emerge profile and save a match first")
	ErrNoCheck = errors.New("emerge_xmas: check in first")
	ErrPlay    = errors.New("emerge_xmas: play 3 matches after checking in")
	ErrHave    = errors.New("emerge_xmas: you already have the shirt")
)

func emergeProfile(a address) string { return emerge.GetProfileJSON(a.String()) }

func open() bool { t := now(); return t >= opens && t < closes }

// CheckIn starts your count. Checking in again does nothing.
func CheckIn(cur realm) {
	if !open() {
		panic(ErrClosed)
	}
	who := cur.Previous().Address()
	if checkins.Has(who.String()) || shirts.Has(who.String()) {
		return
	}
	n, ok := matchesOf(who)
	if !ok {
		panic(ErrProfile)
	}
	checkins.Set(who.String(), n)
	chain.Emit("CheckIn", "player", who.String(), "matches", strconv.Itoa(n))
}

// Claim gives you the next shirt number once you have played 3 matches since checking in.
func Claim(cur realm) int {
	if !open() {
		panic(ErrClosed)
	}
	who := cur.Previous().Address()
	if shirts.Has(who.String()) {
		panic(ErrHave)
	}
	v := checkins.Get(who.String())
	if v == nil {
		panic(ErrNoCheck)
	}
	n, _ := matchesOf(who)
	if n-v.(int) < Need {
		panic(ErrPlay)
	}
	num := shirts.Size() + 1
	shirts.Set(who.String(), num)
	numbered.Set(pad(num), who.String())
	chain.Emit("Shirt", "player", who.String(), "number", strconv.Itoa(num))
	return num
}

// Has says whether this address owns the shirt; ShirtNumber gives its number, or 0.
func Has(a address) bool { return shirts.Has(a.String()) }

func ShirtNumber(a address) int {
	if v := shirts.Get(a.String()); v != nil {
		return v.(int)
	}
	return 0
}

func Count() int { return shirts.Size() }

// StatusJSON is what the game shows: is the event on, where this player is, how many shirts exist.
func StatusJSON(addr string) string {
	key := strings.TrimSpace(addr)
	played, need, in := 0, Need, false
	if v := checkins.Get(key); v != nil {
		in = true
		if n, ok := matchesOf(address(key)); ok {
			played = n - v.(int)
		}
	}
	num := 0
	if v := shirts.Get(key); v != nil {
		num = v.(int)
	}
	return `{"open":` + strconv.FormatBool(open()) + `,"opens":` + strconv.FormatInt(opens, 10) + `,"closes":` + strconv.FormatInt(closes, 10) +
		`,"checked_in":` + strconv.FormatBool(in) + `,"played":` + strconv.Itoa(played) + `,"need":` + strconv.Itoa(need) +
		`,"number":` + strconv.Itoa(num) + `,"total":` + strconv.Itoa(shirts.Size()) + `}`
}

// parseMatches reads "matches":N from Emerge's profile JSON; false when there is no profile.
func parseMatches(js string) (int, bool) {
	if !strings.Contains(js, `"exists":true`) {
		return 0, false
	}
	i := strings.Index(js, `"matches":`)
	if i < 0 {
		return 0, false
	}
	rest, n := js[i+len(`"matches":`):], 0
	for _, c := range rest {
		if c < '0' || c > '9' {
			break
		}
		n = n*10 + int(c-'0')
	}
	return n, true
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}
