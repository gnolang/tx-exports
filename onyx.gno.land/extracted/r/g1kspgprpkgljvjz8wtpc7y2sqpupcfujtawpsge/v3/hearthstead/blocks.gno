package hearthstead

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// Blocks turn Hearthstead into a 2D block-building sandbox on chain: place
// wooden cabin walls, plank floors/bridges, stone & brick castle walls, doors,
// glowing torches, campfires, lamps, water ponds, fences, paths, flowers,
// trees, and readable wooden signs — both on your private island AND in the
// shared 128x128 valley. Placing costs resources; breaking refunds 100%.
// Solid blocks block movement on chain; wood floor doubles as a bridge over water.

const (
	BFence = iota
	BPath
	BWall
	BLamp
	BFlowers
	BTree
	BWoodWall
	BWoodFloor
	BBrickWall
	BDoor
	BTorch
	BCampfire
	BWater
	BSign
	numBlocks
)

const (
	MaxBlocks          = 120 // per private island
	MaxValleyBlocks    = 800 // shared valley cap
	MaxOwnValleyBlocks = 60  // per villager in the shared valley
	maxSignLen         = 48
)

type BlockSpec struct {
	Name   string
	Cost   Bundle
	Solid  bool
	Light  bool // casts warm glow at night
	Bridge bool // may be placed over valley water to create a bridge
}

var blockSpecs = [numBlocks]BlockSpec{
	{Name: "fence", Cost: Bundle{2, 0, 0, 0}, Solid: true},
	{Name: "path", Cost: Bundle{0, 1, 0, 0}},
	{Name: "stone wall", Cost: Bundle{0, 3, 0, 0}, Solid: true},
	{Name: "lamp", Cost: Bundle{1, 1, 0, 1}, Solid: true, Light: true},
	{Name: "flowers", Cost: Bundle{0, 0, 2, 0}},
	{Name: "tree", Cost: Bundle{3, 0, 1, 0}, Solid: true},
	{Name: "wood wall", Cost: Bundle{2, 0, 0, 0}, Solid: true},
	{Name: "wood floor", Cost: Bundle{1, 0, 0, 0}, Bridge: true},
	{Name: "brick wall", Cost: Bundle{0, 2, 0, 0}, Solid: true},
	{Name: "door", Cost: Bundle{3, 0, 0, 0}},
	{Name: "torch", Cost: Bundle{1, 0, 0, 1}, Light: true},
	{Name: "campfire", Cost: Bundle{3, 2, 0, 0}, Solid: true, Light: true},
	{Name: "water", Cost: Bundle{0, 2, 0, 0}, Solid: true},
	{Name: "sign", Cost: Bundle{2, 0, 0, 0}},
}

type Block struct {
	X, Y int
	Kind int
	Text string // optional readable message on BSign
}

type WorldBlock struct {
	X, Y  int
	Kind  int
	Owner address
	Text  string
}

var (
	worldBlocks      = map[int]*WorldBlock{}
	chunkWorldBlocks = map[int][]*WorldBlock{}
	ownValleyBlocks  = map[address]int{}
)

func blockByName(s string) (int, bool) {
	for i, b := range blockSpecs {
		if equalFold(b.Name, s) || equalFold(noSpace(b.Name), s) {
			return i, true
		}
	}
	return 0, false
}

func (is *Island) blockAt(x, y int) int {
	for i, b := range is.Blocks {
		if b.X == x && b.Y == y {
			return i
		}
	}
	return -1
}

// solidAt reports whether a solid block stands on (x, y) of an island.
func (is *Island) solidAt(x, y int) bool {
	i := is.blockAt(x, y)
	return i >= 0 && blockSpecs[is.Blocks[i].Kind].Solid
}

func worldBlockAt(x, y int) *WorldBlock {
	return worldBlocks[key(x, y)]
}

func worldSolidAt(x, y int) bool {
	b := worldBlocks[key(x, y)]
	return b != nil && blockSpecs[b.Kind].Solid
}

func worldBridgeAt(x, y int) bool {
	b := worldBlocks[key(x, y)]
	return b != nil && blockSpecs[b.Kind].Bridge
}

func indexWorldBlock(wb *WorldBlock) {
	worldBlocks[key(wb.X, wb.Y)] = wb
	c := chunkOf(wb.X, wb.Y)
	chunkWorldBlocks[c] = append(chunkWorldBlocks[c], wb)
	ownValleyBlocks[wb.Owner]++
}

func removeWorldBlock(wb *WorldBlock) {
	delete(worldBlocks, key(wb.X, wb.Y))
	c := chunkOf(wb.X, wb.Y)
	list := chunkWorldBlocks[c]
	for i, x := range list {
		if x == wb {
			list[i] = list[len(list)-1]
			if len(list) == 1 {
				delete(chunkWorldBlocks, c)
			} else {
				chunkWorldBlocks[c] = list[:len(list)-1]
			}
			break
		}
	}
	if ownValleyBlocks[wb.Owner] > 1 {
		ownValleyBlocks[wb.Owner]--
	} else {
		delete(ownValleyBlocks, wb.Owner)
	}
}

// PlaceBlock places a block at (x, y) within BuildReach — either on your own
// private island or on open land (or water for wood floor bridges) in the
// shared valley.
func PlaceBlock(cur realm, kind string, x, y int) {
	k, ok := blockByName(kind)
	if !ok {
		panic("unknown block: choose " + blockList())
	}
	placeBlockWithText(mustVillager(caller()), k, "", x, y)
}

// PlaceSign places a readable wooden sign with custom text (1-48 ASCII chars)
// at (x, y) on your island or in the shared valley.
func PlaceSign(cur realm, text string, x, y int) {
	v := mustVillager(caller())
	clean, ok := sanitizeMsg(text, maxSignLen)
	if !ok {
		panic("sign text must be 1-48 plain ASCII characters without < > \" \\ ` [ ] |")
	}
	placeBlockWithText(v, BSign, clean, x, y)
}

func placeBlockWithText(v *Villager, k int, text string, x, y int) {
	now := time.Now()
	rollDay(now)
	spec := blockSpecs[k]
	if v.onIsland() {
		is := mustBeHome(v)
		mustReachOnIsle(v, x, y, "place a block")
		t := isleTile(x, y)
		if t != 'g' && t != 's' {
			panic("blocks go on grass or sand")
		}
		if x == isleJettyX && (y == isleJettyY || y == isleJettyY-1) {
			panic("keep the jetty clear")
		}
		if is.plotAt(x, y) != nil {
			panic("there is a plot there")
		}
		if is.blockAt(x, y) >= 0 {
			panic("there is already a block there; break it first")
		}
		if spec.Solid && x == v.IX && y == v.IY {
			panic("you are standing there")
		}
		if len(is.Blocks) >= MaxBlocks {
			panic("your island holds at most " + strconv.Itoa(MaxBlocks) + " blocks")
		}
		payBlockCost(v, spec)
		is.Blocks = append(is.Blocks, Block{X: x, Y: y, Kind: k, Text: text})
		taskTick(v, TaskPlace, 1, now)
		chain.Emit("PlaceBlock", "villager", v.Addr.String(), "where", "island", "block", spec.Name, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
		return
	}

	// Shared 128x128 valley sandbox placement
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if !inWorld(x, y) {
		panic("that is outside the world")
	}
	if dist(v.X, v.Y, x, y) > BuildReach {
		panic("stand within " + strconv.Itoa(BuildReach) + " tiles to place a block")
	}
	t := terrainAt(x, y)
	if t == TWater {
		if !spec.Bridge {
			panic("only wood floor can be laid over water")
		}
	} else if !buildableTerrain(t) {
		panic("blocks go on open grass, meadow or sand")
	}
	if builtAt[key(x, y)] != 0 || siteAt[key(x, y)] != 0 {
		panic("there is already a building or site there")
	}
	if worldBlocks[key(x, y)] != nil {
		panic("there is already a block there; break it first")
	}
	if spec.Solid && x == v.X && y == v.Y {
		panic("you are standing there")
	}
	if len(worldBlocks) >= MaxValleyBlocks {
		panic("the valley holds at most " + strconv.Itoa(MaxValleyBlocks) + " blocks")
	}
	if ownValleyBlocks[v.Addr] >= MaxOwnValleyBlocks {
		panic("you can place at most " + strconv.Itoa(MaxOwnValleyBlocks) + " blocks in the valley")
	}
	payBlockCost(v, spec)
	indexWorldBlock(&WorldBlock{X: x, Y: y, Kind: k, Owner: v.Addr, Text: text})
	taskTick(v, TaskPlace, 1, now)
	chain.Emit("PlaceBlock", "villager", v.Addr.String(), "where", "valley", "block", spec.Name, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}

func payBlockCost(v *Villager, spec BlockSpec) {
	for r := 0; r < numRes; r++ {
		if v.Res[r] < spec.Cost[r] {
			panic("a " + spec.Name + " costs " + spec.Cost.String())
		}
	}
	for r := 0; r < numRes; r++ {
		v.Res[r] -= spec.Cost[r]
	}
}

// BreakBlock removes a block at (x, y) and refunds 100% of its cost.
// In the valley, only the block's owner (or the village admin) may break it.
func BreakBlock(cur realm, x, y int) {
	v := mustVillager(caller())
	now := time.Now()
	if v.onIsland() {
		is := mustBeHome(v)
		mustReachOnIsle(v, x, y, "break a block")
		i := is.blockAt(x, y)
		if i < 0 {
			panic("there is no block there")
		}
		k := is.Blocks[i].Kind
		for r := 0; r < numRes; r++ {
			v.Res[r] += blockSpecs[k].Cost[r]
		}
		is.Blocks = append(is.Blocks[:i], is.Blocks[i+1:]...)
		chain.Emit("BreakBlock", "villager", v.Addr.String(), "where", "island", "block", blockSpecs[k].Name, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
		return
	}

	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if !inWorld(x, y) {
		panic("that is outside the world")
	}
	if dist(v.X, v.Y, x, y) > BuildReach {
		panic("stand within " + strconv.Itoa(BuildReach) + " tiles to break a block")
	}
	wb := worldBlocks[key(x, y)]
	if wb == nil {
		panic("there is no block there")
	}
	isAdmin := admin != "" && realCaller() == admin
	if wb.Owner != v.Addr && !isAdmin {
		panic("only " + nameOf(wb.Owner) + " can break that block")
	}
	refundTo := villagers[wb.Owner]
	if refundTo == nil {
		refundTo = v
	}
	for r := 0; r < numRes; r++ {
		refundTo.Res[r] += blockSpecs[wb.Kind].Cost[r]
	}
	removeWorldBlock(wb)
	chain.Emit("BreakBlock", "villager", v.Addr.String(), "where", "valley", "block", blockSpecs[wb.Kind].Name, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}

func blockList() string {
	names := make([]string, numBlocks)
	for i, b := range blockSpecs {
		names[i] = b.Name
	}
	return strings.Join(names, ", ")
}
