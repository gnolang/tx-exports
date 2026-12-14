// Package lounge seats gno.land's Season 1 at tables of nine, one seat per persona.
//
// It keeps no list of who is who: it asks the yearbook realm. An address that signed Season 1 takes
// its persona's seat at the first table where that seat is free, so a table fills only when all nine
// personas show up, and the rarest decide how many tables there are. An address that signed the demo
// season stands at the bar.
package lounge

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"unicode/utf8"

	"gno.land/p/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/card/v0"
	"gno.land/p/nt/avl/v0"
	wrapped "gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

const (
	season  = "s1"
	demo    = "demo"
	seats   = 9   // at a table, one per persona
	maxLine = 140 // runes
)

// guest is an address that came in: at a table, or at the bar when table is 0.
type guest struct {
	addr   address
	prev   *guest // the one who came to the bar before
	line   string
	hidden bool // line hidden by the host
	table  int
}

// table is nine seats.
type table struct {
	seated map[string]string // persona → address
	full   int64             // the block its last seat was taken in; 0 until then
}

var (
	guests = avl.NewTree()    // address → *guest
	newest *guest             // the last to come to the bar; the others follow by guest.prev
	tables = avl.NewTree()    // key(n) → *table, from table 1
	taken  = map[string]int{} // persona → seats taken
	atBar  int
	full   int // tables
)

// Enter takes the caller's seat, or a place at the bar, with a line of up to 140 characters. Coming
// back changes the line; a guest at the bar who has since signed Season 1 gets a seat.
func Enter(cur realm, line string) {
	if !cur.Previous().IsUserCall() {
		panic("the lounge is for people: call it from a wallet")
	}
	if len(unsafe.OriginSend()) > 0 {
		panic("this realm takes no coins")
	}
	if utf8.RuneCountInString(line) > maxLine {
		panic("line is longer than 140 characters")
	}
	who := cur.Previous().Address()
	g := guestOf(who)
	if g != nil && g.table > 0 {
		g.line = line
		return
	}
	persona := wrapped.PersonaOf(season, who)
	seated := known(persona)
	if !seated && wrapped.PersonaOf(demo, who) == "" {
		panic("sign the yearbook first: https://realmwrapped.wookjin.cloud")
	}
	if g == nil {
		g = &guest{addr: who}
		guests.Set(who.String(), g)
		if !seated {
			g.prev, newest = newest, g
			atBar++
		}
	} else if seated {
		atBar-- // it keeps its link, and the bar's list passes over it
	}
	g.line = line
	if seated {
		g.sit(persona)
	}
}

// sit takes the persona's seat at the first table where it's free: since seats are never given up,
// the n-th guest with a persona sits at table n.
func (g *guest) sit(persona string) {
	taken[persona]++
	g.table = taken[persona]
	t := tableAt(g.table)
	if t == nil {
		t = &table{seated: map[string]string{}}
		tables.Set(key(g.table), t)
	}
	t.seated[persona] = g.addr.String()
	chain.Emit("Seated", "address", g.addr.String(), "persona", persona, "table", strconv.Itoa(g.table))
	if len(t.seated) == seats {
		t.full = runtime.ChainHeight()
		full++
		chain.Emit("TableFull", "table", strconv.Itoa(g.table))
	}
}

// Hide hides a guest's line, or shows it again. The yearbook's admin is the lounge's host.
func Hide(cur realm, addr address, hidden bool) {
	if cur.Previous().Address() != wrapped.Admin() {
		panic("host only")
	}
	g := guestOf(addr)
	if g == nil {
		panic("no such guest")
	}
	g.hidden = hidden
}

// TableOf is the table an address sits at, from 1; 0 at the bar or not here.
func TableOf(addr address) int {
	if g := guestOf(addr); g != nil {
		return g.table
	}
	return 0
}

// IsFull reports whether a table, from 1, has all nine personas.
func IsFull(n int) bool {
	t := tableAt(n)
	return t != nil && t.full > 0
}

// FullTables counts the tables with all nine personas.
func FullTables() int {
	return full
}

func known(persona string) bool {
	for _, id := range card.Personas() {
		if id == persona {
			return true
		}
	}
	return false
}

func tableAt(n int) *table {
	v := tables.Get(key(n))
	if v == nil {
		return nil
	}
	return v.(*table)
}

// key is a table's number, padded so that the tree keeps the tables in order.
func key(n int) string {
	s := "000000" + strconv.Itoa(n)
	return s[len(s)-6:]
}

func guestOf(addr address) *guest {
	v := guests.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*guest)
}
