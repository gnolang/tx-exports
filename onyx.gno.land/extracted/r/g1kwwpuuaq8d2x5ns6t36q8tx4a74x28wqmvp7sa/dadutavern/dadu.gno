// Dadu Tavern — commit-reveal dice duel realm (Fase 2).
// Rules: two players commit SHA-256("value:secret"), then reveal;
// higher dice wins, tie is a draw (rematch). Commit-reveal is the
// randomness source because Gno has no on-chain RNG.
// NOTE (v1.8.0): plain strings for addresses, no std import; caller
// checks and coin escrow are wired at live testnet deploy time.
package dadutavern

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

type Duel struct {
	p1      string
	p2      string
	commit1 string
	commit2 string
	reveal1 int
	reveal2 int
	done    bool
	winner  string // "" until done; "draw" on tie
}

var (
	duels   map[int]Duel
	nextID  int
	wins    map[string]int
	players []string // first-seen order, for a stable leaderboard
)

// HashCommit is what a player computes off-chain before Commit.
func HashCommit(value int, secret string) string {
	sum := sha256.Sum256([]byte(strconv.Itoa(value) + ":" + secret))
	return hex.EncodeToString(sum[:])
}

// CreateDuel opens a duel between player p1 and opponent p2.
func CreateDuel(p1 string, p2 string) int {
	if duels == nil {
		duels = make(map[int]Duel)
	}
	if wins == nil {
		wins = make(map[string]int)
	}
	for _, p := range []string{p1, p2} {
		if _, seen := wins[p]; !seen {
			wins[p] = 0
			players = append(players, p)
		}
	}
	id := nextID
	nextID++
	duels[id] = Duel{p1: p1, p2: p2}
	return id
}

// Commit records a player's hash commitment for a duel.
func Commit(id int, player string, hash string) {
	d := duels[id]
	if d.done {
		panic("duel already finished")
	}
	if player == d.p1 {
		if d.commit1 != "" {
			panic("already committed")
		}
		d.commit1 = hash
	} else if player == d.p2 {
		if d.commit2 != "" {
			panic("already committed")
		}
		d.commit2 = hash
	} else {
		panic("not a player in this duel")
	}
	duels[id] = d
}

// Reveal opens a commitment; settles the duel once both revealed.
func Reveal(id int, player string, value int, secret string) {
	d := duels[id]
	if d.done {
		panic("duel already finished")
	}
	if d.commit1 == "" || d.commit2 == "" {
		panic("both players must commit before reveal")
	}
	if value < 1 || value > 6 {
		panic("dice value must be 1-6")
	}
	hash := HashCommit(value, secret)
	if player == d.p1 {
		if hash != d.commit1 {
			panic("reveal does not match commitment")
		}
		d.reveal1 = value
	} else if player == d.p2 {
		if hash != d.commit2 {
			panic("reveal does not match commitment")
		}
		d.reveal2 = value
	} else {
		panic("not a player in this duel")
	}
	if d.reveal1 != 0 && d.reveal2 != 0 {
		d.done = true
		if d.reveal1 > d.reveal2 {
			d.winner = d.p1
		} else if d.reveal2 > d.reveal1 {
			d.winner = d.p2
		} else {
			d.winner = "draw"
		}
		if d.winner != "draw" {
			wins[d.winner]++
		}
	}
	duels[id] = d
}

// Winner returns the duel result: "", a player address, or "draw".
func Winner(id int) string { return duels[id].winner }

// Wins returns a player's leaderboard score.
func Wins(player string) int { return wins[player] }

// Render is the realm's UI: gnoweb renders this as the tavern board.
func Render(path string) string {
	out := "# Dadu Tavern\n\nA commit-reveal dice duel on Gno.land. Duels open: " + strconv.Itoa(nextID) + ".\n\n## Leaderboard\n"
	for _, p := range players {
		out += "- " + p + ": " + strconv.Itoa(wins[p]) + " wins\n"
	}
	out += "\n## Duels\n"
	for id := 0; id < nextID; id++ {
		d := duels[id]
		out += "- #" + strconv.Itoa(id) + " " + d.p1 + " vs " + d.p2
		if d.done {
			out += " — " + strconv.Itoa(d.reveal1) + " vs " + strconv.Itoa(d.reveal2) + ", winner: " + d.winner
		}
		out += "\n"
	}
	return out
}
