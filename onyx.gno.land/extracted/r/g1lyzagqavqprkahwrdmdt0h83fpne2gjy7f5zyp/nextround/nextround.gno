// Package nextround settles the oldest argument in any tavern: who buys the
// next round. Friends at a table each lock in a secret, then reveal it. The
// realm mixes the secrets and names one person. Nobody, including whoever
// opened the table, can steer the result, and going quiet to dodge a bad
// result picks you instead.
package nextround

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1lyzagqavqprkahwrdmdt0h83fpne2gjy7f5zyp/fairpick"
	"gno.land/p/nt/avl/v0"
)

// Table is one round to be decided.
type Table struct {
	ID          int
	Title       string
	Host        address
	OpenedAt    int64
	CommitUntil int64 // after this height anyone may close commitments
	Guests      []address // who may sit down; empty means anyone
	Abandoned   bool
	Draw        *fairpick.Draw
}

// Tab is one drinker's history.
type Tab struct {
	Played int
	Bought int
	Dodged int // picked because they never revealed
}

const (
	maxTitle     = 60
	maxOpen      = 50
	maxPerHost   = 3
	minBlocks    = 1
	maxBlocks    = 100000
	recentToShow = 10
)

var (
	tables  avl.Tree // strconv id -> *Table
	tabs    avl.Tree // address string -> *Tab
	nextID  = 1
	settled []int // ids, newest last
	open    int   // tables not yet settled or abandoned
	hostOpen = map[string]int{}
)

func mustTable(id int) *Table {
	v := tables.Get(strconv.Itoa(id))
	if v == nil {
		panic("nextround: no table " + strconv.Itoa(id))
	}
	return v.(*Table)
}

func tabOf(addr address) *Tab {
	v := tabs.Get(addr.String())
	if v != nil {
		return v.(*Tab)
	}
	t := &Tab{}
	tabs.Set(addr.String(), t)
	return t
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Open starts a table. guests is a comma-separated list of the addresses
// allowed to sit down (the host included if they play). An empty list means
// open seating. Players have commitBlocks blocks to lock in a secret and then
// revealBlocks blocks to reveal it.
func Open(cur realm, title string, commitBlocks, revealBlocks int64, guests string) int {
	if len(title) == 0 || len(title) > maxTitle {
		panic("nextround: title must be 1-60 bytes")
	}
	if commitBlocks < minBlocks || commitBlocks > maxBlocks || revealBlocks < minBlocks || revealBlocks > maxBlocks {
		panic("nextround: block windows must be between 1 and 100000")
	}
	if open >= maxOpen {
		panic("nextround: too many open tables, settle or abandon some first")
	}
	host := cur.Previous().Address()
	if hostOpen[host.String()] >= maxPerHost {
		panic("nextround: you already host 3 open tables")
	}
	list := parseGuests(guests)
	h := runtime.ChainHeight()
	t := &Table{
		ID:          nextID,
		Title:       title,
		Host:        host,
		OpenedAt:    h,
		CommitUntil: h + commitBlocks,
		Guests:      list,
		Draw:        fairpick.New(revealBlocks),
	}
	tables.Set(strconv.Itoa(nextID), t)
	nextID++
	open++
	hostOpen[host.String()]++
	return t.ID
}

// Commit locks in sha256(secret + your address) as hex. Compute it on your
// own machine; the secret itself never goes on chain until you reveal.
func Commit(cur realm, id int, commitment string) {
	t := mustTable(id)
	if runtime.ChainHeight() > t.CommitUntil {
		panic("nextround: commitments for this table are closed")
	}
	who := cur.Previous().Address()
	if len(t.Guests) > 0 && !t.invited(who) {
		panic("nextround: you are not on this table's guest list")
	}
	check(t.Draw.Commit(who, commitment))
}

// Close ends commitments. Before the commit window ends, only the host can
// close, and on a guest-list table only once every guest has committed.
// After the window anyone can close.
func Close(cur realm, id int) {
	t := mustTable(id)
	h := runtime.ChainHeight()
	if h <= t.CommitUntil {
		if cur.Previous().Address() != t.Host {
			panic("nextround: only the host can close before the commit window ends")
		}
		if len(t.Guests) > 0 && len(t.Draw.Players) < len(t.Guests) {
			panic("nextround: not every guest has committed yet")
		}
	}
	check(t.Draw.Close(h))
}

// Abandon ends a table that never got two players, once its commit window
// has passed. Anyone can call it, so empty tables cannot pile up.
func Abandon(cur realm, id int) {
	t := mustTable(id)
	if runtime.ChainHeight() <= t.CommitUntil {
		panic("nextround: the commit window is still open")
	}
	check(t.Draw.Abandon())
	t.Abandoned = true
	finish(t)
}

func finish(t *Table) {
	open--
	hostOpen[t.Host.String()]--
}

func (t *Table) invited(a address) bool {
	for _, g := range t.Guests {
		if g == a {
			return true
		}
	}
	return false
}

func parseGuests(s string) []address {
	var out []address
	for _, part := range strings.Split(s, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		a := address(part)
		if !a.IsValid() {
			panic("nextround: bad guest address " + part)
		}
		for _, g := range out {
			if g == a {
				panic("nextround: guest listed twice " + part)
			}
		}
		out = append(out, a)
	}
	if len(out) == 1 {
		panic("nextround: a guest list needs at least 2 addresses")
	}
	if len(out) > fairpick.MaxPlayers {
		panic("nextround: at most 24 guests")
	}
	return out
}

// Reveal publishes your secret. It must match your commitment.
func Reveal(cur realm, id int, secret string) {
	t := mustTable(id)
	check(t.Draw.Reveal(cur.Previous().Address(), secret, runtime.ChainHeight()))
}

// Settle names who buys. Anyone can call it once everyone has revealed or
// the reveal window has passed.
func Settle(cur realm, id int) address {
	t := mustTable(id)
	picked, err := t.Draw.Settle(runtime.ChainHeight())
	check(err)
	for _, p := range t.Draw.Players {
		tabOf(p.Addr).Played++
	}
	tb := tabOf(picked)
	tb.Bought++
	if t.Draw.PickedSilent {
		tb.Dodged++
	}
	settled = append(settled, id)
	finish(t)
	return picked
}

// Commitment is a read-only helper for tests and docs. Do not call it with
// a real secret over a public RPC: compute the hash locally instead.
func Commitment(secret string, addr address) string {
	return fairpick.CommitmentFor(secret, addr)
}

// Status returns the phase of a table as text.
func Status(id int) string {
	return mustTable(id).Draw.Phase.String()
}

// TabOf returns played, bought and dodged counts for an address.
func TabOf(addr address) (int, int, int) {
	v := tabs.Get(addr.String())
	if v == nil {
		return 0, 0, 0
	}
	t := v.(*Tab)
	return t.Played, t.Bought, t.Dodged
}




