package suit

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Rock-paper-scissors vs. the house, played on-chain.
//
// The house pick is deterministic: it is derived from the current block
// height and the round number, so anyone can verify it. That also means
// it is predictable — this is a fun demo, not a betting game, and no
// money is at stake (testnet GNOT only, and playing is free).

const (
	Rock     = 0
	Paper    = 1
	Scissors = 2
)

// Score tracks one player's results.
type Score struct {
	Wins   int64
	Losses int64
	Draws  int64
}

var (
	rounds         int64
	totalWins      int64 // rounds a player won
	totalLosses    int64 // rounds the house won
	totalDraws     int64
	scores         = map[address]Score{}
	lastPlayer     address
	lastPlayerPick int
	lastHousePick  int
	lastResult     string
)

// choiceName returns the English name of a pick.
func choiceName(c int) string {
	switch c {
	case Rock:
		return "rock"
	case Paper:
		return "paper"
	case Scissors:
		return "scissors"
	default:
		return "unknown"
	}
}

// parseChoice parses a player pick. Accepts "rock", "paper", "scissors"
// (case-insensitive) and the shortcuts "r", "p", "s".
func parseChoice(s string) (int, bool) {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "rock", "r":
		return Rock, true
	case "paper", "p":
		return Paper, true
	case "scissors", "s":
		return Scissors, true
	default:
		return 0, false
	}
}

// housePick derives the house pick from the block height and the round
// number. Deterministic and verifiable — and therefore predictable.
// Do not use this where unpredictable randomness is required.
func housePick(round int64, height int64) int {
	return int((height + round) % 3)
}

// outcome returns "win", "lose", or "draw" from the player's view.
func outcome(player int, house int) string {
	if player == house {
		return "draw"
	}
	if (player == Rock && house == Scissors) ||
		(player == Paper && house == Rock) ||
		(player == Scissors && house == Paper) {
		return "win"
	}
	return "lose"
}

// Play plays one round against the house. choice must be "rock",
// "paper", or "scissors". The result is recorded on-chain, both in the
// global scoreboard and in the caller's personal score.
func Play(cur realm, choice string) string {
	if !cur.Previous().IsUserCall() {
		panic("Play must be called directly by a user")
	}
	pick, ok := parseChoice(choice)
	if !ok {
		panic("invalid choice: use rock, paper, or scissors")
	}
	player := unsafe.OriginCaller()
	house := housePick(rounds, runtime.ChainHeight())
	result := outcome(pick, house)
	rounds++
	switch result {
	case "win":
		totalWins++
	case "lose":
		totalLosses++
	default:
		totalDraws++
	}
	s := scores[player]
	switch result {
	case "win":
		s.Wins++
	case "lose":
		s.Losses++
	default:
		s.Draws++
	}
	scores[player] = s
	lastPlayer = player
	lastPlayerPick = pick
	lastHousePick = house
	lastResult = result
	return "Round " + strconv.FormatInt(rounds, 10) + ": you played " +
		choiceName(pick) + ", house played " + choiceName(house) +
		" — " + result + "!"
}

// ScoreOf returns a player's recorded score as a readable summary.
func ScoreOf(player address) string {
	s := scores[player]
	return "Wins: " + strconv.FormatInt(s.Wins, 10) +
		" | Losses: " + strconv.FormatInt(s.Losses, 10) +
		" | Draws: " + strconv.FormatInt(s.Draws, 10)
}

// Stats returns the global scoreboard.
func Stats() string {
	return "Rounds: " + strconv.FormatInt(rounds, 10) +
		" | Players won: " + strconv.FormatInt(totalWins, 10) +
		" | House won: " + strconv.FormatInt(totalLosses, 10) +
		" | Draws: " + strconv.FormatInt(totalDraws, 10)
}

// LastRound returns a summary of the most recent round.
func LastRound() string {
	if rounds == 0 {
		return "No rounds played yet."
	}
	return "Round " + strconv.FormatInt(rounds, 10) + ": " +
		string(lastPlayer) + " played " + choiceName(lastPlayerPick) +
		", house played " + choiceName(lastHousePick) +
		" — " + lastResult + "."
}

// Render shows the game page (used by gnoweb).
func Render(_ string) string {
	out := "# Rock-Paper-Scissors vs. the House\n\n" +
		"Play on-chain: call `Play(\"rock\")`, `Play(\"paper\")`, or `Play(\"scissors\")`.\n\n" +
		"## Scoreboard\n\n" + Stats() + "\n\n" +
		"## Last round\n\n" + LastRound() + "\n\n" +
		"The house pick is deterministic (block height + round number) — " +
		"verifiable, and predictable by design. A fun demo, not a betting game.\n"
	return out
}
