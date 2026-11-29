package sandiwara

// This file holds the EXP ledger: what a finished game is worth to the seat that
// played it, and how that is read back.
//
// # EXP is a record, not a currency
//
// EXP is awarded once, at the single transition into DONE, and it is derived
// only from the transcript: what the seat actually did, and whether the dealer's
// reveal verified. It cannot be bought, sold, transferred, or redeemed for
// coins. It gates three cosmetic or capacity entitlements and nothing else.

import (
	"chain"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// EXP weights. The formula is deliberately small and legible:
//
//	base                 EXPComplete          for reaching DONE at all
//	+ per phase acted    EXPPerPhase          night, then vote
//	+ not disputed       EXPVerified          the dealer's reveal verified
//
// A seat that was Absent scores zero, and a disputed game scores zero for
// everybody: EXP measures completed, verifiably-fair games, and a game whose
// dealer cheated did not complete fairly. It does not measure skill, and the
// docs say so.
const (
	EXPComplete = 10
	EXPPerPhase = 5
	EXPVerified = 10

	// EXPNeededTitle is the EXP needed to set a display title on your seat.
	EXPNeededTitle = 30

	// EXPNeededCardBack is the EXP needed to choose a card back.
	EXPNeededCardBack = 60

	// EXPNeededCap is the EXP a dealer needs before opening a table larger
	// than MaxPlayersCeil.
	EXPNeededCap = 90

	// MaxPlayersCeilEXP is the hard ceiling on table size, reachable only
	// by a dealer who has finished clean games.
	MaxPlayersCeilEXP = 16
)

var (
	// expLedger maps a player address to their lifetime EXP.
	expLedger *avl.Tree
)

// expTree lazily creates the EXP ledger.
func expTree() *avl.Tree {
	if expLedger == nil {
		expLedger = avl.NewTree()
	}
	return expLedger
}

// seatEXP is the EXP one seat earned in one finished game.
//
// It reads the transcript and nothing else: whether the seat opened its night
// commitment, whether it opened its vote, whether it was marked absent, and
// whether the dealer's reveal verified. Two calls on the same game return the
// same number, which is what lets the ledger be audited from the pages.
func seatEXP(g *Game, i int) int {
	s := &g.Seats[i]
	if g.Disputed || s.IsAbsent() {
		return 0
	}
	n := EXPComplete
	if s.HasRevealed(PhaseNight) {
		n += EXPPerPhase
	}
	if s.HasRevealed(PhaseVote) {
		n += EXPPerPhase
	}
	return n + EXPVerified
}

// addEXP credits EXP to one address.
func addEXP(addr address, n int) {
	if n <= 0 {
		return
	}
	t := expTree()
	key := addr.String()
	cur := 0
	if v := t.Get(key); v != nil {
		cur = v.(int)
	}
	t.Set(key, cur+n)
}

// EXP returns a player's lifetime EXP.
//
// It is a read: no coins move, and there is nothing to redeem it for. EXP is
// spent only on the entitlements in perks.gno, which are capacity and cosmetics.
//
// The nil check matters. Render runs as a query on a read-only store, and a
// lazy "create the tree if it is missing" on this path would be a write inside
// a query. Reading a missing ledger as zero is both correct and safe.
func EXP(addr address) int {
	if expLedger == nil {
		return 0
	}
	v := expLedger.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

// expRow is one line of the leaderboard.
type expRow struct {
	Addr string
	EXP  int
}

// expTop returns the highest-ranked rows of the EXP ledger, and the number of
// addresses the ledger holds.
//
// It is a bounded selection, not a full sort. The ledger is keyed by address, so
// its iteration order is alphabetical and meaningless as a ranking: every read
// must look at every row once, and no arrangement of the tree avoids that. What
// a read does *not* have to do is allocate a row per address and sort the lot.
// Both callers want a page — the markdown leaderboard shows 25, the JSON API 50 —
// so answering "who is first" should cost O(limit) memory, not O(players).
//
// The kept rows stay in rank order as they are found, so the result is exactly
// what sorting everything and slicing would produce: highest EXP first, ties
// broken by address ascending. That equivalence is what lets the tests keep
// comparing the JSON against expRows.
//
// A limit <= 0 means no cap, which is what expRows uses.
func expTop(limit int) ([]expRow, int) {
	if expLedger == nil {
		return nil, 0
	}

	var rows []expRow
	total := 0

	expLedger.Iterate("", "", func(key string, value any) bool {
		total++
		row := expRow{Addr: key, EXP: value.(int)}

		// A full page whose last row already outranks this one cannot change:
		// keep counting (the caller reports the total) and skip the insertion.
		if limit > 0 && len(rows) == limit && !ranksBefore(row, rows[len(rows)-1]) {
			return false
		}

		// Binary search for the insertion point, keeping the page ranked.
		lo, hi := 0, len(rows)
		for lo < hi {
			mid := lo + (hi-lo)/2
			if ranksBefore(row, rows[mid]) {
				hi = mid
			} else {
				lo = mid + 1
			}
		}
		rows = append(rows, expRow{})
		copy(rows[lo+1:], rows[lo:])
		rows[lo] = row

		if limit > 0 && len(rows) > limit {
			rows = rows[:limit]
		}
		return false
	})

	return rows, total
}

// ranksBefore reports whether a outranks b: higher EXP first, ties broken by
// address so the order is total and the page is byte-stable.
func ranksBefore(a, b expRow) bool {
	if a.EXP != b.EXP {
		return a.EXP > b.EXP
	}
	return a.Addr < b.Addr
}

// expRows returns every row, highest first.
//
// It exists for callers that genuinely need the whole ledger — the tests that
// compare the JSON against it — and is expTop with no cap.
func expRows() []expRow {
	rows, _ := expTop(0)
	return rows
}

// awardEXP credits every seat once, at the transition into DONE.
func awardEXP(g *Game) {
	for i := range g.Seats {
		s := &g.Seats[i]
		n := seatEXP(g, i)
		if n <= 0 {
			continue
		}
		addEXP(s.Addr, n)
		s.EXPEarned = n
		logf(g, "seat %d earned %d EXP", i, n)

		chain.Emit("EXPAwarded",
			"gameID", ufmt.Sprintf("%d", g.ID),
			"seat", ufmt.Sprintf("%d", i),
			"player", s.Addr.String(),
			"exp", ufmt.Sprintf("%d", n),
		)
	}
}
