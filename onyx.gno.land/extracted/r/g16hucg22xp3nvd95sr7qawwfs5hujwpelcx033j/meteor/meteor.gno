// METEOR RUSH leaderboard realm (Gno.land, Onyx testnet).
//
// Stores the all-time top 10 and one top 10 per daily challenge day.
// SubmitScore takes a run's score, character and day id; only a
// player's best score is kept on each board, so re-submitting the same
// run (or a worse one) changes nothing.
//
// HONEST LIMITS (Phase 4): scores are client-reported. The frontend
// sends its own best run and nothing on chain proves the run happened.
// Do not treat these boards as cheat-proof. Phase 5 binds submissions
// to the tx caller and adds replay protection; until then this board is
// a public scoreboard, not a verified result.
//
// Package path is set at deploy time (gno.land/r/<deploy-address>/meteor).
package meteor

import (
	"strconv"
	"strings"
)

const (
	maxBoard = 10
	maxScore = 1000000
)

// scoreEntry is one run on a board.
type scoreEntry struct {
	Player    string
	Score     int
	Character string
	DayID     string // "" for classic runs, "METEOR-YYYY-MM-DD" for daily
}

var (
	top   []scoreEntry
	daily map[string][]scoreEntry
)

func init() {
	daily = make(map[string][]scoreEntry)
}

// validCharacter reports whether c is one of the three playable characters.
func validCharacter(c string) bool {
	return c == "astra" || c == "raven" || c == "zero"
}

// validDayID reports whether d is empty (classic) or a daily id
// ("METEOR-2026-11-30").
func validDayID(d string) bool {
	if d == "" {
		return true
	}
	if len(d) != 17 || !strings.HasPrefix(d, "METEOR-") {
		return false
	}
	for i, c := range d[7:] {
		if i == 4 || i == 7 {
			if c != '-' {
				return false
			}
		} else if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

// upsert keeps only a player's best score on a board, sorted best
// first and capped at maxBoard entries.
func upsert(board []scoreEntry, e scoreEntry) []scoreEntry {
	for i, old := range board {
		if old.Player == e.Player {
			if e.Score <= old.Score {
				return board // already have this or better
			}
			board[i] = e
			return sortBoard(board)
		}
	}
	board = append(board, e)
	return sortBoard(board)
}

// sortBoard orders best first and trims to maxBoard entries.
func sortBoard(board []scoreEntry) []scoreEntry {
	for i := 1; i < len(board); i++ {
		for j := i; j > 0 && board[j].Score > board[j-1].Score; j-- {
			board[j], board[j-1] = board[j-1], board[j]
		}
	}
	if len(board) > maxBoard {
		board = board[:maxBoard]
	}
	return board
}

// SubmitScore records a run. player is the caller's address as a
// string (the frontend passes its wallet address once wallets exist;
// until then it passes the local player tag). dayID is "" for a
// classic run or "METEOR-YYYY-MM-DD" for a daily run.
func SubmitScore(player string, score int, character string, dayID string) {
	if player == "" || len(player) > 64 {
		panic("invalid player")
	}
	if score <= 0 || score > maxScore {
		panic("invalid score")
	}
	if !validCharacter(character) {
		panic("invalid character")
	}
	if !validDayID(dayID) {
		panic("invalid day id")
	}
	if dayID == "" {
		top = upsert(top, scoreEntry{player, score, character, ""})
		return
	}
	board := daily[dayID]
	daily[dayID] = upsert(board, scoreEntry{player, score, character, dayID})
}

// GetTop returns the all-time top 10 (best first).
func GetTop() []scoreEntry {
	return top
}

// GetDaily returns the top 10 for one daily challenge day (best first).
func GetDaily(dayID string) []scoreEntry {
	return daily[dayID]
}

// Render prints a board as plain text.
// "" -> all-time top 10; "daily/METEOR-YYYY-MM-DD" -> that day's top 10.
func Render(path string) string {
	if path == "" {
		return renderBoard("Meteor Rush leaderboard", top)
	}
	if strings.HasPrefix(path, "daily/") {
		dayID := path[len("daily/"):]
		if !validDayID(dayID) {
			return "bad day id, use METEOR-YYYY-MM-DD"
		}
		return renderBoard("Daily board "+dayID, daily[dayID])
	}
	return "Meteor Rush leaderboard\n\nPaths:\n  (empty) all-time top 10\n  daily/METEOR-YYYY-MM-DD that day's top 10"
}

func renderBoard(title string, board []scoreEntry) string {
	out := title + "\n"
	if len(board) == 0 {
		return out + "No runs yet. Be the first.\n"
	}
	for i, e := range board {
		out += strconv.Itoa(i+1) + ". " + e.Player + " " + strconv.Itoa(e.Score) + " " + e.Character + "\n"
	}
	return out
}
