// Package darts is Tavern Darts, the demo game for Proctor's session keys (PRD §8.3).
//
// Each throw costs 1 TAB, pulled from the player's allowance to this realm. A player approves
// the game once, starts a session scoped to this realm, and then every throw is signed by the
// session key with no wallet popup. The game uses every guard feature:
//
//   - RequireScopedTo: only sessions scoped to this realm may throw (broad ones are refused).
//   - RateLimit: at most 30 throws per session per minute.
//   - Budget: at most 10 TAB per session per hour. The chain's spend limit covers GNOT only.
//   - MasterOnly: CashOut needs the master key, so a stolen session cannot cash out.
//
// Scoring is deterministic and predictable by design: the wobble comes from
// sha256(player, throw count, block height). This shows session UX; it is not a fair-odds
// game, and TAB has no value.
package darts

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"strings"

	"gno.land/p/g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp/proctor/guard/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp/proctor/tab/v1"
)

const (
	ThrowCost       = tab.Unit // 1 TAB
	MaxAim          = 100      // aim coordinates run from -MaxAim to MaxAim; the board is centred on 0,0
	Asset           = "TAB"    // the budget's asset name
	ThrowsPerMinute = 30
	TabPerHour      = 10

	ErrAim     = "darts: aim must be between -100 and 100"
	ErrNoFunds = "darts: nothing to cash out"
)

var (
	budget = guard.NewBudget(TabPerHour*ThrowCost, 3600)
	rate   = guard.NewRateLimit(ThrowsPerMinute, 60)

	house     address         // this realm's address: players approve it, and it holds the TAB
	owed      = avl.NewTree() // player -> int64 TAB credited and not yet cashed out
	totalOwed int64
	scores    = avl.NewTree() // player -> *Score
)

func init(cur realm) {
	house = cur.Address()
}

// Score is one player's record.
type Score struct {
	Player address
	Throws int
	Points int
	Best   int
	Last   int
}

// Throw aims at (aimX, aimY) and costs 1 TAB. Players approve this realm (HouseAddress) for
// TAB first. Session-friendly: this is the call a session key makes.
func Throw(cur realm, aimX, aimY int) {
	if aimX < -MaxAim || aimX > MaxAim || aimY < -MaxAim || aimY > MaxAim {
		panic(ErrAim)
	}
	guard.RequireScopedTo(cur.PkgPath())
	rate.Hit()
	budget.Spend(Asset, ThrowCost)

	// For a session, the previous realm is the master account: the player.
	player := cur.Previous().Address()
	tab.TransferFrom(cross(cur), player, house, ThrowCost)

	s := scoreOf(player)
	points, payout := land(player, s.Throws, runtime.ChainHeight(), aimX, aimY)
	credited := credit(player, payout)

	s.Throws++
	s.Points += points
	s.Last = points
	if points > s.Best {
		s.Best = points
	}
	scores.Set(player.String(), &s)

	sess := guard.Current()
	chain.Emit("Throw",
		"player", player.String(),
		"session", sess.Key.String(),
		"points", strconv.Itoa(points),
		"credited", strconv.FormatInt(credited, 10),
		"budget_left", strconv.FormatInt(budget.Remaining(sess.Key, Asset), 10),
	)
}

// CashOut sends the caller everything the game owes them. Master key only: a session's
// attempt is refused with guard.ErrMasterOnly.
func CashOut(cur realm) {
	guard.MasterOnly()
	player := cur.Previous().Address()
	v := owed.Get(player.String())
	if v == nil {
		panic(ErrNoFunds)
	}
	amount := v.(int64)
	owed.Remove(player.String())
	totalOwed -= amount
	tab.Transfer(cross(cur), player, amount)
	chain.Emit("CashOut", "player", player.String(), "amount", strconv.FormatInt(amount, 10))
}

// land scores a throw. The wobble moves the dart up to 15 units each way.
func land(player address, n int, height int64, aimX, aimY int) (points int, payout int64) {
	h := sha256.Sum256([]byte(player.String() + "|" + strconv.Itoa(n) + "|" + strconv.FormatInt(height, 10)))
	x := aimX + int(h[0]%31) - 15
	y := aimY + int(h[1]%31) - 15
	d2 := x*x + y*y
	switch {
	case d2 <= 5*5: // bullseye
		return 50, 2 * ThrowCost
	case d2 <= 15*15: // inner ring
		return 25, ThrowCost
	case d2 <= 60*60:
		return 10, ThrowCost / 2
	case d2 <= MaxAim*MaxAim:
		return 5, 0
	}
	return 0, 0
}

// credit adds a payout to what the game owes the player, capped at the TAB the house holds
// beyond what it already owes, so the game can always pay out. It returns what was credited.
func credit(player address, payout int64) int64 {
	free := tab.BalanceOf(house) - totalOwed
	if payout > free {
		payout = free
	}
	if payout <= 0 {
		return 0
	}
	totalOwed += payout
	owed.Set(player.String(), Owed(player)+payout)
	return payout
}

func scoreOf(player address) Score {
	if v := scores.Get(player.String()); v != nil {
		return *(v.(*Score))
	}
	return Score{Player: player}
}

// HouseAddress is the address players approve for TAB.
func HouseAddress() address { return house }

// Owed is the TAB the game owes player, in base units.
func Owed(player address) int64 {
	if v := owed.Get(player.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// ScoreOf is player's record.
func ScoreOf(player address) Score { return scoreOf(player) }

// BudgetLeft is the TAB a session can still spend this hour, in base units.
func BudgetLeft(sessionKey address) int64 { return budget.Remaining(sessionKey, Asset) }

// ThrowsLeft is how many throws a session has left this minute.
func ThrowsLeft(sessionKey address) int { return rate.Left(sessionKey) }

// Leaderboard returns players by points, best first.
func Leaderboard(offset, limit int) []Score {
	all := make([]Score, 0, scores.Size())
	scores.Iterate("", "", func(_ string, v any) bool {
		all = append(all, *(v.(*Score)))
		return false
	})
	return page(rank(all), offset, limit)
}

// rank sorts by points, then best throw, then fewer throws (insertion sort: small lists).
func rank(s []Score) []Score {
	for i := 1; i < len(s); i++ {
		for j := i; j > 0 && ahead(s[j], s[j-1]); j-- {
			s[j], s[j-1] = s[j-1], s[j]
		}
	}
	return s
}

func ahead(a, b Score) bool {
	if a.Points != b.Points {
		return a.Points > b.Points
	}
	if a.Best != b.Best {
		return a.Best > b.Best
	}
	return a.Throws < b.Throws
}

func page(s []Score, offset, limit int) []Score {
	if offset < 0 || offset >= len(s) || limit <= 0 {
		return []Score{}
	}
	end := offset + limit
	if end > len(s) {
		end = len(s)
	}
	return s[offset:end]
}

// Render: "" for the board, "u/<address>" for one player.
func Render(path string) string {
	if strings.HasPrefix(path, "u/") {
		player := address(strings.TrimPrefix(path, "u/"))
		if !player.IsValid() {
			return "Not a valid address.\n"
		}
		return renderPlayer(player)
	}
	var b strings.Builder
	b.WriteString("# Tavern Darts\n\n")
	b.WriteString("A demo of Proctor session keys: approve once, then throw without wallet popups. ")
	b.WriteString("Each throw costs 1 TAB. TAB has no value.\n\n")
	b.WriteString("- Approve `" + house.String() + "` for TAB, then call `Throw(aimX, aimY)` with values from -100 to 100.\n")
	b.WriteString("- Sessions: " + strconv.Itoa(ThrowsPerMinute) + " throws a minute and " +
		strconv.Itoa(TabPerHour) + " TAB an hour, at most. `CashOut` needs your master key.\n\n")
	b.WriteString("## Top 10\n\n")
	top := Leaderboard(0, 10)
	if len(top) == 0 {
		b.WriteString("No throws yet.\n")
		return b.String()
	}
	b.WriteString("| # | Player | Points | Best | Throws |\n|---|---|---|---|---|\n")
	for i, s := range top {
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + short(s.Player) + " | " +
			strconv.Itoa(s.Points) + " | " + strconv.Itoa(s.Best) + " | " + strconv.Itoa(s.Throws) + " |\n")
	}
	return b.String()
}

func renderPlayer(player address) string {
	s := scoreOf(player)
	return "# " + short(player) + "\n\n" +
		"- Throws: " + strconv.Itoa(s.Throws) + "\n" +
		"- Points: " + strconv.Itoa(s.Points) + " (best " + strconv.Itoa(s.Best) + ", last " + strconv.Itoa(s.Last) + ")\n" +
		"- Waiting to cash out: " + tab.Format(Owed(player)) + " TAB\n"
}

// short renders an address as g1abcd…wxyz. Only valid addresses reach it.
func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}
