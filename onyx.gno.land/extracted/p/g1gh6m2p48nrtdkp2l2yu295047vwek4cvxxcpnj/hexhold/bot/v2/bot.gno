// Package bot is a scripted Hexhold player. It reads a world and returns the
// orders one player would give this epoch. It keeps no state and uses no
// randomness, so a realm can run it inside a transaction as a house bot and
// anyone can check what it did.
package bot

import "gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"

// Style sets a bot's temper.
type Style struct {
	Boldness int // attacks when its strength is at least this percent of the defense
	Garrison int // percent of the keep's units that stay home
	Farms    int // builds a farm only when it has this much gold to spare
}

// Styles returns one of a few distinct tempers.
func Styles(i int) Style {
	switch i % 4 {
	case 0:
		return Style{Boldness: 115, Garrison: 20, Farms: 150}
	case 1:
		return Style{Boldness: 135, Garrison: 35, Farms: 90}
	case 2:
		return Style{Boldness: 160, Garrison: 40, Farms: 60}
	}
	return Style{Boldness: 125, Garrison: 10, Farms: 250}
}

const (
	farmCost     = 60
	barracksCost = 100
	far          = 1 << 20
)

type plan struct {
	w       *engine.World
	me      int
	style   Style
	epoch   int // the epoch the orders run in
	peace   []int
	gold    int // not yet spent by an earlier order
	tiles   []engine.Tile
	mine    []int // my hexes
	front   []int // steps from each of my hexes to the border of my realm
	claimed []bool
	orders  []engine.Order
}

// Orders returns what player me does in the next epoch, for a world that is
// up to date.
func Orders(w *engine.World, me int, style Style) []engine.Order {
	p := &plan{w: w, me: me, style: style, epoch: w.Epoch()}
	p.survey()
	if len(p.mine) == 0 {
		return nil
	}
	p.gold = w.Player(me).Gold
	return p.decide()
}

// Plan returns what player me does in epoch, when the orders it has already
// sealed for earlier epochs (pending) have not been resolved yet. That is
// where a person stands while sealing orders a turn ahead: the bot counts
// its own pending orders as done, as far as they can be (gold spent,
// buildings up, recruits in place, marching units gone), and the income of
// the epochs in between, and plans from there. It knows nothing of what
// others will do meanwhile.
//
// The bot never marches onto the land of the players in peace: its treaty
// partners.
func Plan(w *engine.World, me int, style Style, epoch int, pending []engine.Order, peace []int) []engine.Order {
	p := &plan{w: w, me: me, style: style, epoch: epoch, peace: peace}
	p.survey()
	if len(p.mine) == 0 {
		return nil
	}
	player := w.Player(me)
	p.gold = player.Gold
	if ahead := epoch - w.Epoch(); ahead > 0 {
		p.gold += (player.Income - player.Upkeep) * ahead
	}
	for _, o := range pending {
		p.assume(o)
	}
	return p.decide()
}

// assume applies one pending order to the plan if the engine would accept it.
func (p *plan) assume(o engine.Order) {
	if o.Tile < 0 || o.Tile >= len(p.tiles) || p.tiles[o.Tile].Owner != p.me {
		return
	}
	t := &p.tiles[o.Tile]
	switch o.Kind {
	case engine.OrderBuild:
		b, ok := p.w.Rules().Building(o.Building)
		if ok && t.Building == engine.NoBuilding && b.Cost <= p.gold {
			p.gold -= b.Cost
			t.Building = o.Building
		}
	case engine.OrderRecruit:
		if o.Class < 0 || o.Class >= engine.NumClasses {
			return
		}
		b, _ := p.w.Rules().Building(t.Building)
		unit, _ := p.w.Rules().Unit(p.w.Player(p.me).Loadout[o.Class])
		if b.Barracks && unit.Cost*o.Count <= p.gold && t.Units[o.Class]+o.Count <= engine.MaxStack {
			p.gold -= unit.Cost * o.Count
			t.Units[o.Class] += o.Count
		}
	case engine.OrderMarch:
		for c := 0; c < engine.NumClasses; c++ {
			if o.Units[c] < 0 || o.Units[c] > t.Units[c] {
				return
			}
		}
		for c := 0; c < engine.NumClasses; c++ {
			t.Units[c] -= o.Units[c]
		}
		// Whatever it meets there, the army is already on its way.
		if o.To >= 0 && o.To < len(p.claimed) {
			p.claimed[o.To] = true
		}
	}
}

func (p *plan) decide() []engine.Order {
	p.develop() // first: a building is paid for before the recruits
	p.recruit()
	p.strike()
	p.expand()
	p.regroup()
	return p.orders
}

// survey reads the map once and measures how far each hex is from the border.
func (p *plan) survey() {
	n := p.w.NumTiles()
	p.tiles = make([]engine.Tile, n)
	p.front = make([]int, n)
	p.claimed = make([]bool, n)
	for i := 0; i < n; i++ {
		p.tiles[i] = p.w.Tile(i)
		p.front[i] = far
		if p.tiles[i].Owner == p.me {
			p.mine = append(p.mine, i)
		}
	}
	var queue []int
	for _, i := range p.mine {
		for d := 0; d < engine.NumDirs; d++ {
			if t := p.w.Neighbor(i, d); t >= 0 && p.foreign(t) {
				p.front[i] = 0
				queue = append(queue, i)
				break
			}
		}
	}
	for k := 0; k < len(queue); k++ {
		i := queue[k]
		for d := 0; d < engine.NumDirs; d++ {
			t := p.w.Neighbor(i, d)
			if t >= 0 && p.tiles[t].Owner == p.me && p.front[t] > p.front[i]+1 {
				p.front[t] = p.front[i] + 1
				queue = append(queue, t)
			}
		}
	}
}

// foreign reports whether hex i is somewhere worth going: not mine, not a
// mountain, not a partner's.
func (p *plan) foreign(i int) bool {
	t := p.tiles[i]
	if t.Owner == p.me || t.Terrain == engine.Mountain {
		return false
	}
	for _, q := range p.peace {
		if t.Owner == q {
			return false
		}
	}
	return true
}

// shielded reports whether hex i is a keep that cannot be marched on yet.
func (p *plan) shielded(i int) bool {
	t := p.tiles[i]
	return t.Building == engine.Keep && t.Owner != p.me && p.w.Player(t.Owner).Shield > 0
}

func (p *plan) full() bool { return len(p.orders) >= engine.MaxOrders }

// recruit spends the gold on the class that best answers the enemy's army.
func (p *plan) recruit() {
	player := p.w.Player(p.me)
	var seen engine.Units
	for i, t := range p.tiles {
		if t.Owner != 0 && t.Owner != p.me {
			for c := 0; c < engine.NumClasses; c++ {
				seen[c] += p.tiles[i].Units[c]
			}
		}
	}
	// The class that beats the most common enemy class; each class beats the
	// next one.
	common := 0
	for c := 1; c < engine.NumClasses; c++ {
		if seen[c] > seen[common] {
			common = c
		}
	}
	class := (common + engine.NumClasses - 1) % engine.NumClasses
	if p.epoch%3 == 0 {
		class = p.epoch / 3 % engine.NumClasses
	}
	unit, _ := p.w.Rules().Unit(player.Loadout[class])

	// Recruit at the barracks closest to the border.
	best := -1
	for _, i := range p.mine {
		b, _ := p.w.Rules().Building(p.tiles[i].Building)
		if b.Barracks && (best < 0 || p.front[i] < p.front[best]) {
			best = i
		}
	}
	if best < 0 {
		return
	}
	count := p.gold / unit.Cost
	if room := engine.MaxStack - p.tiles[best].Units[class]; count > room {
		count = room
	}
	if count > 0 {
		p.orders = append(p.orders, engine.Order{Kind: engine.OrderRecruit, Tile: best, Class: class, Count: count})
		p.tiles[best].Units[class] += count
	}
}

// spare is what hex i can send away.
func (p *plan) spare(i int) engine.Units {
	u := p.tiles[i].Units
	if p.tiles[i].Building == engine.Keep {
		for c := range u {
			u[c] -= u[c] * p.style.Garrison / 100
		}
	}
	return u
}

func (p *plan) march(from, to int, u engine.Units) {
	p.orders = append(p.orders, engine.Order{Kind: engine.OrderMarch, Tile: from, To: to, Units: u})
	for c := range u {
		p.tiles[from].Units[c] -= u[c]
	}
}

// strength is a rough score of an army, ignoring counters and luck.
func (p *plan) strength(player int, u engine.Units, defending bool) int {
	total := 0
	for c, n := range u {
		id := c
		if player > 0 {
			id = p.w.Player(player).Loadout[c]
		}
		unit, _ := p.w.Rules().Unit(id)
		if defending {
			total += n * unit.Defense
		} else {
			total += n * unit.Attack
		}
	}
	return total
}

func (p *plan) value(i int) int {
	t := p.tiles[i]
	switch {
	case t.Terrain == engine.Crown:
		return 100
	case t.Building == engine.Keep:
		return 60
	case t.Terrain == engine.Gold:
		return 40
	case t.Owner != 0:
		return 20
	}
	return 10
}

// strike attacks defended hexes that the neighbouring army can beat.
func (p *plan) strike() {
	for _, from := range p.mine {
		if p.full() {
			return
		}
		army := p.spare(from)
		if army.Total() == 0 {
			continue
		}
		attack := p.strength(p.me, army, false)
		best, bestValue := -1, 0
		for d := 0; d < engine.NumDirs; d++ {
			to := p.w.Neighbor(from, d)
			if to < 0 || !p.foreign(to) || p.claimed[to] || p.shielded(to) || p.tiles[to].Units.Total() == 0 {
				continue
			}
			t := p.tiles[to]
			b, _ := p.w.Rules().Building(t.Building)
			defense := p.strength(t.Owner, t.Units, true) * (100 + b.DefensePct) / 100
			if t.Terrain == engine.Hill {
				defense = defense * 3 / 2
			}
			if t.Terrain == engine.Forest {
				defense = defense * 5 / 4
			}
			if attack*100 >= defense*p.style.Boldness && p.value(to) > bestValue {
				best, bestValue = to, p.value(to)
			}
		}
		if best >= 0 {
			p.claimed[best] = true
			p.march(from, best, army)
		}
	}
}

// expand sends one unit into each undefended hex it can reach.
func (p *plan) expand() {
	for _, from := range p.mine {
		for d := 0; d < engine.NumDirs && !p.full(); d++ {
			to := p.w.Neighbor(from, d)
			if to < 0 || !p.foreign(to) || p.claimed[to] || p.shielded(to) || p.tiles[to].Units.Total() > 0 {
				continue
			}
			army := p.spare(from)
			var one engine.Units
			for c := 0; c < engine.NumClasses; c++ {
				if army[c] > 0 {
					one[c] = 1
					break
				}
			}
			if one.Total() == 0 || army.Total() < 2 {
				break
			}
			p.claimed[to] = true
			p.march(from, to, one)
		}
	}
}

// regroup walks idle armies from the interior toward the border, and gathers
// neighbouring border armies into one fist.
func (p *plan) regroup() {
	for _, from := range p.mine {
		if p.full() {
			return
		}
		army := p.spare(from)
		if army.Total() < 3 || p.claimed[from] {
			continue
		}
		best := -1
		for d := 0; d < engine.NumDirs; d++ {
			to := p.w.Neighbor(from, d)
			if to < 0 || p.tiles[to].Owner != p.me {
				continue
			}
			closer := p.front[to] < p.front[from]
			bigger := p.front[from] == 0 && p.front[to] == 0 && p.tiles[to].Units.Total() > army.Total()
			if (closer || bigger) && (best < 0 || p.tiles[to].Units.Total() > p.tiles[best].Units.Total()) {
				best = to
			}
		}
		if best >= 0 {
			p.claimed[best] = true
			p.march(from, best, army)
		}
	}
}

// develop puts spare gold into one building: a second barracks near the border
// once the realm is large, otherwise a farm well behind it.
func (p *plan) develop() {
	barracks := 0
	for _, i := range p.mine {
		b, _ := p.w.Rules().Building(p.tiles[i].Building)
		if b.Barracks {
			barracks++
		}
	}
	building, cost := engine.Farm, farmCost+p.style.Farms
	if barracks < 2 && len(p.mine) >= 15 {
		building, cost = engine.Barracks, barracksCost
	}
	if p.gold < cost {
		return
	}
	best := -1
	for _, i := range p.mine {
		if p.tiles[i].Building != engine.NoBuilding {
			continue
		}
		if best < 0 || building == engine.Farm && p.front[i] > p.front[best] ||
			building == engine.Barracks && p.front[i] < p.front[best] {
			best = i
		}
	}
	if best >= 0 {
		price, _ := p.w.Rules().Building(building)
		p.gold -= price.Cost
		p.tiles[best].Building = building
		p.orders = append(p.orders, engine.Order{Kind: engine.OrderBuild, Tile: best, Building: building})
	}
}
