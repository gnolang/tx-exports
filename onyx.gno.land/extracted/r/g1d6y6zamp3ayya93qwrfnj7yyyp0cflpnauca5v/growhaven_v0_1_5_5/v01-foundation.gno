package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
)

// V0.1 keeps the existing farm, GH_PROPERTY, capacity and needs authorities.
// No duplicate land ownership, inventory, or currency ledger.
func PrimaryProfessionChangeEnabled() bool { return false }

// A licensed estate is projected from the canonical profession and property
// capacity. Inactive investments remain owned, but do not grant active slots.
// v1|role|licensed|usableSlots|ownedCapacity|warehouseCapacity|warehouseUsed.
func EstateState(owner address, role string) string {
 f:=farms.get(owner)
 if f==nil {return "unclaimed"}
 if !validRole(role) {return "invalid"}
 active:=licensed(f,role)
 usable:=0
 if active {usable=facility(f,role)}
 return "v1|"+role+"|"+strconv.FormatBool(active)+"|"+strconv.Itoa(usable)+"|"+strconv.Itoa(propertyCapacity(f,role))+"|"+strconv.Itoa(capacity(f))+"|"+strconv.Itoa(inventoryUsed(f))
}

// All professions read the same recovery state; no offline decay or extra fees.
// v1|energy|hunger (higher is worse)|hydration|happiness.
func CharacterNeeds(owner address) string {
 f:=farms.get(owner)
 if f==nil {return "unclaimed"}
 return "v1|"+strconv.Itoa(f.energy)+"|"+strconv.Itoa(100-f.satiety)+"|"+strconv.Itoa(f.hydration)+"|"+strconv.Itoa(f.happiness)
}

func wheatYield(p plot) int {
 if p.fertilized {return 3}
 return 2
}

func fertilizeWheat(f *farm, slot int, now int64) string {
 if !validLand(f,slot)||propertyLandLocked(f,slot)||f.fertilizer<1 {return "fertilizer unavailable"}
 p:=&f.plots[slot]
 if p.ready<=now||p.fertilized {return "fertilizer unavailable"}
 f.fertilizer--
 p.fertilized=true
 return ""
}

func FertilizeWheat(cur realm,slot int) {
 f:=requireFarm(caller(cur))
 must(fertilizeWheat(f,slot,time.Now().Unix()))
 work(f)
}
func FertilizeWheatBatch(cur realm,mask int) {
 must(applyWheatBatch(caller(cur),"fertilize",mask,time.Now().Unix()))
}
func WheatCareState(owner address) string {
 f:=farms.get(owner)
 if f==nil {return "unclaimed"}
 out:="v1"
 for i:=0;i<landSize(f);i++ {
  p:=f.plots[i]
  out+="|"+strconv.FormatInt(p.ready,10)+","+strconv.FormatBool(p.watered)+","+strconv.FormatBool(p.fertilized)
 }
 return out
}
