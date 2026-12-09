// Package matchdaypool implements Matchday Pool, a football prediction
// pool on Gno.land.
//
// Friends stake ugnot on a match outcome (home win, draw, or away win).
// When the match creator settles the match with the final result, every
// bettor who picked the winning outcome splits the whole pot pro-rata by
// stake. If nobody picked the winning outcome, every bettor is refunded
// their own stake in full.
//
// v1 scope (deliberately small):
//   - Anyone may create a match. Only the match creator may settle it.
//   - Stakes are ugnot only, sent with the PlaceBet transaction.
//   - Integer-division remainder ("dust") from pro-rata payouts is left
//     in the realm. It is never more than a few ugnot per settlement.
//   - No oracle: the creator reports the result, so v1 pools are between
//     friends who trust the creator to settle honestly.
package matchdaypool

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Outcomes for a match result or a bet.
const (
	OutcomeHome = 0 // home win
	OutcomeDraw = 1 // draw
	OutcomeAway = 2 // away win
)

// Match statuses.
const (
	StatusOpen    = 0 // accepting bets
	StatusClosed  = 1 // kickoff passed, no longer accepting bets
	StatusSettled = 2 // settled, payouts sent
)

// Bet is a single stake on one outcome of one match.
type Bet struct {
	Bettor  address
	Outcome int
	Amount  int64 // ugnot
}

// Match is one football match with its pool of bets.
type Match struct {
	ID      int
	Home    string
	Away    string
	Kickoff int64 // unix seconds (UTC)
	Creator address
	Status  int
	Result  int // -1 until settled, then OutcomeHome/Draw/Away
	Pot     int64 // total ugnot staked
	Bets    []Bet
}

// Realm state: every match ever created, and the next match id.
// Match ids start at 1 so "match 0" is never a real match.
var matches []Match
var nextMatchID = 1

// require panics with msg unless cond holds. A panic aborts the whole
// transaction, so no partial state change survives a failed call.
func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

// mustMatchIndex returns the slice index of the match with the given id,
// or panics if there is no such match.
func mustMatchIndex(id int) int {
	for i := range matches {
		if matches[i].ID == id {
			return i
		}
	}
	panic("match not found")
}

// validTeamName allows letters, digits, spaces and - . ' & (max 40 chars).
// Team names are rendered into markdown by Render, so characters that
// could break out of the rendered text (markdown/HTML syntax) are rejected
// here instead of trusting the output. Non-ASCII names are rejected in v1.
func validTeamName(name string) bool {
	if name == "" || len(name) > 40 {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == '-' || c == '.' || c == '\'' || c == '&'
		if !ok {
			return false
		}
	}
	return true
}

// CreateMatch records a new match and returns its id. Anyone may create
// a match in v1; the creator is recorded because only they may settle it.
func CreateMatch(cur realm, home, away string, kickoff int64) int {
	require(validTeamName(home), "invalid home team name")
	require(validTeamName(away), "invalid away team name")
	require(home != away, "teams must differ")
	require(kickoff > time.Now().Unix(), "kickoff must be in the future")

	m := Match{
		ID:      nextMatchID,
		Home:    home,
		Away:    away,
		Kickoff: kickoff,
		Creator: cur.Previous().Address(),
		Status:  StatusOpen,
		Result:  -1,
	}
	nextMatchID++
	matches = append(matches, m)
	return m.ID
}

// PlaceBet stakes the ugnot sent with this transaction on one outcome of
// a match. The stake is the ugnot in the transaction's send envelope.
//
// Only direct user calls are accepted: unsafe.OriginSend describes the
// send envelope of the whole call chain, so a bet placed through an
// intermediate realm could be a phantom payment (the intermediate realm
// may spend the envelope elsewhere). Requiring a user call follows the
// same guard used by the atomicswap example realm.
func PlaceBet(cur realm, matchID int, outcome int) {
	require(cur.Previous().IsUserCall(), "only direct user calls can place bets")

	idx := mustMatchIndex(matchID)
	m := matches[idx]
	require(m.Status == StatusOpen, "match is not open")
	require(time.Now().Unix() < m.Kickoff, "kickoff has passed")
	require(outcome >= OutcomeHome && outcome <= OutcomeAway, "invalid outcome")

	sent := unsafe.OriginSend()
	require(len(sent) == 1, "only ugnot accepted")
	stake := sent.AmountOf("ugnot")
	require(stake > 0, "stake must be positive ugnot")

	m.Bets = append(m.Bets, Bet{
		Bettor:  cur.Previous().Address(),
		Outcome: outcome,
		Amount:  stake,
	})
	m.Pot += stake
	matches[idx] = m
}

// SettleMatch closes a match with its final result and pays out the pot.
// Only the match creator may settle, only once, and only after kickoff.
//
//   - If anyone bet on the winning outcome, the winners split the whole
//     pot pro-rata by stake. Integer division remainder (at most a few
//     ugnot) stays in the realm.
//   - If nobody bet on the winning outcome, every bettor is refunded
//     their own stake in full.
func SettleMatch(cur realm, matchID int, result int) {
	idx := mustMatchIndex(matchID)
	m := matches[idx]

	require(cur.Previous().Address() == m.Creator, "only the match creator can settle")
	require(m.Status == StatusOpen, "match already settled")
	require(result >= OutcomeHome && result <= OutcomeAway, "invalid result")
	require(time.Now().Unix() >= m.Kickoff, "match has not kicked off yet")

	// Total staked on each outcome.
	var totals [3]int64
	for _, b := range m.Bets {
		totals[b.Outcome] += b.Amount
	}

	// RealmSend banker: spends from this realm's own balance, which is
	// where the bettors' stakes landed when they called PlaceBet.
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pkgAddr := cur.Address()

	if totals[result] > 0 {
		// Winners split the whole pot pro-rata by stake.
		for _, b := range m.Bets {
			if b.Outcome != result {
				continue
			}
			payout := b.Amount * m.Pot / totals[result]
			if payout > 0 {
				banker_.SendCoins(pkgAddr, b.Bettor, chain.Coins{{Denom: "ugnot", Amount: payout}})
			}
		}
	} else {
		// No winner on this outcome: refund every stake in full.
		for _, b := range m.Bets {
			banker_.SendCoins(pkgAddr, b.Bettor, chain.Coins{{Denom: "ugnot", Amount: b.Amount}})
		}
	}

	m.Status = StatusSettled
	m.Result = result
	matches[idx] = m
}

// GetMatch returns a copy of the match with the given id.
func GetMatch(id int) Match {
	return matches[mustMatchIndex(id)]
}

// MatchCount returns how many matches exist.
func MatchCount() int {
	return len(matches)
}

// outcomeText renders an outcome as plain English.
func outcomeText(outcome int) string {
	switch outcome {
	case OutcomeHome:
		return "home win"
	case OutcomeDraw:
		return "draw"
	case OutcomeAway:
		return "away win"
	default:
		return "—"
	}
}

// statusText renders a match status. A match whose kickoff has passed but
// which has not been settled yet reads as "closed": it takes no more bets
// even though its stored status is still open.
func statusText(m Match) string {
	if m.Status == StatusSettled {
		return "settled (" + outcomeText(m.Result) + ")"
	}
	if time.Now().Unix() >= m.Kickoff {
		return "closed"
	}
	return "open"
}

// formatKickoff renders a unix kickoff time as "YYYY-MM-DD HH:MM UTC".
func formatKickoff(unixSec int64) string {
	return time.Unix(unixSec, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// Render is the gnoweb view: the list of matches, or one match's detail
// when the path is "/<id>".
func Render(path string) string {
	if path != "" && path != "/" {
		idStr := strings.TrimPrefix(path, "/")
		if id, err := strconv.Atoi(idStr); err == nil {
			for i := range matches {
				if matches[i].ID == id {
					return renderMatchDetail(matches[i])
				}
			}
			return "Match not found."
		}
	}

	if len(matches) == 0 {
		return "# Matchday Pool\n\nNo matches yet. Create one with CreateMatch."
	}

	out := "# Matchday Pool\n\n"
	for i := range matches {
		m := matches[i]
		out += "- [" + strconv.Itoa(m.ID) + "] " + m.Home + " vs " + m.Away +
			" — kickoff " + formatKickoff(m.Kickoff) +
			" — " + statusText(m) +
			" — pot " + strconv.Itoa(int(m.Pot)) + "ugnot\n"
	}
	return out
}

// renderMatchDetail renders one match with its bets.
func renderMatchDetail(m Match) string {
	out := "# " + m.Home + " vs " + m.Away + "\n\n"
	out += "- Match: " + strconv.Itoa(m.ID) + "\n"
	out += "- Kickoff: " + formatKickoff(m.Kickoff) + "\n"
	out += "- Status: " + statusText(m) + "\n"
	out += "- Pot: " + strconv.Itoa(int(m.Pot)) + "ugnot\n"

	var totals [3]int64
	for _, b := range m.Bets {
		totals[b.Outcome] += b.Amount
	}
	out += "- Home win: " + strconv.Itoa(int(totals[OutcomeHome])) + "ugnot\n"
	out += "- Draw: " + strconv.Itoa(int(totals[OutcomeDraw])) + "ugnot\n"
	out += "- Away win: " + strconv.Itoa(int(totals[OutcomeAway])) + "ugnot\n"

	if len(m.Bets) > 0 {
		out += "\n## Bets\n\n"
		for _, b := range m.Bets {
			out += "- " + string(b.Bettor) + " — " + outcomeText(b.Outcome) +
				" — " + strconv.Itoa(int(b.Amount)) + "ugnot\n"
		}
	}
	return out
}
