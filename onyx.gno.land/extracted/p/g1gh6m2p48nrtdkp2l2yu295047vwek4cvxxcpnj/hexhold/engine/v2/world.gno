package engine

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
)

// Byte layout of a World, big endian:
//
//	header   19 bytes: version, radius, maxPlayers, numPlayers, epoch(4), mapSeed(8), freeHexes, upkeep, shield
//	players  maxPlayers x 25 bytes: gold(4) score(4) since(4) income(2) points(2) tiles(2) loadout(3) shieldUntil(4)
//	hexes    TileCount(radius) x 9 bytes: terrain, owner, building, spears(2) riders(2) archers(2)
//
// The size depends only on the radius and the player limit, so a realm that
// stores a world locks its storage deposit once and not on every epoch.
const (
	version    = 1
	headerSize = 19
	playerSize = 25
	tileSize   = 9

	offRadius     = 1
	offMaxPlayers = 2
	offNumPlayers = 3
	offEpoch      = 4
	offSeed       = 8
	endSeed       = 16
	offFreeHexes  = 16
	offUpkeep     = 17
	offShield     = 18

	offGold    = 0
	offScore   = 4
	offSince   = 8
	offIncome  = 12
	offPoints  = 14
	offTiles   = 16
	offLoadout = 18
	offUntil   = 21 // last epoch of the newcomer shield, 0 for none

	offTerrain  = 0
	offOwner    = 1
	offBuilding = 2
	offUnits    = 3
)

// Config describes a new world.
type Config struct {
	Radius     int
	MaxPlayers int
	Seed       []byte // shapes the map

	// Upkeep makes large realms expensive to run, so that a leader cannot
	// simply snowball. A player who holds e hexes more than FreeHexes pays
	// e*e/Upkeep gold each epoch, but always keeps a quarter of the income.
	// Upkeep 0 turns the rule off.
	FreeHexes int
	Upkeep    int

	// Shield protects newcomers: for this many epochs after a player joins or
	// respawns, nobody can march on their keep. The protection ends early, for
	// good, as soon as the newcomer orders a march on a hex that another player
	// holds. Fighting neutral guards does not end it. 0 turns the rule off.
	Shield int
}

// World is a running game. Players are numbered from 1; owner 0 is neutral.
type World struct {
	rules *Ruleset
	data  []byte

	// Derived from the header, because working out coordinates over and over
	// is the costliest thing the engine could do on chain.
	radius int
	base   int    // offset of the first hex
	geo    []byte // q+radius, r+radius of every hex
	rows   []int  // index of the first hex of every row

	// busy is set between Begin and the end of a resolution, when the world is
	// halfway through an epoch and must not be changed by anything else.
	busy bool
}

// open wraps well-formed bytes.
func open(data []byte, rules *Ruleset) *World {
	radius := int(data[offRadius])
	w := &World{
		rules:  rules,
		data:   data,
		radius: radius,
		base:   headerSize + int(data[offMaxPlayers])*playerSize,
		geo:    make([]byte, 0, 2*TileCount(radius)),
		rows:   make([]int, 0, 2*radius+1),
	}
	for r := -radius; r <= radius; r++ {
		first := firstQ(radius, r)
		w.rows = append(w.rows, len(w.geo)/2)
		for q := first; q <= first+2*radius-abs(r); q++ {
			w.geo = append(w.geo, byte(q+radius), byte(r+radius))
		}
	}
	return w
}

// Tile is the state of one hex.
type Tile struct {
	Terrain  int
	Owner    int
	Building int
	Units    Units
}

// Player is the state of one player. Gold and Score include everything earned
// up to the current epoch.
type Player struct {
	Gold    int
	Score   int
	Income  int // gold per epoch, before upkeep
	Upkeep  int // gold per epoch spent on holding a large realm
	Points  int // score per epoch
	Tiles   int
	Shield  int             // coming epochs in which the keep is still protected
	Loadout [NumClasses]int // unit type id for each class
}

// New creates a world with a map drawn from the seed and no players.
func New(cfg Config, rules *Ruleset) (*World, error) {
	if cfg.Radius < 2 || cfg.Radius > MaxRadius {
		return nil, errors.New("engine: radius must be 2 to 12")
	}
	if cfg.MaxPlayers < 2 || cfg.MaxPlayers > MaxPlayers {
		return nil, errors.New("engine: player limit must be 2 to 64")
	}
	if cfg.FreeHexes < 0 || cfg.FreeHexes > 255 || cfg.Upkeep < 0 || cfg.Upkeep > 255 {
		return nil, errors.New("engine: upkeep settings must be 0 to 255")
	}
	if cfg.Shield < 0 || cfg.Shield > 255 {
		return nil, errors.New("engine: the shield must be 0 to 255 epochs")
	}
	data := make([]byte, size(cfg.Radius, cfg.MaxPlayers))
	data[0] = version
	data[offRadius] = byte(cfg.Radius)
	data[offMaxPlayers] = byte(cfg.MaxPlayers)
	sum := sha256.Sum256(cfg.Seed)
	copy(data[offSeed:endSeed], sum[:8])
	data[offFreeHexes] = byte(cfg.FreeHexes)
	data[offUpkeep] = byte(cfg.Upkeep)
	data[offShield] = byte(cfg.Shield)

	w := open(data, rules)
	w.generate()
	return w, nil
}

// Load opens the bytes of a world, as returned by Bytes. The ruleset must be
// the one the world was played with, or a later version of it.
func Load(data []byte, rules *Ruleset) (*World, error) {
	if len(data) < headerSize || data[0] != version {
		return nil, errors.New("engine: not a world of this version")
	}
	radius, maxPlayers := int(data[offRadius]), int(data[offMaxPlayers])
	if radius < 2 || radius > MaxRadius || maxPlayers < 2 || maxPlayers > MaxPlayers ||
		int(data[offNumPlayers]) > maxPlayers || len(data) != size(radius, maxPlayers) {
		return nil, errors.New("engine: corrupt world")
	}
	own := make([]byte, len(data))
	copy(own, data)
	return open(own, rules), nil
}

// Bytes returns a copy of the world's bytes.
func (w *World) Bytes() []byte {
	out := make([]byte, len(w.data))
	copy(out, w.data)
	return out
}

// Hash is the hex SHA-256 of the world's bytes.
func (w *World) Hash() string {
	sum := sha256.Sum256(w.data)
	return hex.EncodeToString(sum[:])
}

// Resolving reports whether an epoch is only partly resolved. Until it is done,
// the world refuses new players and new turns.
func (w *World) Resolving() bool { return w.busy }

// Rules returns the ruleset of the world.
func (w *World) Rules() *Ruleset { return w.rules }

func (w *World) Radius() int     { return w.radius }
func (w *World) MaxPlayers() int { return int(w.data[offMaxPlayers]) }
func (w *World) NumPlayers() int { return int(w.data[offNumPlayers]) }
func (w *World) NumTiles() int   { return TileCount(w.Radius()) }

// Epoch is the number of the last epoch that started resolving.
func (w *World) Epoch() int { return w.get32(offEpoch) }

// Tile returns hex i, which must be on the map.
func (w *World) Tile(i int) Tile {
	o, d := w.base+i*tileSize, w.data
	return Tile{
		Terrain:  int(d[o+offTerrain]),
		Owner:    int(d[o+offOwner]),
		Building: int(d[o+offBuilding]),
		Units: Units{
			int(d[o+3])<<8 | int(d[o+4]),
			int(d[o+5])<<8 | int(d[o+6]),
			int(d[o+7])<<8 | int(d[o+8]),
		},
	}
}

// Coord is the package function Coord for this map, from the cache.
func (w *World) Coord(i int) (q, r int) {
	return int(w.geo[2*i]) - w.radius, int(w.geo[2*i+1]) - w.radius
}

// Index is the package function Index for this map, from the cache.
func (w *World) Index(q, r int) int {
	radius, s := w.radius, q+r
	if q < -radius || q > radius || r < -radius || r > radius || s < -radius || s > radius {
		return -1
	}
	first := -radius
	if r < 0 {
		first -= r
	}
	return w.rows[r+radius] + q - first
}

// Neighbor is the package function Neighbor for this map, from the cache.
func (w *World) Neighbor(i, d int) int {
	q, r := w.Coord(i)
	switch d {
	case 0:
		q++
	case 1:
		q++
		r--
	case 2:
		r--
	case 3:
		q--
	case 4:
		q--
		r++
	default:
		r++
	}
	return w.Index(q, r)
}

// adjacent reports whether hexes a and b share an edge.
func (w *World) adjacent(a, b int) bool {
	qa, ra := w.Coord(a)
	qb, rb := w.Coord(b)
	dq, dr := qa-qb, ra-rb
	ds := dq + dr
	return (dq != 0 || dr != 0) && dq >= -1 && dq <= 1 && dr >= -1 && dr <= 1 && ds >= -1 && ds <= 1
}

// Player returns player p, from 1 to NumPlayers.
func (w *World) Player(p int) Player {
	o := w.playerOff(p)
	epoch := w.Epoch()
	elapsed := epoch - w.get32(o+offSince)
	out := Player{
		Income: w.get16(o + offIncome),
		Points: w.get16(o + offPoints),
		Tiles:  w.get16(o + offTiles),
	}
	out.Upkeep = w.upkeep(out.Income, out.Tiles)
	out.Gold = w.get32(o+offGold) + (out.Income-out.Upkeep)*elapsed
	out.Score = w.get32(o+offScore) + out.Points*elapsed
	for c := 0; c < NumClasses; c++ {
		out.Loadout[c] = int(w.data[o+offLoadout+c])
	}
	if left := w.get32(o+offUntil) - epoch; left > 0 {
		out.Shield = left
	}
	return out
}

// shielded reports whether player p is protected in the epoch the world is at:
// while a turn resolves, that turn's epoch.
func (w *World) shielded(p int) bool {
	until := w.get32(w.playerOff(p) + offUntil)
	return until > 0 && w.Epoch() <= until
}

// protected reports whether hex i is the keep of a shielded player.
func (w *World) protected(i int) bool {
	o := w.tileOff(i)
	return w.data[o+offBuilding] == Keep && w.shielded(int(w.data[o+offOwner]))
}

func (w *World) endShield(p int) { w.put32(w.playerOff(p)+offUntil, 0) }

// Leader returns the player with the highest score, breaking ties by hexes
// held and then by seniority. It returns 0 if there are no players.
func (w *World) Leader() int {
	best, bestScore, bestTiles := 0, -1, -1
	for p := 1; p <= w.NumPlayers(); p++ {
		pl := w.Player(p)
		if pl.Score > bestScore || pl.Score == bestScore && pl.Tiles > bestTiles {
			best, bestScore, bestTiles = p, pl.Score, pl.Tiles
		}
	}
	return best
}

// settle pays player p everything earned since the last settlement. It must
// run before the player's income, score rate or gold changes.
func (w *World) settle(p int) {
	o := w.playerOff(p)
	epoch := w.Epoch()
	elapsed := epoch - w.get32(o+offSince)
	if elapsed == 0 {
		return
	}
	income := w.get16(o + offIncome)
	net := income - w.upkeep(income, w.get16(o+offTiles))
	w.put32(o+offGold, w.get32(o+offGold)+net*elapsed)
	w.put32(o+offScore, w.get32(o+offScore)+w.get16(o+offPoints)*elapsed)
	w.put32(o+offSince, epoch)
}

// upkeep is what holding a realm costs each epoch; see Config.
func (w *World) upkeep(income, tiles int) int {
	divisor := int(w.data[offUpkeep])
	extra := tiles - int(w.data[offFreeHexes])
	if divisor == 0 || extra <= 0 {
		return 0
	}
	cost := extra * extra / divisor
	if most := income - income/4; cost > most {
		return most
	}
	return cost
}

func (w *World) spend(p, amount int) {
	w.settle(p)
	o := w.playerOff(p)
	w.put32(o+offGold, w.get32(o+offGold)-amount)
}

// yield is what hex i is worth to its owner each epoch.
func (w *World) yield(i int) (income, points int) {
	o := w.tileOff(i)
	t := int(w.data[o+offTerrain])
	b, _ := w.rules.Building(int(w.data[o+offBuilding]))
	return terrainIncome(t) + b.Income, terrainPoints(t)
}

// account adds (sign 1) or removes (sign -1) hex i from the totals of its
// owner.
func (w *World) account(i, sign int) {
	p := int(w.data[w.tileOff(i)+offOwner])
	if p == 0 {
		return
	}
	w.settle(p)
	income, points := w.yield(i)
	o := w.playerOff(p)
	w.put16(o+offIncome, w.get16(o+offIncome)+sign*income)
	w.put16(o+offPoints, w.get16(o+offPoints)+sign*points)
	w.put16(o+offTiles, w.get16(o+offTiles)+sign)
}

// setOwner hands hex i to player p. A captured Keep is destroyed.
func (w *World) setOwner(i, p int) {
	o := w.tileOff(i)
	if int(w.data[o+offOwner]) == p {
		return
	}
	w.account(i, -1)
	if w.data[o+offBuilding] == Keep {
		w.data[o+offBuilding] = NoBuilding
	}
	w.data[o+offOwner] = byte(p)
	w.account(i, 1)
}

func (w *World) setBuilding(i, b int) {
	w.account(i, -1)
	w.data[w.tileOff(i)+offBuilding] = byte(b)
	w.account(i, 1)
}

func (w *World) units(i int) Units {
	o := w.tileOff(i) + offUnits
	return Units{w.get16(o), w.get16(o + 2), w.get16(o + 4)}
}

func (w *World) setUnits(i int, u Units) {
	o := w.tileOff(i) + offUnits
	for c := 0; c < NumClasses; c++ {
		w.put16(o+2*c, capStack(u[c]))
	}
}

func capStack(n int) int {
	if n > MaxStack {
		return MaxStack
	}
	return n
}

func size(radius, maxPlayers int) int {
	return headerSize + maxPlayers*playerSize + TileCount(radius)*tileSize
}

func (w *World) playerOff(p int) int { return headerSize + (p-1)*playerSize }

func (w *World) tileOff(i int) int { return w.base + i*tileSize }

func (w *World) get16(o int) int { return int(w.data[o])<<8 | int(w.data[o+1]) }

func (w *World) put16(o, v int) {
	w.data[o] = byte(v >> 8)
	w.data[o+1] = byte(v)
}

func (w *World) get32(o int) int { return w.get16(o)<<16 | w.get16(o+2) }

func (w *World) put32(o, v int) {
	w.put16(o, v>>16)
	w.put16(o+2, v)
}

// draw returns a deterministic number from a seed, a label and some indexes.
func draw(seed []byte, label byte, a, b int) int {
	buf := make([]byte, 0, len(seed)+9)
	buf = append(buf, seed...)
	buf = append(buf, label,
		byte(a>>24), byte(a>>16), byte(a>>8), byte(a),
		byte(b>>24), byte(b>>16), byte(b>>8), byte(b))
	sum := sha256.Sum256(buf)
	return int(sum[0])<<24 | int(sum[1])<<16 | int(sum[2])<<8 | int(sum[3])
}
