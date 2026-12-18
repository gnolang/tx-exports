package engine

import "errors"

// Labels keep the different draws from one seed independent.
const (
	drawTerrain = 't'
	drawGuard   = 'g'
	drawSpawn   = 's'
	drawLuck    = 'l'
)

const (
	goldGuard  = 5   // neutral units on a gold hex
	crownGuard = 6   // neutral units of each class on the crown
	spawnGap   = 3   // preferred distance between two keeps
	unclaimed  = 999 // ranks unclaimed land above any realm's

	classWeight = 1000000
	fewKeeps    = 18 // up to here, measuring beats flooding
)

// generate draws the map. Terrain has six-fold symmetry around the crown, so
// no side of the map is better than another. Mountains never touch each other,
// which keeps every passable hex reachable.
func (w *World) generate() {
	radius := w.Radius()
	seed := w.data[offSeed:endSeed]
	n := w.NumTiles()
	done := make([]bool, n)
	hasGold := false

	for i := 0; i < n; i++ {
		if done[i] {
			continue
		}
		var orbit [NumDirs]int
		j := i
		for k := 0; k < NumDirs; k++ {
			orbit[k] = j
			done[j] = true
			j = w.rotate(j)
		}
		q, r := w.Coord(i)
		ring := Distance(q, r, 0, 0)
		if ring == 0 {
			w.data[w.tileOff(i)+offTerrain] = Crown
			w.setUnits(i, Units{crownGuard, crownGuard, crownGuard})
			continue
		}

		roll := draw(seed, drawTerrain, i, 0) % 100
		t := Plain
		switch {
		case roll < 9:
			if ring > 1 && w.clearOfMountains(orbit) {
				t = Mountain
			}
		case roll < 27:
			t = Forest
		case roll < 41:
			t = Hill
		case roll < 50:
			t = Gold
		}
		hasGold = hasGold || t == Gold
		w.paint(orbit, t)
	}

	if !hasGold {
		// Every map has something to fight over besides the crown.
		i := w.Index(radius-1, 0)
		var orbit [NumDirs]int
		for k := 0; k < NumDirs; k++ {
			orbit[k] = i
			i = w.rotate(i)
		}
		w.paint(orbit, Gold)
	}
}

// paint sets the terrain of six symmetric hexes and posts guards on gold.
func (w *World) paint(orbit [NumDirs]int, t int) {
	var guard Units
	if t == Gold {
		class := draw(w.data[offSeed:endSeed], drawGuard, orbit[0], 0) % NumClasses
		guard[class] = goldGuard
	}
	for _, i := range orbit {
		w.data[w.tileOff(i)+offTerrain] = byte(t)
		w.setUnits(i, guard)
	}
}

func (w *World) clearOfMountains(orbit [NumDirs]int) bool {
	for _, i := range orbit {
		for d := 0; d < NumDirs; d++ {
			n := w.Neighbor(i, d)
			if n >= 0 && w.data[w.tileOff(n)+offTerrain] == Mountain {
				return false
			}
		}
	}
	return true
}

// AddPlayer brings a new player into the world with the given unit types (one
// per class) and returns the player's number. Income and the newcomer shield
// count from the world's epoch, so a host should bring the world up to date
// before adding a player.
func (w *World) AddPlayer(loadout [NumClasses]int) (int, error) {
	if w.busy {
		return 0, errResolving
	}
	if err := w.checkLoadout(loadout); err != nil {
		return 0, err
	}
	p := w.NumPlayers() + 1
	if p > w.MaxPlayers() {
		return 0, errors.New("engine: the world is full")
	}
	home, ok := w.spawnSite(p)
	if !ok {
		return 0, errors.New("engine: no room left for a new keep")
	}
	w.data[offNumPlayers] = byte(p)
	w.start(p, loadout)
	w.found(p, home)
	return p, nil
}

// Replace gives seat p to a new player, for a host that recycles seats. The
// old player's hexes turn neutral and empty; buildings other than the keep
// stay for whoever takes them next. The new player starts as if just added:
// start gold, no score, a new keep and the newcomer shield.
func (w *World) Replace(p int, loadout [NumClasses]int) error {
	if w.busy {
		return errResolving
	}
	if p < 1 || p > w.NumPlayers() {
		return errors.New("engine: unknown player")
	}
	if err := w.checkLoadout(loadout); err != nil {
		return err
	}
	if w.Player(p).Tiles == 0 {
		// Nothing will be freed, so the map must have room already.
		if _, ok := w.spawnSite(p); !ok {
			return errors.New("engine: no room left for a new keep")
		}
	}
	for i := 0; i < w.NumTiles(); i++ {
		if int(w.data[w.tileOff(i)+offOwner]) == p {
			w.setOwner(i, 0)
			w.setUnits(i, Units{})
		}
	}
	// The old keep's hex is now open, so a site always exists.
	home, _ := w.spawnSite(p)
	w.start(p, loadout)
	w.found(p, home)
	return nil
}

func (w *World) checkLoadout(loadout [NumClasses]int) error {
	for c, id := range loadout {
		u, ok := w.rules.Unit(id)
		if !ok || u.Class != c {
			return errors.New("engine: loadout needs one known unit type per class")
		}
	}
	return nil
}

// start gives seat p, which holds no hexes, a fresh record.
func (w *World) start(p int, loadout [NumClasses]int) {
	o := w.playerOff(p)
	for k := o; k < o+playerSize; k++ {
		w.data[k] = 0
	}
	w.put32(o+offGold, StartGold)
	w.put32(o+offSince, w.Epoch())
	for c, id := range loadout {
		w.data[o+offLoadout+c] = byte(id)
	}
}

// Respawn gives a player who has lost every hex a new keep. Score is kept.
func (w *World) Respawn(p int) error {
	if w.busy {
		return errResolving
	}
	if p < 1 || p > w.NumPlayers() {
		return errors.New("engine: unknown player")
	}
	if w.Player(p).Tiles > 0 {
		return errors.New("engine: this player still holds land")
	}
	home, ok := w.spawnSite(p)
	if !ok {
		return errors.New("engine: no room left for a new keep")
	}
	w.settle(p)
	if o := w.playerOff(p); w.get32(o+offGold) < StartGold {
		w.put32(o+offGold, StartGold)
	}
	w.found(p, home)
	return nil
}

// found places a keep, its garrison and the free hexes around it. Whatever
// stood on the keep's hex before is gone.
func (w *World) found(p, home int) {
	w.setOwner(home, p)
	w.setBuilding(home, Keep)
	w.setUnits(home, Units{10, 5, 5})
	if shield := int(w.data[offShield]); shield > 0 {
		w.put32(w.playerOff(p)+offUntil, w.Epoch()+shield)
	}
	for d := 0; d < NumDirs; d++ {
		n := w.Neighbor(home, d)
		if n < 0 {
			continue
		}
		t := w.Tile(n)
		if t.Owner == 0 && t.Units.Total() == 0 && t.Terrain != Mountain && t.Terrain != Crown {
			w.setOwner(n, p)
		}
	}
}

// spawnSite picks where a new keep goes. On an open map that is the unclaimed
// hex farthest from every keep, preferring the rim. When the map is crowded the
// rules relax step by step, so that a player can join at any point of a game:
// first an unguarded hex, taken from the largest realm if none is unclaimed,
// and as a last resort any hex that is not a keep or the crown. It fails only
// when keeps and mountains cover the whole map.
func (w *World) spawnSite(p int) (int, bool) {
	radius := w.Radius()
	n := w.NumTiles()
	gaps := w.keepDistances()
	held := make([]int, w.MaxPlayers()+1)
	for q := 1; q <= w.NumPlayers(); q++ {
		held[q] = w.get16(w.playerOff(q) + offTiles)
	}

	best, bestScore, bestTie := -1, -1, -1
	for i := 0; i < n; i++ {
		t := w.Tile(i)
		if t.Terrain == Mountain || t.Terrain == Crown || t.Building == Keep {
			continue
		}
		empty := t.Units.Total() == 0
		open := empty && t.Owner == 0 && t.Terrain != Gold
		gap := int(gaps[i])
		class := 0
		switch {
		case open && gap >= spawnGap:
			class = 3
		case empty && gap >= 2:
			class = 2
		case empty:
			class = 1
		}
		// Unclaimed land comes first, then land of whoever holds the most.
		spare := unclaimed
		if t.Owner != 0 {
			spare = held[t.Owner]
		}
		q, r := w.Coord(i)
		score := class*classWeight + spare*1000 + gap*(radius+1) + Distance(q, r, 0, 0)
		if score < bestScore {
			continue
		}
		tie := draw(w.data[offSeed:endSeed], drawSpawn, i, p)
		if score > bestScore || tie > bestTie {
			best, bestScore, bestTie = i, score, tie
		}
	}
	return best, best >= 0
}

// keepDistances returns every hex's distance to the nearest keep, or twice the
// radius when there is none. It has two ways of working them out that give the
// same answer; which one costs less gas depends on how many keeps there are.
func (w *World) keepDistances() []byte {
	n := w.NumTiles()
	gaps := make([]byte, n)
	var keeps []int
	for i := 0; i < n; i++ {
		gaps[i] = byte(2 * w.radius)
		if w.data[w.base+i*tileSize+offBuilding] == Keep {
			keeps = append(keeps, i)
		}
	}
	if len(keeps) <= fewKeeps {
		w.measure(gaps, keeps)
	} else {
		w.flood(gaps, keeps)
	}
	return gaps
}

// measure compares every hex with every keep.
func (w *World) measure(gaps []byte, keeps []int) {
	geo := w.geo
	for _, k := range keeps {
		kq, kr := int(geo[2*k]), int(geo[2*k+1])
		// Distance written out: calls cost more gas than the arithmetic.
		for i := range gaps {
			dq, dr := int(geo[2*i])-kq, int(geo[2*i+1])-kr
			ds := dq + dr
			if dq < 0 {
				dq = -dq
			}
			if dr < 0 {
				dr = -dr
			}
			if ds < 0 {
				ds = -ds
			}
			if d := byte((dq + dr + ds) / 2); d < gaps[i] {
				gaps[i] = d
			}
		}
	}
}

// flood spreads out from all keeps at once, one step at a time.
func (w *World) flood(gaps []byte, keeps []int) {
	for _, k := range keeps {
		gaps[k] = 0
	}
	queue := keeps
	for k := 0; k < len(queue); k++ {
		i := queue[k]
		for d := 0; d < NumDirs; d++ {
			if t := w.Neighbor(i, d); t >= 0 && gaps[t] > gaps[i]+1 {
				gaps[t] = gaps[i] + 1
				queue = append(queue, t)
			}
		}
	}
}
