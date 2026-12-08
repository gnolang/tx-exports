package world

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v1"
)

// The functions below answer free queries (vm/qeval) in JSON, for clients.

// Status describes the season and its players.
func Status() string {
	s := current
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
		b.WriteString(`{"address":"` + s.seats[p-1].String() + `","hexes":` + strconv.Itoa(pl.Tiles) +
			`,"gold":` + strconv.Itoa(pl.Gold) + `,"income":` + strconv.Itoa(pl.Income) + `,"upkeep":` + strconv.Itoa(pl.Upkeep) +
			`,"score":` + strconv.Itoa(pl.Score) + `,"shield":` + strconv.Itoa(pl.Shield) + `}`)
	}
	b.WriteString("]}")
	return b.String()
}

// State is the world's packed bytes in hex; the layout is documented in the
// engine (world.gno).
func State() string { return hex.EncodeToString(current.world.Bytes()) }

// Replay recomputes turn t and returns the world before it, its inputs, and
// every event in order.
func Replay(t int) string {
	s := current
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
	b.WriteString(`},"forfeits":[` + ints(input.Forfeits) + `],"before":"` + hex.EncodeToString(before.Bytes()) + `","events":[`)
	for k, ev := range events {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(eventJSON(ev))
	}
	b.WriteString("]}")
	return b.String()
}

func eventJSON(ev engine.Event) string {
	out := `{"kind":` + strconv.Itoa(ev.Kind) + `,"player":` + strconv.Itoa(ev.Player) + `,"prev":` + strconv.Itoa(ev.Prev) +
		`,"tile":` + strconv.Itoa(ev.Tile) + `,"from":` + strconv.Itoa(ev.From) + `,"units":[` + ints(ev.Units[:]) +
		`],"building":` + strconv.Itoa(ev.Building) + `,"gold":` + strconv.Itoa(ev.Gold) + `,"order":` + strconv.Itoa(ev.Order)
	if ev.Reason != "" {
		out += `,"reason":` + strconv.Quote(ev.Reason)
	}
	if len(ev.Sides) > 0 {
		out += `,"sides":[`
		for k, side := range ev.Sides {
			if k > 0 {
				out += ","
			}
			out += `{"player":` + strconv.Itoa(side.Player) + `,"defending":` + strconv.FormatBool(side.Defending) +
				`,"before":[` + ints(side.Before[:]) + `],"after":[` + ints(side.After[:]) +
				`],"power":` + strconv.Itoa(side.Power) + `,"luck":` + strconv.Itoa(side.Luck) + `}`
		}
		out += "]"
	}
	return out + "}"
}

func ints(v []int) string {
	parts := make([]string, len(v))
	for i, n := range v {
		parts[i] = strconv.Itoa(n)
	}
	return strings.Join(parts, ",")
}
