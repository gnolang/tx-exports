package hearthstead

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// Blocks let you shape your island like a little sandbox: lay paths, fence
// your fields, raise stone walls, plant trees and light lamps. Placing a block
// costs resources; breaking it gives them all back. Solid blocks cannot be
// walked through, by you or by visitors.

const (
	BFence = iota
	BPath
	BWall
	BLamp
	BFlowers
	BTree
	numBlocks
)

const MaxBlocks = 80 // per island

type BlockSpec struct {
	Name  string
	Cost  Bundle
	Solid bool
}

var blockSpecs = [numBlocks]BlockSpec{
	{"fence", Bundle{2, 0, 0, 0}, true},
	{"path", Bundle{0, 1, 0, 0}, false},
	{"stone wall", Bundle{0, 3, 0, 0}, true},
	{"lamp", Bundle{1, 1, 0, 1}, true},
	{"flowers", Bundle{0, 0, 2, 0}, false},
	{"tree", Bundle{3, 0, 1, 0}, true},
}

type Block struct {
	X, Y int
	Kind int
}

func blockByName(s string) (int, bool) {
	for i, b := range blockSpecs {
		if equalFold(b.Name, s) {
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

// solidAt reports whether a solid block stands on (x, y).
func (is *Island) solidAt(x, y int) bool {
	i := is.blockAt(x, y)
	return i >= 0 && blockSpecs[is.Blocks[i].Kind].Solid
}

// PlaceBlock puts a block ("fence", "path", "stone wall", "lamp", "flowers"
// or "tree") on your island at (x, y), within reach of where you stand.
func PlaceBlock(cur realm, kind string, x, y int) {
	v := mustVillager(caller())
	is := mustBeHome(v)
	k, ok := blockByName(kind)
	if !ok {
		panic("unknown block: choose " + blockList())
	}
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
	if blockSpecs[k].Solid && x == v.IX && y == v.IY {
		panic("you are standing there")
	}
	if len(is.Blocks) >= MaxBlocks {
		panic("your island holds at most " + strconv.Itoa(MaxBlocks) + " blocks")
	}
	cost := blockSpecs[k].Cost
	for r := 0; r < numRes; r++ {
		if v.Res[r] < cost[r] {
			panic("a " + blockSpecs[k].Name + " costs " + cost.String())
		}
	}
	for r := 0; r < numRes; r++ {
		v.Res[r] -= cost[r]
	}
	is.Blocks = append(is.Blocks, Block{X: x, Y: y, Kind: k})
	taskTick(v, TaskPlace, 1, time.Now())
	chain.Emit("PlaceBlock", "villager", v.Addr.String(), "block", blockSpecs[k].Name, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}

// BreakBlock removes a block from your island and gives back what it cost.
func BreakBlock(cur realm, x, y int) {
	v := mustVillager(caller())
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
	chain.Emit("BreakBlock", "villager", v.Addr.String(), "block", blockSpecs[k].Name, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}

func blockList() string {
	names := make([]string, numBlocks)
	for i, b := range blockSpecs {
		names[i] = b.Name
	}
	return strings.Join(names, ", ")
}
