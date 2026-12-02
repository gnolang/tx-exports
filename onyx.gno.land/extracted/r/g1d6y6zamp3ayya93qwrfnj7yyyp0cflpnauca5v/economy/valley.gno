package economy

import (
	"strconv"
	"time"
)

const (
	plotCount = 6
	maxBalance = 1000000000
)

type plot struct {
	ready int64
	watered bool
}

type farm struct {
	coins int
	locked int
	profession string
	cornSeeds int
	corn int
	eggs int
	milk int
	fertilizer int
	cornSlots [3]cropSlot
	animalSlots [3]int64
	npcDay int64
	npcSold int
	npcBought int
	seeds int
	wheat int
	plots [plotCount]plot
}

var farms = make(map[address]*farm)
var total int

func Claim(cur realm) {
	if !cur.IsCurrent() { panic("invalid realm") }
	claimFarm(cur.Previous().Address())
}

func Plant(cur realm, i int) {
	if !cur.IsCurrent() { panic("invalid realm") }
	plantCrop(requireFarm(cur.Previous().Address()), i, time.Now().Unix())
}

func Water(cur realm, i int) {
	if !cur.IsCurrent() { panic("invalid realm") }
	waterCrop(requireFarm(cur.Previous().Address()), i, time.Now().Unix())
}

func Harvest(cur realm, i int) {
	if !cur.IsCurrent() { panic("invalid realm") }
	harvestCrop(requireFarm(cur.Previous().Address()), i, time.Now().Unix())
}

func BuySeed(cur realm) {
	if !cur.IsCurrent() { panic("invalid realm") }
	buySeed(requireFarm(cur.Previous().Address()))
}

func SellWheat(cur realm) {
	if !cur.IsCurrent() { panic("invalid realm") }
	sellWheatLimited(requireFarm(cur.Previous().Address()),time.Now().Unix())
}

func FarmCount() int { return total }

func Balance(owner address) string {
	f := farms[owner]
	if f == nil { return "unclaimed" }
	return strconv.Itoa(f.coins)+","+strconv.Itoa(f.seeds)+","+strconv.Itoa(f.wheat)
}

func PlotReady(owner address, i int) int64 {
	checkPlot(i)
	return requireFarm(owner).plots[i].ready
}

func PlotWatered(owner address, i int) bool {
	checkPlot(i)
	return requireFarm(owner).plots[i].watered
}

// Snapshot is read-only and uses Unix seconds. It exposes no mutable references.
func Snapshot(owner address) string {
	f := farms[owner]
	if f == nil { return "unclaimed" }
	result := "v1|" + Balance(owner)
	for i:=0; i<plotCount; i++ {
		p:=f.plots[i]
		result += "|" + strconv.FormatInt(p.ready,10) + "," + strconv.FormatBool(p.watered)
	}
	return result
}

func Render(path string) string {
	return "# Growhaven Economy v2\n\nFarms claimed: "+strconv.Itoa(total)+"\n\nClaim a farm, select a profession and trade through escrow. Coin is internal and not redeemable."
}
