package growhaven_v0_1_5_5

// Unexported operations are shared by the crossing entry points and deterministic
// VM tests. Only the crossing entry points obtain the caller and network time.
const irrigationCapacity = 6

func claimFarm(owner address) {
	if farms.get(owner) != nil { panic("already claimed") }
	if total >= maxBalance { panic("farm limit reached") }
	farms.set(owner,&farm{irrigationWater:irrigationCapacity,coins:20,seeds:6,cornSeeds:2,energy:100,satiety:100,hydration:100,happiness:100})
	farms.get(owner).cashFlows[0].grants=20
	total++;farmIndex.set(total,owner);issueCoin(20)
	f:=farms.get(owner);f.v013.rankingOwner=owner;syncWealthRank(f)
}

func requireFarm(owner address) *farm {
	f:=farms.get(owner)
	if f==nil { panic("claim a farm first") }
	return f
}

func plantCrop(f *farm, i int, now int64) {
	if !validLand(f,i){panic("invalid plot")}
	if f.seeds<1 || f.plots[i].ready!=0 || propertyLandLocked(f,i) { panic("plant unavailable") }
	f.seeds--
	f.plots[i]=plot{ready:now+estateSlotDuration(f,"land",i,farmPlantDuration(f,45)),care:cropCare{started:now}}
}

func waterCrop(f *farm, i int, now int64) {
	if !validLand(f,i){panic("invalid plot")}
	p:=&f.plots[i]
	if p.ready<=now || p.watered { panic("watering unavailable") }
	if f.irrigationWater<1 { panic("refill watering can") }
	f.irrigationWater--
	p.watered=true
	p.ready-=irrigationReduction(f,&p.care)
	if p.ready<now { p.ready=now }
}

func harvestCrop(f *farm, i int, now int64) {
	if !validLand(f,i){panic("invalid plot")}
	p:=f.plots[i]
	if p.ready==0 || p.ready>now { panic("not ready") }
	amount:=landCropYield(f,i,&p,now)
	kind:=landCropKind(&p)
	out:=stock(f,kind)
	if out==nil||amount<1||!canStore(f,amount)||*out>maxBalance-amount { panic("inventory limit exceeded") }
	finishSoil(f,i,p.fertilized)
	f.plots[i]=plot{}
	*out+=amount
	farmHarvestTool(f)
	if kind=="wheat"{f.tutorialHarvested=true}
	recordPrimaryProduction(f,"Farmer",now)
	recordDailyWork(f,now)
}

func buySeed(f *farm,now int64) {
	must(buySupply(f,"seed",1,now))
}


// Refills are always free, separate from personal Hydration and warehouse goods.
func refillIrrigation(f *farm){f.irrigationWater=irrigationCapacity}


// Each bounded batch is equivalent to the same individual actions, in ascending
// plot order and at the same network timestamp. Validate all plots and aggregate
// resource requirements before changing state. No caller-supplied timestamps.
const maxWheatBatch = 3
func wheatBatch(f *farm,action string,mask int,now int64)string{
 if mask<=0||mask>=(1<<landSize(f)){return "invalid plot mask"}
 if action!="plant"&&action!="water"&&action!="fertilize"&&action!="harvest"{return "invalid batch action"}
 count,yield:=0,0
 for i:=0;i<landSize(f);i++{
  if mask&(1<<i)==0{continue}
  count++
  p:=f.plots[i]
  switch action{
  case "plant":if p.ready!=0||propertyLandLocked(f,i){return "plant unavailable"}
  case "water":if p.ready<=now||p.watered{return "watering unavailable"}
  case "fertilize":if p.ready<=now||p.fertilized||propertyLandLocked(f,i){return "fertilizer unavailable"}
  case "harvest":if p.ready==0||p.ready>now{return "not ready"};n:=landCropYield(f,i,&p,now);if n<1{return "invalid land crop"};yield+=n
  }
 }
 if count>maxWheatBatch{return "batch limit"}
 switch action{
 case "plant":if f.seeds<count{return "insufficient seeds"}
 case "water":if f.irrigationWater<count{return "refill watering can"}
 case "fertilize":if f.fertilizer<count{return "fertilizer unavailable"}
 case "harvest":
  if !canStore(f,yield){return "inventory limit exceeded"}
  for i:=0;i<landSize(f);i++{if mask&(1<<i)!=0{n:=stock(f,landCropKind(&f.plots[i]));if n==nil||*n>maxBalance-yield{return "inventory limit exceeded"}}}
 }
 return ""
}
func applyWheatBatch(owner address,action string,mask int,now int64)string{
 f:=requireFarm(owner)
 if err:=wheatBatch(f,action,mask,now);err!=""{return err}
 for i:=0;i<landSize(f);i++{
  if mask&(1<<i)==0{continue}
  switch action{
  case "plant":plantCrop(f,i,now);work(f)
  case "water":waterCrop(f,i,now);work(f)
  case "fertilize":must(fertilizeWheat(f,i,now));work(f)
  case "harvest":harvestCrop(f,i,now);work(f);award(owner,0,2,now)
  }
 }
 return ""
}
