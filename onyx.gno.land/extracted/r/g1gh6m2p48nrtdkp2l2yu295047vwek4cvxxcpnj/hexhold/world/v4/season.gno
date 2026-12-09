package world

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/bot/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/commit/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/pages/v1"
)

// season is one game on one map.
type season struct {
	number int
	start  int64  // when epoch 1 opens, in unix seconds
	length int64  // seconds per epoch
	turns  int    // turns in the season
	scope  string // what commitments are bound to

	world    *engine.World
	seats    []seat          // player p sits in seats[p-1]
	rounds   []*commit.Round // commitments of turns not yet resolved
	pending  *engine.Resolution
	resolved int // the last turn fully resolved

	houseBots int      // seats the house fills at the start
	botTurn   int      // the turn botOrders are for
	botOrders []string // by seat, as text: decided one turn ahead, as a person would

	log         []entry
	checkpoints []*checkpoint // pointers: when the slice grows, world copies are not stored again

	treaties []pages.Treaty
	offers   []pages.Offer
	breaches []pages.Breach
}

// seat is who plays a player number.
type seat struct {
	owner address // empty for a house bot
	seen  int64   // when the owner last joined or played, in unix seconds
}

func (st seat) bot() bool { return st.owner == "" }

// newSeason draws the map and seats the house bots, which come first.
func newSeason(number int, start, length int64, turns, houseBots int, seed []byte) *season {
	cfg := mapConfig
	cfg.Seed = seed
	w, err := engine.New(cfg, rules)
	if err != nil {
		panic(err.Error())
	}
	s := &season{
		number:    number,
		start:     start,
		length:    length,
		turns:     turns,
		scope:     pkgPath + "#" + strconv.Itoa(number),
		world:     w,
		houseBots: houseBots,
	}
	for i := 0; i < houseBots; i++ {
		if _, err := w.AddPlayer(loadout); err != nil {
			break
		}
		s.seats = append(s.seats, seat{})
	}
	s.checkpoints = []*checkpoint{{data: string(w.Bytes())}}
	return s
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
	for i, st := range s.seats {
		if st.owner == a {
			return i + 1
		}
	}
	return 0
}

// vacant picks the seat a newcomer takes when the world is full: the weakest
// house bot, or else the person who has been away longest, if that is at
// least idleSeconds. It returns 0 if every seat is in use.
func (s *season) vacant() int {
	best := 0
	for p := 1; p <= len(s.seats); p++ {
		if s.seats[p-1].bot() && (best == 0 || s.world.Player(p).Score < s.world.Player(best).Score) {
			best = p
		}
	}
	if best > 0 {
		return best
	}
	now := time.Now().Unix()
	for p := 1; p <= len(s.seats); p++ {
		seen := s.seats[p-1].seen
		if now-seen >= idleSeconds && (best == 0 || seen < s.seats[best-1].seen) {
			best = p
		}
	}
	return best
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

// begin starts resolving turn t. The revealed orders and the house bots'
// orders become a log entry; the seed also depends on the world as it is, so
// nobody knows it in advance.
//
// A house bot decides a turn ahead, from the world a person sees while
// sealing orders for that turn: when turn t begins, the bots settle turn t+1,
// counting their own orders for turn t as done. A bot with no land left
// starts over first.
//
// When enough entries have piled up since the last checkpoint, the world is
// copied, so a replay never has more than checkpointEvery-1 entries to play
// again.
func (s *season) begin(t int) {
	for p := 1; p <= len(s.seats); p++ {
		if s.seats[p-1].bot() && s.world.Player(p).Tiles == 0 && s.world.Respawn(p) == nil {
			s.log = append(s.log, entry{kind: respawned, player: p})
		}
	}
	if len(s.log)-s.checkpoints[len(s.checkpoints)-1].at >= checkpointEvery {
		s.checkpoints = append(s.checkpoints, &checkpoint{at: len(s.log), data: string(s.world.Bytes())})
	}
	r := s.round(t)
	if r == nil {
		r = commit.NewRound(s.scope, t)
	}
	out := r.Outcome([]byte(s.world.Hash()))
	if s.botTurn != t {
		s.botOrders = s.decide(t, nil) // the first turn, or the keeper fell behind
	}
	turn := engine.Turn{Epoch: t, Seed: out.Seed, Forfeits: out.Forfeits, Orders: s.merge(out.Revealed)}
	s.diplomacy(t, turn.Orders)
	s.botTurn, s.botOrders = t+1, s.decide(t+1, s.botOrders)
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

// decide returns every house bot's orders for turn t, by seat, given the
// orders each has sealed for the turn before (sealed, by seat, may be nil).
// They are kept as text: stored order structs would cost far more storage.
func (s *season) decide(t int, sealed []string) []string {
	out := make([]string, len(s.seats))
	for p := 1; p <= len(s.seats); p++ {
		if !s.seats[p-1].bot() {
			continue
		}
		var pending []engine.Order
		if p <= len(sealed) {
			pending, _ = engine.ParseOrders(sealed[p-1])
		}
		out[p-1] = engine.FormatOrders(bot.Plan(s.world, p, bot.Styles(p), t, pending, s.partners(p)))
	}
	return out
}

// merge puts revealed orders and bot orders together, by player. Revealed
// orders that cannot be read count as none, and so do bot orders for a seat a
// person has taken since.
func (s *season) merge(revealed []commit.Revealed) []engine.PlayerOrders {
	byPlayer := make([][]engine.Order, len(s.seats)+1)
	for _, rv := range revealed {
		if orders, err := engine.ParseOrders(rv.Orders); err == nil {
			byPlayer[rv.Player] = orders
		}
	}
	for i, text := range s.botOrders {
		if orders, err := engine.ParseOrders(text); err == nil && s.seats[i].bot() {
			byPlayer[i+1] = orders
		}
	}
	var out []engine.PlayerOrders
	for p, orders := range byPlayer {
		if len(orders) > 0 {
			out = append(out, engine.PlayerOrders{Player: p, Orders: orders})
		}
	}
	return out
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

// The log holds every change to a season's world, in order: joins, respawns,
// seats changing hands and turns. Turns keep their inputs, not their results;
// a replay loads the nearest checkpoint and plays the log forward.
const (
	joined = iota
	respawned
	turned
	replaced
)

type entry struct {
	kind   int
	player int    // joined, respawned or replaced
	units  string // joined or replaced: the army's unit type ids, one byte each; empty for the basic army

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
		_, err := w.AddPlayer(e.army())
		return err
	case respawned:
		return w.Respawn(e.player)
	case replaced:
		return w.Replace(e.player, e.army())
	}
	_, err := w.Resolve(e.input())
	return err
}

func armyText(army [engine.NumClasses]int) string {
	if army == loadout {
		return ""
	}
	return string([]byte{byte(army[0]), byte(army[1]), byte(army[2])})
}

func (e entry) army() [engine.NumClasses]int {
	if e.units == "" {
		return loadout
	}
	return [engine.NumClasses]int{int(e.units[0]), int(e.units[1]), int(e.units[2])}
}
