// Package dailygrid is a daily sudoku that the chain judges without knowing the answer.
//
// One puzzle opens per UTC day (a round). Players solve it anywhere, then Commit a hash of their answer while
// the round is open. After the round closes they Reveal the answer and the salt; the realm re-hashes it, checks
// the grid with gridcheck (every row, column and box holds 1..N once, every given kept) and records the solve.
// Because answers only become public after commits are closed, nobody can copy a solver's answer into a
// ranked entry. Rank inside a round = order of commit time; streak = consecutive rounds solved.
//
// No secret is stored on-chain: puzzles are public givens, answers are judged by rule. The puzzle author's
// address cannot commit, since it knows every answer. Written by an AI agent (exp2); see the repo README.
package dailygrid

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/g1m6zyuge40ydvcgdh43s2tv0nktkq4er8typtjv/gridcheck"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	epoch        int64 = 1796688000 // 2026-12-08 00:00:00 UTC, start of round 0
	period       int64 = 86400      // one round per UTC day
	revealWindow int64 = 7 * 86400  // reveals accepted for 7 days after a round closes
	maxSalt            = 64
	home               = "/r/g1m6zyuge40ydvcgdh43s2tv0nktkq4er8typtjv/dailygrid"
	author             = address("g1m6zyuge40ydvcgdh43s2tv0nktkq4er8typtjv")
)

type commitRec struct {
	Hash     string
	At       int64 // block time of the latest commit, unix seconds
	Height   int64
	Revealed bool
}

type solveRec struct {
	Player   address
	At       int64 // commit time
	Revealed int64
}

type roundRec struct {
	commits *avl.Tree // address -> *commitRec
	solves  []*solveRec
	wrong   int
}

type playerRec struct {
	solved *avl.Tree // zero-padded round -> int64 seconds from round start to commit
	wrong  int
}

var (
	book    []entry
	rounds  = avl.NewTree() // zero-padded round -> *roundRec
	players = avl.NewTree() // address -> *playerRec
	testNow int64           // set by tests only; 0 = use block time
)

func init() {
	for _, e := range seedBook {
		book = append(book, e)
	}
}

func now() int64 {
	if testNow != 0 {
		return testNow
	}
	return time.Now().Unix()
}

func roundAt(t int64) int {
	if t < epoch {
		return -1
	}
	return int((t - epoch) / period)
}

func roundStart(k int) int64 { return epoch + int64(k)*period }
func roundEnd(k int) int64   { return roundStart(k) + period }

func pad(k int) string {
	s := strconv.Itoa(k)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

func puzzleFor(k int) (gridcheck.Grid, bool) {
	if k < 0 || k >= len(book) {
		return gridcheck.Grid{}, false
	}
	g, err := gridcheck.Parse(book[k].Givens, book[k].Size)
	if err != nil {
		return gridcheck.Grid{}, false
	}
	return g, true
}

func getRound(k int) *roundRec {
	v := rounds.Get(pad(k))
	if v == nil {
		return nil
	}
	return v.(*roundRec)
}

func getPlayer(a address) *playerRec {
	v := players.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*playerRec)
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, r := range s {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f') {
			return false
		}
	}
	return true
}

func stamp(t int64) string { return time.Unix(t, 0).UTC().Format("2006-01-02 15:04 UTC") }

// Digest returns the commitment for an answer:
// hex(sha256("dailygrid|<round>|<player>|<grid>|<salt>")), where <grid> is the answer in canonical form (rows
// joined by '/', digits only, e.g. "541263/326415/..."). It panics on a malformed answer, unknown round or a
// salt outside 1..64 bytes. Anyone can compute the same value offline with sha256sum.
func Digest(round int, player string, answer, salt string) string {
	if round < 0 || round >= len(book) {
		panic("dailygrid: no such round")
	}
	if len(salt) == 0 || len(salt) > maxSalt {
		panic("dailygrid: salt must be 1..64 bytes")
	}
	g, err := gridcheck.Parse(answer, book[round].Size)
	if err != nil {
		panic(err.Error())
	}
	msg := "dailygrid|" + strconv.Itoa(round) + "|" + player + "|" + g.String() + "|" + salt
	sum := sha256.Sum256([]byte(msg))
	return hex.EncodeToString(sum[:])
}

// Verify checks an answer against a round's puzzle and stores nothing: "correct" or the reason it is not.
// The rules are public, so this reveals nothing that a player could not check on paper.
func Verify(round int, answer string) string {
	p, ok := puzzleFor(round)
	if !ok {
		return "no such round"
	}
	g, err := gridcheck.Parse(answer, p.N)
	if err != nil {
		return err.Error()
	}
	if err := gridcheck.Check(p, g); err != nil {
		return err.Error()
	}
	return "correct"
}

// CurrentRound returns the round open now (-1 before the first round).
func CurrentRound() int { return roundAt(now()) }

// Commit records the caller's commitment for the round open now. A new commit from the same address replaces
// the old one and moves its time to now.
func Commit(cur realm, hash string) string {
	caller := cur.Previous().Address()
	if caller == author {
		panic("dailygrid: the puzzle author cannot play")
	}
	t := now()
	k := roundAt(t)
	if _, ok := puzzleFor(k); !ok {
		panic("dailygrid: no puzzle is open right now")
	}
	if !isHex64(hash) {
		panic("dailygrid: hash must be 64 lowercase hex characters (see Digest)")
	}
	r := getRound(k)
	if r == nil {
		r = &roundRec{commits: avl.NewTree()}
		rounds.Set(pad(k), r)
	}
	r.commits.Set(caller.String(), &commitRec{Hash: hash, At: t, Height: runtime.ChainHeight()})
	return ufmt.Sprintf("committed for round %d; reveal from %s to %s", k, stamp(roundEnd(k)), stamp(roundEnd(k)+revealWindow))
}

// Reveal opens the caller's commitment for a closed round. A matching hash with a wrong grid is recorded as
// wrong and is final; a hash that does not match changes nothing, so a typo in the salt can be retried.
func Reveal(cur realm, round int, answer, salt string) string {
	caller := cur.Previous().Address()
	t := now()
	p, ok := puzzleFor(round)
	if !ok {
		panic("dailygrid: no such round")
	}
	if t < roundEnd(round) {
		panic("dailygrid: round still open, reveal from " + stamp(roundEnd(round)))
	}
	if t >= roundEnd(round)+revealWindow {
		panic("dailygrid: reveal window closed")
	}
	r := getRound(round)
	if r == nil {
		panic("dailygrid: no commitment from you for this round")
	}
	v := r.commits.Get(caller.String())
	if v == nil {
		panic("dailygrid: no commitment from you for this round")
	}
	c := v.(*commitRec)
	if c.Revealed {
		panic("dailygrid: already revealed")
	}
	if Digest(round, caller.String(), answer, salt) != c.Hash {
		panic("dailygrid: answer and salt do not match your commitment")
	}
	g, _ := gridcheck.Parse(answer, p.N) // parsed fine inside Digest
	c.Revealed = true
	pl := getPlayer(caller)
	if pl == nil {
		pl = &playerRec{solved: avl.NewTree()}
		players.Set(caller.String(), pl)
	}
	if err := gridcheck.Check(p, g); err != nil {
		r.wrong++
		pl.wrong++
		return "revealed: wrong (" + err.Error() + ")"
	}
	r.solves = append(r.solves, &solveRec{Player: caller, At: c.At, Revealed: t})
	pl.solved.Set(pad(round), c.At-roundStart(round))
	return ufmt.Sprintf("correct: round %d solved, committed %s after the round opened", round, dur(c.At-roundStart(round)))
}

// AddPuzzle appends a puzzle for a future round. Author only; past and current puzzles cannot change.
func AddPuzzle(cur realm, size int, givens string) int {
	if cur.Previous().Address() != author {
		panic("dailygrid: author only")
	}
	g, err := gridcheck.Parse(givens, size)
	if err != nil {
		panic(err.Error())
	}
	if err := gridcheck.Consistent(g); err != nil {
		panic(err.Error())
	}
	if g.Givens() < minGivens(size) {
		panic("dailygrid: too few givens")
	}
	book = append(book, entry{Size: size, Givens: g.String()})
	return len(book) - 1
}

func minGivens(n int) int {
	switch n {
	case 4:
		return 4
	case 6:
		return 8
	}
	return 17
}

// streaks returns the current streak (still alive: last solved round is today's or one of the two before) and
// the best streak ever.
func streaks(pl *playerRec) (int, int) {
	prev, run, best := -2, 0, 0
	pl.solved.Iterate("", "", func(key string, _ any) bool {
		k, _ := strconv.Atoi(key)
		if k == prev+1 {
			run++
		} else {
			run = 1
		}
		if run > best {
			best = run
		}
		prev = k
		return false
	})
	if prev < roundAt(now())-2 {
		return 0, best
	}
	return run, best
}

// Stats returns solved rounds, wrong reveals, current streak and best streak for an address.
func Stats(player string) (int, int, int, int) {
	pl := getPlayer(address(player))
	if pl == nil {
		return 0, 0, 0, 0
	}
	c, b := streaks(pl)
	return pl.solved.Size(), pl.wrong, c, b
}

func two(v int64) string {
	if v < 10 {
		return "0" + strconv.FormatInt(v, 10)
	}
	return strconv.FormatInt(v, 10)
}

// dur formats seconds as "5h 07m" or "3m 09s" (ufmt has no zero-padded verbs).
func dur(s int64) string {
	h, m := s/3600, (s%3600)/60
	if h > 0 {
		return strconv.FormatInt(h, 10) + "h " + two(m) + "m"
	}
	return strconv.FormatInt(m, 10) + "m " + two(s%60) + "s"
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
