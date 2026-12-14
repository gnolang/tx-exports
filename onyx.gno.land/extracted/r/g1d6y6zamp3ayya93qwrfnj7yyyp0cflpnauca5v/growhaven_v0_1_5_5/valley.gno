package growhaven_v0_1_5_5

import (
	"strconv"
	"time"
	"gno.land/p/nt/avl/v0"
)

const (
	plotCount = 6
	maxBalance = 1000000000
)

type plot struct {
	kind string
	ready int64
	watered bool
	fertilized bool
	care cropCare
}

type farm struct {
    breedingJobs [2]breedingJob
    ranchFeedGoods [3]int
    ranchFeedJob ranchFeedJob
    ranchWater [2]int
    animalMedicine int
    farmToolIDs [18]int
    workshop workshopState
    pendingHenManure int
    pendingCowManure int
    henManure int
    cowManure int
    compostReady int64
    compostAmount int
    soil [maxLand+maxFacility]int
    pesticide int
    cropMedicine int
    straw int
    kitchenGoods [22]int
    cafe cafeState
    cafeDiningUntil int64
    nextKitchenWater int64
    cashFlows [5]cashFlow
    conversionSpent int64
    barterItems map[string]int
    irrigationWater int
    tutorialHarvested bool
    tutorialSold bool
    happiness int
    moodDay int64
    moodRestored int
    nextLeisure int64
    seasonClaim int64
    ownedCows int
    land int
    landExpansionIDs [maxLand-1]int
    facilityExpansionIDs [4][maxFacility-3]int
    warehouse int
    secondary string
    roleChanged int64
    secondaryChanged int64
    nextEnergyRecovery int64
    nextWaterRecovery int64
    nextMealRecovery int64
    dailyWorkDay int64
    dailyWorkCount int
    farmerSlots int
    rancherSlots int
    chefSlots int
    craftSlots int
    chefJobs [maxFacility]int64
    chefRecipes [maxFacility]string
    vegetableSlots [maxFacility]cropSlot
    namedSeeds [namedCropCount]int
    namedProduce [namedCropCount]int
    vegetableSeeds int
    vegetables int
    bread int
    soup int
    parts int
    furniture int
    equippedToolUses int
    equippedToolID int
    toolListingNonce int
    toolListingPrice int
    toolListingDeadline int64
    placedFences int
    placedFurniture int
    fenceSlots [12]bool
    v013 playerStateV013
    furnitureSlots [6]bool
    allowVisits bool
    orderReserved int
    acceptedOrders int
    buyerOrderIDs [10]int
    sellerOrderIDs [3]int
    makerBarterIDs [10]int
    tradeWeek int64
    tradePeers [10]address
    tradePeerCount int
    animalIDs [72]int
    ranchExpansion [3][3]int
    ownedColonies int
    hiveIDs [24]int
    hiveColonies [24]int
    honey int
    beeswax int
    apiaryWater int
    sugarSyrup int
    nftOperators [8]address
    achievements int
    craftJobs [maxFacility]craftJob
    wood int
    breakfast int
    tools int
    fences int
    woodReady int64
    vehicleID int
    vehicleUses int
    vehicleNonce int
    vehiclePrice int
    vehicleDeadline int64
    selectedCosmetic string
    recoveryDay int64
    barterLocked int
    dailyQuestDay int64
    communityQuestDay int64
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
	cornSlots [maxFacility]cropSlot
	animalSlots [maxFacility]int64
	npcDay int64
	npcSold int
	npcBought int
	seeds int
	wheat int
	plots [maxLand]plot
}

// Store independent farm records in a balanced tree instead of a global
// serialized native map. Values are private pointers; no mutable reference
// crosses the public realm boundary. The ordinal index preserves FarmPage.
type farmTable struct{ tree avl.Tree }
func (t *farmTable) get(owner address)*farm{
 v:=t.tree.Get(string(owner));if v==nil{return nil};return v.(*farm)
}
func (t *farmTable) set(owner address,f *farm){t.tree.Set(string(owner),f)}
type farmOrdinalTable struct{ tree avl.Tree }
func (t *farmOrdinalTable) get(i int)address{
 v:=t.tree.Get(strconv.Itoa(i));if v==nil{return address("")};return v.(address)
}
func (t *farmOrdinalTable) set(i int,owner address){t.tree.Set(strconv.Itoa(i),owner)}
var farms farmTable
var total int
var farmIndex farmOrdinalTable

func Claim(cur realm) {
	if !cur.IsCurrent() { panic("invalid realm") }
	requireCharacter(cur.Previous().Address())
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

// Refill the owner's watering can without Coin or inventory cost.
func RefillWater(cur realm){refillIrrigation(requireFarm(caller(cur)))}
func IrrigationState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(f.irrigationWater)+"|"+strconv.Itoa(irrigationCapacity)
}

func BuySeed(cur realm) {
	if !cur.IsCurrent() { panic("invalid realm") }
	buySeed(requireFarm(cur.Previous().Address()),time.Now().Unix())
}

func SellWheat(cur realm) {
	if !cur.IsCurrent() { panic("invalid realm") }
	sellWheatLimited(requireFarm(cur.Previous().Address()),time.Now().Unix())
}

func FarmCount() int { return total }

func Balance(owner address) string {
	f := farms.get(owner)
	if f == nil { return "unclaimed" }
	return strconv.Itoa(f.coins)+","+strconv.Itoa(f.seeds)+","+strconv.Itoa(f.wheat)
}

func PlotReady(owner address, i int) int64 {
	f:=requireFarm(owner);if !validLand(f,i){panic("invalid plot")};return f.plots[i].ready
}

func PlotWatered(owner address, i int) bool {
	f:=requireFarm(owner);if !validLand(f,i){panic("invalid plot")};return f.plots[i].watered
}

// Snapshot is read-only and uses Unix seconds. It exposes no mutable references.
func Snapshot(owner address) string {
	f := farms.get(owner)
	if f == nil { return "unclaimed" }
	result := "v1|" + Balance(owner)
	for i:=0; i<plotCount; i++ {
		p:=f.plots[i]
		result += "|" + strconv.FormatInt(p.ready,10) + "," + strconv.FormatBool(p.watered)
	}
	return result
}

func Render(path string) string {
	return "# Growhaven World\n\nFarms claimed: "+strconv.Itoa(total)+"\n\nClaim a farm, specialize, grow and process goods, trade, expand, complete village tasks and own productive animals. Coin is internal and not redeemable."
}

// Visiting is a gameplay permission, not confidentiality: public chain data
// remains readable by anyone. Clients must enforce this before entering a farm.
func SetVisitPermission(cur realm,allowed bool){requireFarm(caller(cur)).allowVisits=allowed}
func CanVisit(owner address)bool{f:=farms.get(owner);return f!=nil&&f.allowVisits}


// Bit i selects plot i; max three distinct plots in one atomic transaction.
func PlantBatch(cur realm,mask int){must(applyWheatBatch(caller(cur),"plant",mask,time.Now().Unix()))}
func WaterBatch(cur realm,mask int){must(applyWheatBatch(caller(cur),"water",mask,time.Now().Unix()))}
func HarvestBatch(cur realm,mask int){must(applyWheatBatch(caller(cur),"harvest",mask,time.Now().Unix()))}
func WheatBatchLimit()int{return maxWheatBatch}

// Unbounded record indexes use the same balanced storage as farm ownership.
// Zero-value tables are empty; missing keys preserve native-map defaults.
type orderTable struct{ tree avl.Tree }
func (t *orderTable) get(id int)*order{
 v:=t.tree.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*order)
}
func (t *orderTable) set(id int,v *order){t.tree.Set(strconv.Itoa(id),v)}
type barterTable struct{ tree avl.Tree }
func (t *barterTable) get(id int)*barter{
 v:=t.tree.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*barter)
}
func (t *barterTable) set(id int,v *barter){t.tree.Set(strconv.Itoa(id),v)}
type animalTable struct{ tree avl.Tree }
func (t *animalTable) get(id int)*hen{
 v:=t.tree.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*hen)
}
func (t *animalTable) set(id int,v *hen){t.tree.Set(strconv.Itoa(id),v)}
type propertyKindTable struct{ tree avl.Tree }
func (t *propertyKindTable) get(id int)string{
 v:=t.tree.Get(strconv.Itoa(id));if v==nil{return ""};return v.(string)
}
func (t *propertyKindTable) set(id int,v string){t.tree.Set(strconv.Itoa(id),v)}
type propertyListingTable struct{ tree avl.Tree }
func (t *propertyListingTable) get(id int)propertyListing{
 v:=t.tree.Get(strconv.Itoa(id));if v==nil{return propertyListing{}};return v.(propertyListing)
}
func (t *propertyListingTable) set(id int,v propertyListing){t.tree.Set(strconv.Itoa(id),v)}
