package world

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
	energy int
	satiety int
	hydration int
	ownedHens int
	scoreWeek int64
	scores [3]int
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
	f:=requireFarm(cur.Previous().Address()); plantCrop(f, i, time.Now().Unix()); work(f)
}

func Water(cur realm, i int) {
	if !cur.IsCurrent() { panic("invalid realm") }
	f:=requireFarm(cur.Previous().Address()); waterCrop(f, i, time.Now().Unix()); work(f)
}

func Harvest(cur realm, i int) {
	if !cur.IsCurrent() { panic("invalid realm") }
	owner:=cur.Previous().Address();f:=requireFarm(owner);now:=time.Now().Unix();harvestCrop(f,i,now);work(f);award(owner,0,2,now)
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
	return "# Growhaven World v3\n\nFarms claimed: "+strconv.Itoa(total)+"\n\nClaim a farm, trade through escrow, view weekly scores, care for your character and own productive hens. Coin is internal and not redeemable."
}
