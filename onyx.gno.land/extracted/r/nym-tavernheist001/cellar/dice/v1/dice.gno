// Package dice is Cask 6 of Tavern Heist. It is vulnerable on purpose: rolls
// come from block height and time, which are fixed for a whole transaction, so
// a realm can compute each roll before it bets.
package dice

import (
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v1"
)

const (
	pkgPath = "gno.land/r/nym-tavernheist001/cellar/dice/v1"
	slug    = "dice"
	// Streak is how many correct calls in a row win the cask.
	Streak = 5
)

type table struct {
	nonce      int
	streak     int
	best       int
	lastHeight int64
}

var tables avl.Tree // player -> *table

// Instance seats the caller at a fresh table.
func Instance(cur realm) {
	p := cur.Previous()
	if !p.IsUserCall() {
		panic("take a seat in person: call Instance straight from your wallet")
	}
	tables.Set(p.Address().String(), &table{})
}

// Roll throws one die. Call the number right to extend your streak.
func Roll(cur realm, guess int) int {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	t := mustTable(player)
	if guess < 1 || guess > 6 {
		panic("call a number from 1 to 6")
	}
	r := Face(player, t.nonce)
	t.nonce++
	t.lastHeight = runtime.ChainHeight()
	if r == guess {
		t.streak++
		if t.streak > t.best {
			t.best = t.streak
		}
	} else {
		t.streak = 0
	}
	return r
}

// Face is the die for player's nonce-th roll in the current block. The dice
// are "loaded" by nothing more than the clock and the block counter.
func Face(player address, nonce int) int {
	seed := strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + strconv.FormatInt(time.Now().Unix(), 10) + "|" +
		player.String() + "|" + strconv.Itoa(nonce)
	h := sha256.Sum256([]byte(seed))
	return int(h[0]%6) + 1
}

// Check reports the heist once the player has called Streak rolls in a row.
func Check(cur realm) string {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	if mustTable(player).best < Streak {
		return "Lady Luck shrugs. Best streak: " + strconv.Itoa(mustTable(player).best) + "."
	}
	hub.ReportSolved(cross(cur), player.String())
	return "Five for five. The dice-master checks the dice, then checks you."
}

// Nonce returns how many rolls player has thrown.
func Nonce(player address) int { return mustTable(player).nonce }

// Best returns player's best streak.
func Best(player address) int { return mustTable(player).best }

func mustTable(player address) *table {
	v := tables.Get(player.String())
	if v == nil {
		panic("no table for " + player.String() + ": call Instance first")
	}
	return v.(*table)
}
