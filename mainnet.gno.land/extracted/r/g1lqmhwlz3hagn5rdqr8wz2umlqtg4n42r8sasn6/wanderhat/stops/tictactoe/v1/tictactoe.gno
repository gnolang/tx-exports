// Package tictactoe is the Wanderhat checker for the "tictactoe" stop and its
// harder tasks: tic-tac-toe against XORealm's neural net that runs on chain.
//
// Record(gameID) counts one finished game of the signer's (each game once)
// and stamps every tictactoe stamp the signer has now earned. While the game
// is still running it does nothing, so the site can send it with every move
// in the same transaction: the move that ends the game also stamps.
// The game's owner is read from the app's own game page, so nobody can count
// someone else's game.
package tictactoe

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	app "gno.land/r/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/apps/tictactoe"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

// score is one player's finished games.
type score struct {
	Played, Draws, Wins int
}

type tier struct {
	key  string
	need func(r *score) bool
	ev   string
}

var tiers = []tier{
	{"tictactoe", func(r *score) bool { return r.Played >= 1 }, "finished a game against the on-chain AI"},
	{"tictactoe-2", func(r *score) bool { return r.Played >= 3 }, "finished 3 games against the on-chain AI"},
	{"tictactoe-3", func(r *score) bool { return r.Draws+r.Wins >= 1 }, "held the on-chain AI to a draw"},
	{"tictactoe-4", func(r *score) bool { return r.Wins >= 1 }, "beat the on-chain AI"},
}

var (
	counted = avl.NewTree() // game id -> true
	records = avl.NewTree() // address -> *score
)

// Record counts a finished game and stamps what it earned. It returns what
// happened, for the site to show.
func Record(cur realm, gameID int) string {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("record from your own wallet")
	}
	who := prev.Address()
	_, state, _ := app.Board(gameID) // panics for an unknown game
	if state == "your move" {
		return "game still running"
	}
	if ownerOf(gameID) != who.String() {
		panic("game " + strconv.Itoa(gameID) + " is not yours")
	}
	r := recordOf(who.String())
	k := strconv.Itoa(gameID)
	if !counted.Has(k) {
		counted.Set(k, true)
		r.Played++
		switch state {
		case "draw":
			r.Draws++
		case "you won":
			r.Wins++
		}
		records.Set(who.String(), r)
	}
	n := 0
	for _, t := range tiers {
		if t.need(r) && hearth.StopActive(t.key) && !hearth.HasStamp(who.String(), t.key) {
			hearth.Stamp(cross(cur), t.key, t.ev)
			n++
		}
	}
	return state + "; " + strconv.Itoa(n) + " new stamp(s)"
}

// ownerOf reads "Player <addr> (X)" from the app's page for the game.
func ownerOf(id int) string {
	page := app.Render("game/" + strconv.Itoa(id))
	i := strings.Index(page, "\nPlayer ")
	if i < 0 {
		return ""
	}
	rest := page[i+len("\nPlayer "):]
	j := strings.Index(rest, " (X)")
	if j < 0 {
		return ""
	}
	return rest[:j]
}

func recordOf(addr string) *score {
	if v := records.Get(addr); v != nil {
		return v.(*score)
	}
	return &score{}
}

// Ready reports whether the signer has finished at least one counted game.
func Ready(addr address) bool { return recordOf(addr.String()).Played >= 1 }

// StatsJSON gives a player's counted games: {"played":3,"draws":1,"wins":0}.
func StatsJSON(addr address) string {
	r := recordOf(addr.String())
	return `{"played":` + strconv.Itoa(r.Played) + `,"draws":` + strconv.Itoa(r.Draws) + `,"wins":` + strconv.Itoa(r.Wins) + `}`
}

func Render(path string) string {
	return "# Wanderhat stop: tic-tac-toe\n\nPlay [tic-tac-toe against an on-chain AI](/r/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/apps/tictactoe). " +
		"When a game ends, call `Record(gameID)` from the same wallet. Stamps: finish a game; finish 3; hold the AI to a draw; beat it.\n\n" +
		strconv.Itoa(counted.Size()) + " games counted for " + strconv.Itoa(records.Size()) + " player(s).\n"
}
