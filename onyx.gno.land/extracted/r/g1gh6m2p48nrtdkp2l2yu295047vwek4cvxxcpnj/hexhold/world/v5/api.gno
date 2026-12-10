package world

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

// The functions below answer free queries (vm/qeval) in JSON, for clients.

// Status describes the season and its players.
func Status() string {
	s := current
	if s == nil {
		return `{"season":0,"starting":true,"players":[]}`
	}
	var b strings.Builder
	b.WriteString(`{"season":` + strconv.Itoa(s.number) + `,"scope":` + strconv.Quote(s.scope) +
		`,"start":` + strconv.FormatInt(s.start, 10) + `,"epochSeconds":` + strconv.FormatInt(s.length, 10) +
		`,"turns":` + strconv.Itoa(s.turns) + `,"open":` + strconv.Itoa(s.epoch()) +
		`,"resolved":` + strconv.Itoa(s.resolved) + `,"resolving":` + strconv.FormatBool(s.pending != nil) +
		`,"shield":` + strconv.Itoa(mapConfig.Shield) + `,"players":[`)
	for p := 1; p <= len(s.seats); p++ {
		pl := s.world.Player(p)
		if p > 1 {
			b.WriteString(",")
		}
		st := s.seats[p-1]
		b.WriteString(`{"player":` + strconv.Itoa(p) + `,"name":"` + s.name(p) + `","bot":` + strconv.FormatBool(st.bot()) +
			`,"address":"` + st.owner.String() + `","seen":` + strconv.FormatInt(st.seen, 10) + `,"hexes":` + strconv.Itoa(pl.Tiles) +
			`,"gold":` + strconv.Itoa(pl.Gold) + `,"income":` + strconv.Itoa(pl.Income) + `,"upkeep":` + strconv.Itoa(pl.Upkeep) +
			`,"score":` + strconv.Itoa(pl.Score) + `,"shield":` + strconv.Itoa(pl.Shield) + `,"broke":` + strconv.Itoa(s.broken(p)) + `}`)
	}
	b.WriteString("]," + s.diplomacyJSON() + "}")
	return b.String()
}

// diplomacyJSON lists treaties as [a,b,from,until], offers as [from,to] and
// breaches as [player,victim,turn]. A breach stays in the list after its seat
// changes hands; a player's "broke" counts only the current holder's.
func (s *season) diplomacyJSON() string {
	var b strings.Builder
	b.WriteString(`"treaties":[`)
	for i, tr := range s.treaties {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(ints(tr.A, tr.B, tr.From, tr.Until))
	}
	b.WriteString(`],"offers":[`)
	for i, o := range s.offers {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(ints(o.From, o.To))
	}
	b.WriteString(`],"breaches":[`)
	for i, br := range s.breaches {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(ints(br.Player, br.Victim, br.Turn))
	}
	b.WriteString("]")
	return b.String()
}

func ints(v ...int) string {
	out := "["
	for i, n := range v {
		if i > 0 {
			out += ","
		}
		out += strconv.Itoa(n)
	}
	return out + "]"
}

// State is the world's packed bytes in hex; the layout is documented in the
// engine (world.gno).
func State() string { return hex.EncodeToString(live().world.Bytes()) }

// Replay recomputes turn t and returns the world before it, its inputs, and
// every event in order.
func Replay(t int) string {
	s := current
	if s == nil {
		return `{"error":"no season has started yet"}`
	}
	i := s.find(t)
	if i < 0 || s.log[i].hash == "" {
		return `{"error":"turn not resolved"}`
	}
	before, after, events, err := s.replay(i)
	if err != nil {
		return `{"error":` + strconv.Quote(err.Error()) + `}`
	}
	input := s.log[i].input()
	var b strings.Builder
	b.WriteString(`{"turn":` + strconv.Itoa(t) + `,"hash":"` + after.Hash() + `","matches":` +
		strconv.FormatBool(after.Hash() == s.log[i].hash) + `,"seed":"` + hex.EncodeToString(input.Seed) + `","orders":{`)
	for k, po := range input.Orders {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(`"` + strconv.Itoa(po.Player) + `":"` + engine.FormatOrders(po.Orders) + `"`)
	}
	b.WriteString(`},"forfeits":[` + view.Ints(input.Forfeits) + `],"before":"` + hex.EncodeToString(before.Bytes()) + `","events":[`)
	for k, ev := range events {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(view.EventJSON(ev))
	}
	b.WriteString("]}")
	return b.String()
}
