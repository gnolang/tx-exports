package world

import ("strconv"; "time")

const (
 commercialSlots = 3
 npcBuyLimit = 12
 npcSellLimit = 12
)

type cropSlot struct { ready int64; fertilized bool }

func caller(cur realm) address {
 if !cur.IsCurrent() { panic("invalid realm") }
 return cur.Previous().Address()
}

func SelectProfession(cur realm, role string) { must(selectProfession(requireFarm(caller(cur)),role)) }
func PlantCorn(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(plantCorn(f,slot,now));work(f) }
func FertilizeCorn(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(fertilizeCorn(f,slot,now));work(f) }
func HarvestCorn(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(harvestCorn(f,slot,now));work(f);award(owner,0,3,now) }
func Feed(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(feed(f,slot,now));work(f) }
func Collect(cur realm, slot int) { owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix();must(collect(f,slot,now));work(f);award(owner,1,1,now) }
func BuySupply(cur realm, item string, quantity int) { must(buySupply(requireFarm(caller(cur)),item,quantity,time.Now().Unix())) }
func SellProduce(cur realm, item string, quantity int) { must(sellProduce(requireFarm(caller(cur)),item,quantity,time.Now().Unix())) }

func must(err string) { if err!="" { panic(err) } }

func selectProfession(f *farm, role string) string {
 if role!="Farmer" && role!="Rancher" { return "invalid profession" }
 if f.profession!="" { return "profession already selected" }
 f.profession=role
 return ""
}
func slots(f *farm, role string) int { if f.profession==role { return commercialSlots }; return 1 }
func validSlot(f *farm,role string,slot int) bool { return slot>=0 && slot<slots(f,role) }
func plantCorn(f *farm,slot int,now int64) string {
 if !validSlot(f,"Farmer",slot)||f.cornSeeds<1 { return "plant unavailable" }
 if f.cornSlots[slot].ready!=0 { return "slot occupied" }
 f.cornSeeds--
 f.cornSlots[slot]=cropSlot{ready:now+70}
 return ""
}
func fertilizeCorn(f *farm,slot int,now int64) string {
 if !validSlot(f,"Farmer",slot)||f.fertilizer<1 { return "fertilizer unavailable" }
 p:=&f.cornSlots[slot]
 if p.ready<=now||p.fertilized { return "fertilizer unavailable" }
 f.fertilizer--
 p.fertilized=true
 return ""
}
func harvestCorn(f *farm,slot int,now int64) string {
 if !validSlot(f,"Farmer",slot) { return "invalid slot" }
 p:=f.cornSlots[slot]
 if p.ready==0||p.ready>now { return "not ready" }
 amount:=3
 if p.fertilized { amount++ }
 if f.corn>maxBalance-amount { return "inventory limit" }
 f.corn+=amount
 f.cornSlots[slot]=cropSlot{}
 return ""
}
func feed(f *farm,slot int,now int64) string {
 if !validSlot(f,"Rancher",slot)||f.corn<1 { return "feed unavailable" }
 if f.animalSlots[slot]!=0 { return "slot occupied" }
 f.corn--
 f.animalSlots[slot]=now+60
 return ""
}
func collect(f *farm,slot int,now int64) string {
 if !validSlot(f,"Rancher",slot) { return "invalid slot" }
 ready:=f.animalSlots[slot]
 if ready==0||ready>now { return "not ready" }
 if f.eggs>maxBalance-2||f.milk>=maxBalance||f.fertilizer>=maxBalance { return "inventory limit" }
 f.eggs+=2; f.milk++; f.fertilizer++
 f.animalSlots[slot]=0
 return ""
}
func stock(f *farm,item string) *int {
 switch item {
 case "wheat": return &f.wheat
 case "corn": return &f.corn
 case "eggs": return &f.eggs
 case "milk": return &f.milk
 case "fertilizer": return &f.fertilizer
 case "cornSeed": return &f.cornSeeds
 }
 return nil
}
func tradeItem(item string) bool { return item=="wheat"||item=="corn"||item=="eggs"||item=="milk"||item=="fertilizer" }
func npcPrice(item string,buy bool) int {
 if buy {
  switch item { case "cornSeed": return 7; case "corn": return 9; case "fertilizer": return 5 }
 } else {
  switch item { case "wheat": return 6; case "corn": return 7; case "eggs": return 5; case "milk": return 6; case "fertilizer": return 3 }
 }
 return 0
}
func quotas(f *farm,now int64) (int,int) {
 if f.npcDay!=now/86400 { return 0,0 }
 return f.npcBought,f.npcSold
}
func buySupply(f *farm,item string,n int,now int64) string {
 price:=npcPrice(item,true)
 count:=stock(f,item)
 bought,sold:=quotas(f,now)
 if n<=0||n>npcBuyLimit-bought||price==0||count==nil { return "NPC supply limit or invalid item" }
 if f.coins<n*price||*count>maxBalance-n { return "insufficient coin or inventory limit" }
 f.coins-=n*price; *count+=n
 f.npcDay=now/86400; f.npcBought=bought+n; f.npcSold=sold
 return ""
}
func sellProduce(f *farm,item string,n int,now int64) string {
 price:=npcPrice(item,false)
 count:=stock(f,item)
 bought,sold:=quotas(f,now)
 if n<=0||n>npcSellLimit-sold||price==0||count==nil { return "NPC purchase limit or invalid item" }
 if *count<n||f.coins+f.locked>maxBalance-n*price { return "insufficient stock or coin limit" }
 *count-=n; f.coins+=n*price
 f.npcDay=now/86400; f.npcBought=bought; f.npcSold=sold+n
 return ""
}
func sellWheatLimited(f *farm,now int64) { must(sellProduce(f,"wheat",f.wheat,now)) }

// Stable read methods for a future adapter; no mutable storage returned.
func Profession(owner address) string { f:=farms[owner];if f==nil{return "unclaimed"};return f.profession }
func Inventory(owner address) string {
 f:=farms[owner];if f==nil{return "unclaimed"}
 return "v2|"+f.profession+"|"+strconv.Itoa(f.coins)+","+strconv.Itoa(f.locked)+","+strconv.Itoa(f.seeds)+","+strconv.Itoa(f.wheat)+","+strconv.Itoa(f.cornSeeds)+","+strconv.Itoa(f.corn)+","+strconv.Itoa(f.eggs)+","+strconv.Itoa(f.milk)+","+strconv.Itoa(f.fertilizer)
}
func Production(owner address) string {
 f:=farms[owner];if f==nil{return "unclaimed"}
 result:="v1"
 for i:=0;i<commercialSlots;i++ { p:=f.cornSlots[i];result+="|"+strconv.FormatInt(p.ready,10)+","+strconv.FormatBool(p.fertilized)+","+strconv.FormatInt(f.animalSlots[i],10) }
 return result
}
