// Package arena is Hexhold's quick mode: one person against three house bots
// on a small map, twelve turns, no waiting.
//
// A battle is its seed plus the person's orders for each turn. The pages
// rebuild it from those every time, so playing needs no wallet and no
// transaction: every turn is a free query. When the battle is over, one
// Record call stores it on chain as an official, numbered replay.
//
// The rules are the season world's: the same engine, the same house bot and
// the same pages for turns and fights.
package arena

import (
	"chain"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

// record is a finished battle kept on chain. Its turns are rebuilt from seed
// and moves when someone looks at them.
type record struct {
	id     int
	player address
	seed   string
	moves  string // as in a path, see joinMoves
	score  int
	rank   int
	hexes  int
	hash   string // of the final world
	at     int64  // unix seconds
}

var records []record

// Record stores a finished battle under the caller's name and returns its
// number. moves are the person's orders, one entry per turn, separated by
// "_", with "-" for a turn without orders: the same text as in the battle's
// link.
func Record(cur realm, seed, moves string) int {
	g, err := replay(seed, splitMoves(moves))
	if err != nil {
		panic(err.Error())
	}
	if !g.over() {
		panic("the battle is not over: play all " + strconv.Itoa(turns) + " turns first")
	}
	r := record{
		id:     len(records) + 1,
		player: cur.Previous().Address(),
		seed:   seed,
		moves:  joinMoves(g.moves),
		score:  g.world.Player(you).Score,
		rank:   g.rank(),
		hexes:  g.world.Player(you).Tiles,
		hash:   g.world.Hash(),
		at:     time.Now().Unix(),
	}
	records = append(records, r)
	chain.Emit("Recorded", "game", strconv.Itoa(r.id), "player", r.player.String(), "seed", seed,
		"score", strconv.Itoa(r.score), "rank", strconv.Itoa(r.rank))
	return r.id
}

// Simulate plays a battle and returns, in JSON, the last turn: the world
// before and after it, its events, where everyone stands, and the orders a
// bot would give the person next. Clients call it once per turn with a
// growing list of moves; it never changes anything.
func Simulate(seed, moves string) string {
	g, err := replay(seed, splitMoves(moves))
	if err != nil {
		return `{"error":` + strconv.Quote(err.Error()) + `}`
	}
	var b strings.Builder
	b.WriteString(`{"seed":` + strconv.Quote(seed) + `,"turn":` + strconv.Itoa(len(g.moves)) + `,"turns":` + strconv.Itoa(turns) +
		`,"over":` + strconv.FormatBool(g.over()) + `,"rank":` + strconv.Itoa(g.rank()) + `,"players":[`)
	for p := you; p <= 1+bots; p++ {
		pl := g.world.Player(p)
		if p > you {
			b.WriteString(",")
		}
		b.WriteString(`{"player":` + strconv.Itoa(p) + `,"hexes":` + strconv.Itoa(pl.Tiles) + `,"gold":` + strconv.Itoa(pl.Gold) +
			`,"score":` + strconv.Itoa(pl.Score) + `}`)
	}
	b.WriteString(`],"after":"` + hex.EncodeToString(g.world.Bytes()) + `"`)
	if g.before != nil {
		b.WriteString(`,"before":"` + hex.EncodeToString(g.before.Bytes()) + `"`)
	}
	b.WriteString(`,"events":[`)
	for k, ev := range g.events {
		if k > 0 {
			b.WriteString(",")
		}
		b.WriteString(view.EventJSON(ev))
	}
	b.WriteString(`]`)
	if !g.over() {
		b.WriteString(`,"suggest":` + strconv.Quote(g.suggest()))
	}
	b.WriteString("}")
	return b.String()
}

// daily is the seed everyone shares on a given day, so that scores compare.
func daily(now int64) string {
	return "day-" + time.Unix(now, 0).UTC().Format("20060102")
}
