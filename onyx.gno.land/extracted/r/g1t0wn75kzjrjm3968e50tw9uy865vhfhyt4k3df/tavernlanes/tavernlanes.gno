// Package tavernlanes is a two-player duel that runs entirely on-chain.
//
// Each round both players secretly split 10 coins across three lanes
// (left, middle, right). They lock in a hidden commitment first and reveal
// afterwards, so nobody can peek at the other's move or change their own.
// Whoever wins more lanes wins the round. First to 3 round wins takes the duel.
package tavernlanes

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// CHANGE THIS to your real realm path before the final deploy,
// for example "/r/g1youraddress/tavernlanes". It is only used for page links.
const realmPath = "/r/g1t0wn75kzjrjm3968e50tw9uy865vhfhyt4k3df/tavernlanes"

const (
	totalCoins = 10
	winScore   = 3
	minSalt    = 8

	statusWaiting  = 0
	statusActive   = 1
	statusFinished = 2

	phaseCommit = 0
	phaseReveal = 1
)

type Game struct {
	ID      int
	P1      string
	P2      string
	Score1  int
	Score2  int
	Round   int
	Status  int
	Phase   int
	Winner  string
	Commit1 string
	Commit2 string
	Reveal1 bool
	Reveal2 bool
	A1      [3]int
	A2      [3]int
	Log     []string
}

type Entry struct {
	Addr   string
	Wins   int
	Losses int
}

var (
	games []*Game
	board []*Entry
)

func itoa(n int) string {
	return strconv.Itoa(n)
}

// ---------- Crossing functions (these change state) ----------

// CreateGame opens a new table and returns its id. You are player 1.
func CreateGame(cur realm) int {
	caller := cur.Previous().Address().String()
	g := &Game{ID: len(games), P1: caller, Round: 1, Status: statusWaiting, Phase: phaseCommit}
	games = append(games, g)
	return g.ID
}

// JoinGame sits you down as player 2 at an open table.
func JoinGame(cur realm, id int) {
	caller := cur.Previous().Address().String()
	g := mustGame(id)
	if g.Status != statusWaiting {
		panic("this table is not open")
	}
	if g.P1 == caller {
		panic("you cannot join your own table")
	}
	g.P2 = caller
	g.Status = statusActive
}

// Commit locks in your secret split without showing it.
// commitment = MakeCommit(left, middle, right, salt), 64 hex characters.
func Commit(cur realm, id int, commitment string) {
	caller := cur.Previous().Address().String()
	g := mustGame(id)
	if g.Status != statusActive {
		panic("this duel is not active")
	}
	if g.Phase != phaseCommit {
		panic("this round is already in the reveal phase")
	}
	if !validCommit(commitment) {
		panic("commitment must be 64 lowercase hex characters")
	}

	if caller == g.P1 {
		if g.Commit1 != "" {
			panic("you already locked in this round")
		}
		g.Commit1 = commitment
	} else if caller == g.P2 {
		if g.Commit2 != "" {
			panic("you already locked in this round")
		}
		g.Commit2 = commitment
	} else {
		panic("you are not in this duel")
	}

	if g.Commit1 != "" && g.Commit2 != "" {
		g.Phase = phaseReveal
	}
}

// Reveal shows your split and salt. They must match what you locked in.
func Reveal(cur realm, id int, left, middle, right int, salt string) {
	caller := cur.Previous().Address().String()
	g := mustGame(id)
	if g.Status != statusActive {
		panic("this duel is not active")
	}
	if g.Phase != phaseReveal {
		panic("both players must lock in before anyone reveals")
	}
	validateSplit(left, middle, right)
	if len(salt) < minSalt {
		panic("salt is too short")
	}
	got := MakeCommit(left, middle, right, salt)

	if caller == g.P1 {
		if g.Reveal1 {
			panic("you already revealed this round")
		}
		if got != g.Commit1 {
			panic("this does not match what you locked in")
		}
		g.A1 = [3]int{left, middle, right}
		g.Reveal1 = true
	} else if caller == g.P2 {
		if g.Reveal2 {
			panic("you already revealed this round")
		}
		if got != g.Commit2 {
			panic("this does not match what you locked in")
		}
		g.A2 = [3]int{left, middle, right}
		g.Reveal2 = true
	} else {
		panic("you are not in this duel")
	}

	if g.Reveal1 && g.Reveal2 {
		resolve(g)
	}
}

// ---------- Helpers players can call without sending a transaction ----------

// MakeCommit returns the commitment for a split and a salt.
// The text that gets hashed looks like "4,4,2:my-secret-salt".
func MakeCommit(left, middle, right int, salt string) string {
	msg := itoa(left) + "," + itoa(middle) + "," + itoa(right) + ":" + salt
	sum := sha256.Sum256([]byte(msg))
	return hex.EncodeToString(sum[:])
}

// ---------- Rules ----------

func validateSplit(left, middle, right int) {
	if left < 0 || middle < 0 || right < 0 {
		panic("lanes cannot be negative")
	}
	if left+middle+right != totalCoins {
		panic("your three lanes must add up to exactly 10")
	}
}

func validCommit(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

func resolve(g *Game) {
	w1, w2 := 0, 0
	for i := 0; i < 3; i++ {
		if g.A1[i] > g.A2[i] {
			w1++
		} else if g.A2[i] > g.A1[i] {
			w2++
		}
	}

	line := "Round " + itoa(g.Round) + ": player 1 played " +
		itoa(g.A1[0]) + "-" + itoa(g.A1[1]) + "-" + itoa(g.A1[2]) +
		", player 2 played " +
		itoa(g.A2[0]) + "-" + itoa(g.A2[1]) + "-" + itoa(g.A2[2]) + ". "
	if w1 > w2 {
		g.Score1++
		line += "Player 1 takes the round (" + itoa(w1) + " lanes to " + itoa(w2) + ")."
	} else if w2 > w1 {
		g.Score2++
		line += "Player 2 takes the round (" + itoa(w2) + " lanes to " + itoa(w1) + ")."
	} else {
		line += "A draw, nobody scores."
	}
	g.Log = append(g.Log, line)

	g.Commit1, g.Commit2 = "", ""
	g.Reveal1, g.Reveal2 = false, false
	g.A1, g.A2 = [3]int{}, [3]int{}
	g.Phase = phaseCommit
	g.Round++

	if g.Score1 >= winScore {
		finish(g, g.P1, g.P2)
	} else if g.Score2 >= winScore {
		finish(g, g.P2, g.P1)
	}
}

func finish(g *Game, winner, loser string) {
	g.Status = statusFinished
	g.Winner = winner
	entryFor(winner).Wins++
	entryFor(loser).Losses++
}

func entryFor(addr string) *Entry {
	for _, e := range board {
		if e.Addr == addr {
			return e
		}
	}
	e := &Entry{Addr: addr}
	board = append(board, e)
	return e
}

func mustGame(id int) *Game {
	if id < 0 || id >= len(games) {
		panic("no such table")
	}
	return games[id]
}

// ---------- Rendering (the web page shown by gnoweb) ----------

func short(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:6] + "..." + addr[len(addr)-4:]
}

func gameLink(id int) string {
	return "[Table #" + itoa(id) + "](" + realmPath + ":game/" + itoa(id) + ")"
}

func Render(path string) string {
	if strings.HasPrefix(path, "game/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "game/"))
		if err != nil || id < 0 || id >= len(games) {
			return "# The tavern has no such table\n\n[Back to the tavern](" + realmPath + ")\n"
		}
		return renderGame(games[id])
	}
	return renderHome()
}

func renderHome() string {
	out := "# Tavern Lanes\n\n"
	out += "*A duel of secret bets. Two players, three lanes, ten coins. Every rule is enforced on-chain.*\n\n"
	out += "## How to play\n\n"
	out += "1. Each round, secretly split **10 coins** across the **left, middle and right** lanes.\n"
	out += "2. Lock in your split with a hidden commitment. Nobody can see it or change it.\n"
	out += "3. When both players have locked in, both reveal.\n"
	out += "4. The higher number wins each lane. Win **2 or more lanes** to win the round.\n"
	out += "5. First to **" + itoa(winScore) + "** round wins takes the duel.\n\n"

	out += "## Open tables\n\n"
	openCount := 0
	for i := len(games) - 1; i >= 0; i-- {
		g := games[i]
		if g.Status == statusWaiting {
			out += "- " + gameLink(g.ID) + ", host " + short(g.P1) + " is waiting for an opponent\n"
			openCount++
		}
	}
	if openCount == 0 {
		out += "No open tables. Call `CreateGame` to pull up a chair.\n"
	}

	out += "\n## Recent duels\n\n"
	shown := 0
	for i := len(games) - 1; i >= 0 && shown < 10; i-- {
		g := games[i]
		if g.Status == statusWaiting {
			continue
		}
		state := "in progress"
		if g.Status == statusFinished {
			state = "won by " + short(g.Winner)
		}
		out += "- " + gameLink(g.ID) + ": " + short(g.P1) + " vs " + short(g.P2) +
			", " + itoa(g.Score1) + "-" + itoa(g.Score2) + ", " + state + "\n"
		shown++
	}
	if shown == 0 {
		out += "No duels yet.\n"
	}

	out += "\n## Hall of fame\n\n"
	if len(board) == 0 {
		out += "Nobody has won a duel yet.\n"
	} else {
		sorted := make([]*Entry, len(board))
		copy(sorted, board)
		for i := 0; i < len(sorted); i++ {
			for j := i + 1; j < len(sorted); j++ {
				if sorted[j].Wins > sorted[i].Wins {
					sorted[i], sorted[j] = sorted[j], sorted[i]
				}
			}
		}
		out += "| Player | Wins | Losses |\n|---|---|---|\n"
		for i, e := range sorted {
			if i >= 10 {
				break
			}
			out += "| " + short(e.Addr) + " | " + itoa(e.Wins) + " | " + itoa(e.Losses) + " |\n"
		}
	}
	return out
}

func mark(done bool) string {
	if done {
		return "locked in"
	}
	return "thinking"
}

func revealMark(done bool) string {
	if done {
		return "revealed"
	}
	return "not revealed yet"
}

func renderGame(g *Game) string {
	out := "# Table #" + itoa(g.ID) + "\n\n"
	out += "Player 1: `" + short(g.P1) + "`\n\n"
	if g.P2 == "" {
		out += "Player 2: *empty chair*\n\n"
	} else {
		out += "Player 2: `" + short(g.P2) + "`\n\n"
	}
	out += "## Score: " + itoa(g.Score1) + " - " + itoa(g.Score2) + "\n\n"

	switch g.Status {
	case statusWaiting:
		out += "Waiting for an opponent to call `JoinGame`.\n"
	case statusActive:
		out += "**Round " + itoa(g.Round) + ".** "
		if g.Phase == phaseCommit {
			out += "Betting is open. Player 1 is " + mark(g.Commit1 != "") +
				", player 2 is " + mark(g.Commit2 != "") + ".\n"
		} else {
			out += "Both bets are locked. Time to reveal. Player 1 has " + revealMark(g.Reveal1) +
				", player 2 has " + revealMark(g.Reveal2) + ".\n"
		}
	case statusFinished:
		out += "**Duel over. " + short(g.Winner) + " wins.**\n"
	}

	if len(g.Log) > 0 {
		out += "\n## Round by round\n\n"
		for _, line := range g.Log {
			out += "- " + line + "\n"
		}
	}
	out += "\n[Back to the tavern](" + realmPath + ")\n"
	return out
}