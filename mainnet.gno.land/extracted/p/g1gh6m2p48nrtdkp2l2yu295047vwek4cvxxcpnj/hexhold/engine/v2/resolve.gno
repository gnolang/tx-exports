package engine

import "errors"

var errResolving = errors.New("engine: an epoch is still resolving")

// PlayerOrders are the revealed orders of one player.
type PlayerOrders struct {
	Player int
	Orders []Order
}

// Turn is everything that happens in one epoch.
type Turn struct {
	Epoch    int            // must be later than the world's; skipped epochs still pay income
	Seed     []byte         // randomness for luck
	Orders   []PlayerOrders // ascending by player, each player once
	Forfeits []int          // players who committed and did not reveal, ascending
}

// Stages of a resolution.
const (
	stageForfeits = iota
	stageShields
	stageOrders
	stageClashes
	stageArrivals
	stageDone
)

// An army on the march is a record of armySize bytes: owner, state, from(2),
// to(2), spears(2), riders(2), archers(2), foe(2), next(2). foe is the number,
// plus one, of the later enemy army that marches the opposite way. next is the
// number, plus one, of the next army with the same destination, so that no step
// ever has to search all armies.
const (
	armySize = 16

	offFoe  = 12
	offNext = 14

	armyMarching = 0
	armySettled  = 1
)

// Resolution is a turn in progress. A realm can keep one in its state and
// finish it over several transactions; nothing else may change the world until
// it is done.
type Resolution struct {
	turn   Turn
	stage  int
	cursor int
	armies []byte
	into   []byte // for every hex, the first army marching there, plus one
}

// Done reports whether the turn is fully resolved.
func (r *Resolution) Done() bool { return r.stage == stageDone }

// Epoch is the epoch being resolved.
func (r *Resolution) Epoch() int { return r.turn.Epoch }

// Begin checks a turn and moves the world to its epoch. Call Step until the
// resolution is done.
func (w *World) Begin(t Turn) (*Resolution, error) {
	if w.busy {
		return nil, errResolving
	}
	if t.Epoch <= w.Epoch() {
		return nil, errors.New("engine: the turn's epoch has already passed")
	}
	last := 0
	for _, po := range t.Orders {
		if po.Player <= last || po.Player > w.NumPlayers() {
			return nil, errors.New("engine: orders must be listed by player, ascending")
		}
		if len(po.Orders) > MaxOrders {
			return nil, errors.New("engine: at most 8 orders per epoch")
		}
		last = po.Player
	}
	last = 0
	for _, p := range t.Forfeits {
		if p <= last || p > w.NumPlayers() {
			return nil, errors.New("engine: forfeits must be listed by player, ascending")
		}
		last = p
	}
	w.put32(offEpoch, t.Epoch)
	w.busy = true
	return &Resolution{turn: t, into: make([]byte, 2*w.NumTiles())}, nil
}

// Step does up to limit units of work and returns the events they produced.
// One unit is one player's forfeit, lost shield or orders, one clash, or one
// destination hex.
func (w *World) Step(r *Resolution, limit int) []Event {
	if r.stage == stageDone {
		return nil // an old resolution must not unlock a newer one
	}
	var events []Event
	for done := 0; done < limit && r.stage != stageDone; {
		switch r.stage {
		case stageForfeits:
			if r.cursor >= len(r.turn.Forfeits) {
				r.next()
				continue
			}
			events = append(events, w.forfeit(r.turn.Forfeits[r.cursor]))
			done++
		case stageShields:
			// Shields drop before anyone's orders run, so that the outcome does
			// not depend on the order the players are listed in.
			if r.cursor >= len(r.turn.Orders) {
				r.next()
				continue
			}
			if po := r.turn.Orders[r.cursor]; w.givesUpShield(po) {
				w.endShield(po.Player)
				events = append(events, Event{Kind: EvShieldEnded, Player: po.Player})
				done++
			}
		case stageOrders:
			if r.cursor >= len(r.turn.Orders) {
				r.next()
				continue
			}
			events = w.runOrders(r, r.turn.Orders[r.cursor], events)
			done++
		case stageClashes:
			if r.cursor >= r.numArmies() {
				r.next()
				continue
			}
			if ev, fought := w.clash(r, r.cursor); fought {
				events = append(events, ev)
				done++
			}
		case stageArrivals:
			if r.cursor >= r.numArmies() {
				r.next()
				continue
			}
			if r.state(r.cursor) == armyMarching {
				events = w.arrive(r, r.cursor, events)
				done++
			}
		}
		r.cursor++
	}
	// Close the resolution as soon as no work is left, so that a caller does
	// not need one more call to find out.
	for r.stage != stageDone && !w.hasWork(r) {
		r.next()
	}
	if r.stage == stageDone {
		w.busy = false
	}
	return events
}

// Resolve runs a whole turn at once. Use it where the turn is small enough for
// one transaction or query.
func (w *World) Resolve(t Turn) ([]Event, error) {
	r, err := w.Begin(t)
	if err != nil {
		return nil, err
	}
	var events []Event
	for !r.Done() {
		events = append(events, w.Step(r, 64)...)
	}
	return events, nil
}

func (r *Resolution) next() {
	r.stage++
	r.cursor = 0
}

// hasWork reports whether the current stage still has a unit of work.
func (w *World) hasWork(r *Resolution) bool {
	switch r.stage {
	case stageForfeits:
		return r.cursor < len(r.turn.Forfeits)
	case stageShields:
		for i := r.cursor; i < len(r.turn.Orders); i++ {
			if w.givesUpShield(r.turn.Orders[i]) {
				return true
			}
		}
	case stageOrders:
		return r.cursor < len(r.turn.Orders)
	case stageClashes:
		for i := r.cursor; i < r.numArmies(); i++ {
			if r.opponent(i) >= 0 {
				return true
			}
		}
	case stageArrivals:
		for i := r.cursor; i < r.numArmies(); i++ {
			if r.state(i) == armyMarching {
				return true
			}
		}
	}
	return false
}

func (w *World) forfeit(p int) Event {
	lost := w.Player(p).Gold * ForfeitPercent / 100
	w.spend(p, lost)
	return Event{Kind: EvForfeit, Player: p, Gold: lost}
}

// givesUpShield reports whether a shielded player's orders include a march from
// their own hex onto one that another player holds. The order counts even if it
// then fails.
func (w *World) givesUpShield(po PlayerOrders) bool {
	if !w.shielded(po.Player) {
		return false
	}
	n := w.NumTiles()
	for _, o := range po.Orders {
		if o.Kind != OrderMarch || o.Tile < 0 || o.Tile >= n || o.To < 0 || o.To >= n {
			continue
		}
		owner := w.Tile(o.To).Owner
		if owner != 0 && owner != po.Player && w.Tile(o.Tile).Owner == po.Player && w.adjacent(o.Tile, o.To) {
			return true
		}
	}
	return false
}

// runOrders applies one player's builds, recruits and departures in the order
// given.
func (w *World) runOrders(r *Resolution, po PlayerOrders, events []Event) []Event {
	for n, o := range po.Orders {
		ev, reason := w.runOrder(r, po.Player, o)
		if reason != "" {
			ev = Event{Kind: EvRejected, Player: po.Player, Tile: o.Tile, Reason: reason}
		}
		ev.Order = n
		events = append(events, ev)
	}
	return events
}

// runOrder applies one order, or returns why it cannot be done.
func (w *World) runOrder(r *Resolution, p int, o Order) (Event, string) {
	if o.Tile < 0 || o.Tile >= w.NumTiles() {
		return Event{}, "no such hex"
	}
	t := w.Tile(o.Tile)
	if t.Owner != p {
		return Event{}, "the hex is not yours"
	}

	switch o.Kind {
	case OrderRecruit:
		b, _ := w.rules.Building(t.Building)
		if !b.Barracks {
			return Event{}, "units are recruited at a keep or barracks"
		}
		if o.Class < 0 || o.Class >= NumClasses || o.Count <= 0 {
			return Event{}, "nothing to recruit"
		}
		if t.Units[o.Class]+o.Count > MaxStack {
			return Event{}, "the hex cannot hold that many"
		}
		unit, _ := w.rules.Unit(w.Player(p).Loadout[o.Class])
		cost := unit.Cost * o.Count
		if cost > w.Player(p).Gold {
			return Event{}, "not enough gold"
		}
		w.spend(p, cost)
		var added Units
		added[o.Class] = o.Count
		t.Units[o.Class] += o.Count
		w.setUnits(o.Tile, t.Units)
		return Event{Kind: EvRecruited, Player: p, Tile: o.Tile, Units: added, Gold: cost}, ""

	case OrderBuild:
		b, ok := w.rules.Building(o.Building)
		if !ok || o.Building == NoBuilding || o.Building == Keep {
			return Event{}, "that cannot be built"
		}
		if t.Building != NoBuilding {
			return Event{}, "the hex already has a building"
		}
		if b.Cost > w.Player(p).Gold {
			return Event{}, "not enough gold"
		}
		w.spend(p, b.Cost)
		w.setBuilding(o.Tile, o.Building)
		return Event{Kind: EvBuilt, Player: p, Tile: o.Tile, Building: o.Building, Gold: b.Cost}, ""

	case OrderMarch:
		if o.To < 0 || o.To >= w.NumTiles() || !w.adjacent(o.Tile, o.To) {
			return Event{}, "units march one hex at a time"
		}
		if w.Tile(o.To).Terrain == Mountain {
			return Event{}, "mountains cannot be crossed"
		}
		if w.protected(o.To) && w.Tile(o.To).Owner != p {
			return Event{}, "the keep is under a newcomer shield"
		}
		for c := 0; c < NumClasses; c++ {
			if o.Units[c] < 0 || o.Units[c] > t.Units[c] {
				return Event{}, "not enough units on the hex"
			}
		}
		if o.Units.Total() == 0 {
			return Event{}, "nobody to march"
		}
		for c := 0; c < NumClasses; c++ {
			t.Units[c] -= o.Units[c]
		}
		w.setUnits(o.Tile, t.Units)
		r.march(p, o.Tile, o.To, o.Units)
		return Event{Kind: EvDeparted, Player: p, From: o.Tile, Tile: o.To, Units: o.Units}, ""
	}
	return Event{}, "unknown order"
}

// clash lets army i fight an enemy army that marches the opposite way. The
// survivor keeps marching.
func (w *World) clash(r *Resolution, i int) (Event, bool) {
	j := r.opponent(i)
	if j < 0 {
		return Event{}, false
	}
	a, b := r.army(i), r.army(j)
	sides := []Side{
		{Player: a.owner, Before: a.units},
		{Player: b.owner, Before: b.units},
	}
	winner := w.fight(sides, a.to, 0, r.turn.Seed, r.turn.Epoch)
	for k, idx := range []int{i, j} {
		r.setUnits(idx, sides[k].After)
		if k != winner {
			r.settle(idx)
		}
	}
	return Event{Kind: EvClash, From: a.from, Tile: a.to, Sides: sides}, true
}

// arrive resolves the destination of army i together with every other army
// marching there.
func (w *World) arrive(r *Resolution, i int, events []Event) []Event {
	dest := r.get(i, 4)
	t := w.Tile(dest)

	// Gather one side per player; the hex's own units come first.
	sides := []Side{}
	if t.Units.Total() > 0 {
		sides = append(sides, Side{Player: t.Owner, Defending: true, Before: t.Units})
	}
	var reinforced Units
	for j := r.first(dest); j >= 0; j = r.get(j, offNext) - 1 {
		if r.state(j) != armyMarching {
			continue // lost a clash on the way
		}
		a := r.army(j)
		r.settle(j)
		if a.owner == t.Owner {
			for c := 0; c < NumClasses; c++ {
				reinforced[c] += a.units[c]
			}
		}
		k := 0
		for k < len(sides) && sides[k].Player != a.owner {
			k++
		}
		if k == len(sides) {
			sides = append(sides, Side{Player: a.owner, Defending: a.owner == t.Owner})
		}
		for c := 0; c < NumClasses; c++ {
			sides[k].Before[c] = capStack(sides[k].Before[c] + a.units[c])
		}
	}
	if reinforced.Total() > 0 {
		events = append(events, Event{Kind: EvReinforced, Player: t.Owner, Tile: dest, Units: reinforced})
	}

	winner := 0
	if len(sides) > 1 {
		b, _ := w.rules.Building(t.Building)
		defense := terrainDefense(t.Terrain) + b.DefensePct
		winner = w.fight(sides, dest, defense, r.turn.Seed, r.turn.Epoch)
		events = append(events, Event{Kind: EvBattle, Tile: dest, Sides: sides})
	} else {
		sides[0].After = sides[0].Before
	}

	if winner < 0 {
		w.setUnits(dest, Units{})
		return events
	}
	w.setUnits(dest, sides[winner].After)
	if owner := sides[winner].Player; owner != t.Owner {
		w.setOwner(dest, owner)
		events = append(events, Event{Kind: EvCaptured, Player: owner, Prev: t.Owner, Tile: dest})
	}
	return events
}

type army struct {
	owner, from, to int
	units           Units
}

func (r *Resolution) numArmies() int { return len(r.armies) / armySize }

func (r *Resolution) state(i int) int { return int(r.armies[i*armySize+1]) }

func (r *Resolution) settle(i int) { r.armies[i*armySize+1] = armySettled }

// get reads the two bytes at offset o of army i.
func (r *Resolution) get(i, o int) int {
	o += i * armySize
	return int(r.armies[o])<<8 | int(r.armies[o+1])
}

func (r *Resolution) put(i, o, v int) {
	o += i * armySize
	r.armies[o] = byte(v >> 8)
	r.armies[o+1] = byte(v)
}

func (r *Resolution) army(i int) army {
	return army{
		owner: int(r.armies[i*armySize]),
		from:  r.get(i, 2),
		to:    r.get(i, 4),
		units: Units{r.get(i, 6), r.get(i, 8), r.get(i, 10)},
	}
}

func (r *Resolution) setUnits(i int, u Units) {
	for c := 0; c < NumClasses; c++ {
		r.put(i, 6+2*c, u[c])
	}
}

// first returns the first army marching to hex t, or -1.
func (r *Resolution) first(t int) int {
	return (int(r.into[2*t])<<8 | int(r.into[2*t+1])) - 1
}

// march adds units to the army going from one hex to another. Only the owner
// of a hex can march from it, so each directed edge has at most one army.
func (r *Resolution) march(owner, from, to int, units Units) {
	last := -1
	for i := r.first(to); i >= 0; i = r.get(i, offNext) - 1 {
		if r.get(i, 2) == from {
			for c := 0; c < NumClasses; c++ {
				r.put(i, 6+2*c, capStack(r.get(i, 6+2*c)+units[c]))
			}
			return
		}
		last = i
	}

	n := r.numArmies()
	r.armies = append(r.armies, byte(owner), armyMarching,
		byte(from>>8), byte(from), byte(to>>8), byte(to), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
	r.setUnits(n, units)
	if last < 0 {
		r.into[2*to], r.into[2*to+1] = byte((n+1)>>8), byte(n+1)
	} else {
		r.put(last, offNext, n+1)
	}

	// An enemy already on the reversed edge will meet this army on the way.
	for i := r.first(from); i >= 0; i = r.get(i, offNext) - 1 {
		if r.get(i, 2) == to && int(r.armies[i*armySize]) != owner {
			r.put(i, offFoe, n+1)
			return
		}
	}
}

// opponent returns the later army that army i meets on the way, or -1.
func (r *Resolution) opponent(i int) int { return r.get(i, offFoe) - 1 }
