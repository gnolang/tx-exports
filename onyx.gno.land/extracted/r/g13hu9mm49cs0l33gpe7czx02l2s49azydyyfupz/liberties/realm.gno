// Package liberties is the on-chain realm for Liberties: an area-scored,
// capture-based board game (the Go/Weiqi/Baduk family) played entirely
// through gno.land transactions, with open challenges, direct
// challenges, an Elo leaderboard, and a live SVG board rendered by
// gnoweb. The rules engine itself lives in the sibling pure package at
// gno.land/p/.../liberties, fully unit tested independent of chain state.
package liberties

import (
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"

	engine "gno.land/p/g13hu9mm49cs0l33gpe7czx02l2s49azydyyfupz/liberties"
)

// defaultKomi compensates Black's first-move advantage under area
// scoring. 7 is an odd integer so area-scored games can't tie.
const defaultKomi = 7

// minRating is a floor so the leaderboard's sort key (built by
// subtracting rating from a constant) never has to deal with a
// negative, sign-breaking number.
const minRating = 100

var (
	games   avl.Tree // id string -> *Match
	nextID  seqid.ID
	players avl.Tree // address string -> *PlayerStat
	ratings avl.Tree // sort key string -> address string, for the leaderboard
)

// Match wraps one engine.Game with the bookkeeping the realm needs that
// the pure rules engine deliberately doesn't know about.
type Match struct {
	ID        string
	Game      *engine.Game
	CreatedAt time.Time
}

// PlayerStat is a player's running Elo rating and record.
type PlayerStat struct {
	Rating int
	Wins   int
	Losses int
	Draws  int
}

func assertValidSize(size int) {
	if size != 9 && size != 13 {
		panic("liberties: board size must be 9 or 13")
	}
}

func callerString(cur realm) string {
	return cur.Previous().Address().String()
}

// OpenChallenge creates a game with the caller as Black and no opponent
// yet; anyone else can join with AcceptChallenge. Returns the game ID.
func OpenChallenge(cur realm, size int) string {
	assertValidSize(size)
	caller := callerString(cur)

	id := nextID.Next().String()
	g := engine.NewOpenGame(caller, size, defaultKomi)
	games.Set(id, &Match{ID: id, Game: g, CreatedAt: time.Now()})
	ensurePlayer(caller)
	return id
}

// ChallengePlayer creates an already-active game between the caller
// (Black) and a chosen opponent (White). Returns the game ID.
func ChallengePlayer(cur realm, opponent address, size int) string {
	assertValidSize(size)
	caller := callerString(cur)
	if opponent.String() == caller {
		panic("liberties: cannot challenge yourself")
	}

	id := nextID.Next().String()
	g := engine.NewDirectGame(caller, opponent.String(), size, defaultKomi)
	games.Set(id, &Match{ID: id, Game: g, CreatedAt: time.Now()})
	ensurePlayer(caller)
	ensurePlayer(opponent.String())
	return id
}

// AcceptChallenge seats the caller as White on an open game, activating it.
func AcceptChallenge(cur realm, id string) {
	caller := callerString(cur)
	m := mustMatch(id)
	if err := m.Game.Accept(caller); err != nil {
		panic(err.Error())
	}
	ensurePlayer(caller)
}

// Move plays a stone for the caller at (x, y) in game id.
func Move(cur realm, id string, x, y int) {
	caller := callerString(cur)
	m := mustMatch(id)
	wasActive := m.Game.Status == engine.StatusActive

	if err := m.Game.Move(caller, x, y); err != nil {
		panic(err.Error())
	}
	if wasActive && m.Game.Status == engine.StatusFinished {
		settle(m.Game)
	}
}

// Pass skips the caller's turn in game id. Two consecutive passes end
// the game and trigger scoring.
func Pass(cur realm, id string) {
	caller := callerString(cur)
	m := mustMatch(id)
	wasActive := m.Game.Status == engine.StatusActive

	if err := m.Game.Pass(caller); err != nil {
		panic(err.Error())
	}
	if wasActive && m.Game.Status == engine.StatusFinished {
		settle(m.Game)
	}
}

// Resign ends game id immediately in the caller's opponent's favor.
func Resign(cur realm, id string) {
	caller := callerString(cur)
	m := mustMatch(id)
	wasActive := m.Game.Status == engine.StatusActive

	if err := m.Game.Resign(caller); err != nil {
		panic(err.Error())
	}
	if wasActive && m.Game.Status == engine.StatusFinished {
		settle(m.Game)
	}
}

func mustMatch(id string) *Match {
	v := games.Get(id)
	if v == nil {
		panic("liberties: no such game id: " + id)
	}
	return v.(*Match)
}

// ensurePlayer makes sure addr has a PlayerStat, seeding it at
// StartingRating and indexing it for the leaderboard if it's new.
func ensurePlayer(addr string) *PlayerStat {
	if v := players.Get(addr); v != nil {
		return v.(*PlayerStat)
	}
	stat := &PlayerStat{Rating: engine.StartingRating}
	players.Set(addr, stat)
	ratings.Set(ratingKey(stat.Rating, addr), addr)
	return stat
}

// ratingKey builds a lexicographic sort key such that ascending
// iteration over the `ratings` tree visits players from the highest
// rating to the lowest.
func ratingKey(rating int, addr string) string {
	if rating < minRating {
		rating = minRating
	}
	return ufmt.Sprintf("%020d:%s", 10000000-rating, addr)
}

// settle updates both players' Elo ratings and win/loss/draw records
// after a finished game. Called exactly once per game, right as it
// transitions into StatusFinished.
func settle(g *engine.Game) {
	black := ensurePlayer(g.Black)
	white := ensurePlayer(g.White)

	score := engine.ScoreFor(g.Winner, g.Black)
	newBlack, newWhite := engine.UpdateElo(black.Rating, white.Rating, score)

	ratings.Remove(ratingKey(black.Rating, g.Black))
	ratings.Remove(ratingKey(white.Rating, g.White))
	ratings.Set(ratingKey(newBlack, g.Black), g.Black)
	ratings.Set(ratingKey(newWhite, g.White), g.White)

	black.Rating = newBlack
	white.Rating = newWhite

	switch score {
	case 1.0:
		black.Wins++
		white.Losses++
	case 0.0:
		black.Losses++
		white.Wins++
	default:
		black.Draws++
		white.Draws++
	}
}
