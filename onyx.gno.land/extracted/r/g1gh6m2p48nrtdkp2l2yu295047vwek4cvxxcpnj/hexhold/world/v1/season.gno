package world

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/commit/v1"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v1"
)

// season is one game on one map.
type season struct {
	number int
	start  int64  // when epoch 1 opens, in unix seconds
	length int64  // seconds per epoch
	turns  int    // turns in the season
	scope  string // what commitments are bound to

	world    *engine.World
	seats    []address       // player p is seats[p-1]
	rounds   []*commit.Round // commitments of turns not yet resolved
	pending  *engine.Resolution
	resolved int // the last turn fully resolved

	log         []entry
	checkpoints []checkpoint
}

func newSeason(number int, start, length int64, turns int, seed []byte) *season {
	cfg := mapConfig
	cfg.Seed = seed
	w, err := engine.New(cfg, rules)
	if err != nil {
		panic(err.Error())
	}
	return &season{
		number:      number,
		start:       start,
		length:      length,
		turns:       turns,
		scope:       pkgPath + "#" + strconv.Itoa(number),
		world:       w,
		checkpoints: []checkpoint{{data: string(w.Bytes())}},
	}
}

// epochAt is the epoch open at unix time now. Epoch 1 opens with the season.
func (s *season) epochAt(now int64) int {
	if now < s.start {
		return 0
	}
	return int((now-s.start)/s.length) + 1
}

func (s *season) epoch() int { return s.epochAt(time.Now().Unix()) }

// due reports whether turn t can be resolved: the epoch for its reveals is
// over.
func (s *season) due(t int) bool { return t <= s.turns && s.epoch() >= t+2 }

func (s *season) over() bool { return s.resolved >= s.turns }

// seat returns the player number of an address, or 0.
func (s *season) seat(a address) int {
	for i, seat := range s.seats {
		if seat == a {
			return i + 1
		}
	}
	return 0
}

func (s *season) round(t int) *commit.Round {
	for _, r := range s.rounds {
		if r.Epoch() == t {
			return r
		}
	}
	return nil
}

func (s *season) openRound(t int) *commit.Round {
	if r := s.round(t); r != nil {
		return r
	}
	r := commit.NewRound(s.scope, t)
	s.rounds = append(s.rounds, r)
	return r
}

// begin starts resolving turn t. The commitments become a log entry; the
// seed also depends on the world as it is, so nobody knows it in advance.
//
// When enough joins and turns have piled up since the last checkpoint, the
// world is copied first, so a replay never has more than checkpointEvery-1
// entries to play again.
func (s *season) begin(t int) {
	if len(s.log)-s.checkpoints[len(s.checkpoints)-1].at >= checkpointEvery {
		s.checkpoints = append(s.checkpoints, checkpoint{at: len(s.log), data: string(s.world.Bytes())})
	}
	r := s.round(t)
	if r == nil {
		r = commit.NewRound(s.scope, t)
	}
	turn := r.Turn([]byte(s.world.Hash()))
	pending, err := s.world.Begin(turn)
	if err != nil {
		panic(err.Error())
	}
	s.pending = pending
	s.log = append(s.log, played(turn))
	kept := s.rounds[:0]
	for _, open := range s.rounds {
		if open.Epoch() != t {
			kept = append(kept, open)
		}
	}
	s.rounds = kept
}

// count adds a step's fights and captures to the turn being resolved.
func (s *season) count(events []engine.Event) {
	e := &s.log[len(s.log)-1]
	for _, ev := range events {
		switch ev.Kind {
		case engine.EvBattle, engine.EvClash:
			e.fights++
		case engine.EvCaptured:
			e.captures++
		}
	}
}

func (s *season) finish() {
	e := &s.log[len(s.log)-1]
	e.hash = s.world.Hash()
	s.resolved = e.turn
	s.pending = nil
	chain.Emit("Turn", "turn", strconv.Itoa(e.turn), "hash", e.hash)
}

// The log holds every change to a season's world, in order: joins, respawns
// and turns. Turns keep their inputs, not their results; a replay loads the
// nearest checkpoint and plays the log forward.
const (
	joined = iota
	respawned
	turned
)

type entry struct {
	kind   int
	player int // joined or respawned

	turn     int
	seed     string
	orders   string // one "player=orders" line per player with orders
	forfeits string // players who committed and did not reveal, "2,5"
	hash     string // of the world after the turn; empty while resolving
	fights   int
	captures int
}

// checkpoint is the world after the first at entries of the log.
type checkpoint struct {
	at   int
	data string
}

func played(t engine.Turn) entry {
	e := entry{kind: turned, turn: t.Epoch, seed: string(t.Seed)}
	for _, po := range t.Orders {
		e.orders += strconv.Itoa(po.Player) + "=" + engine.FormatOrders(po.Orders) + "\n"
	}
	for i, p := range t.Forfeits {
		if i > 0 {
			e.forfeits += ","
		}
		e.forfeits += strconv.Itoa(p)
	}
	return e
}

// input rebuilds the turn that was resolved.
func (e entry) input() engine.Turn {
	t := engine.Turn{Epoch: e.turn, Seed: []byte(e.seed)}
	for _, line := range strings.Split(strings.TrimSuffix(e.orders, "\n"), "\n") {
		if line == "" {
			continue
		}
		eq := strings.IndexByte(line, '=')
		p, _ := strconv.Atoi(line[:eq])
		orders, _ := engine.ParseOrders(line[eq+1:])
		t.Orders = append(t.Orders, engine.PlayerOrders{Player: p, Orders: orders})
	}
	if e.forfeits != "" {
		for _, f := range strings.Split(e.forfeits, ",") {
			p, _ := strconv.Atoi(f)
			t.Forfeits = append(t.Forfeits, p)
		}
	}
	return t
}

// find returns the log position of turn t, or -1.
func (s *season) find(t int) int {
	for i := len(s.log) - 1; i >= 0; i-- {
		if s.log[i].kind == turned && s.log[i].turn == t {
			return i
		}
	}
	return -1
}

// replay rebuilds the world as it was just before log entry i, which must be
// a resolved turn, and resolves that turn again.
func (s *season) replay(i int) (before, after *engine.World, events []engine.Event, err error) {
	c := s.checkpoints[0]
	for _, cp := range s.checkpoints {
		if cp.at <= i {
			c = cp
		}
	}
	w, err := engine.Load([]byte(c.data), rules)
	if err != nil {
		return nil, nil, nil, err
	}
	for j := c.at; j < i; j++ {
		if err := apply(w, s.log[j]); err != nil {
			return nil, nil, nil, err
		}
	}
	before, err = engine.Load(w.Bytes(), rules)
	if err != nil {
		return nil, nil, nil, err
	}
	events, err = w.Resolve(s.log[i].input())
	return before, w, events, err
}

func apply(w *engine.World, e entry) error {
	switch e.kind {
	case joined:
		_, err := w.AddPlayer(loadout)
		return err
	case respawned:
		return w.Respawn(e.player)
	}
	_, err := w.Resolve(e.input())
	return err
}
