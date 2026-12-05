package world_full

import ("strconv"; "time")

// Productive animal state. Ownership is exclusively in the GRC721-backed ledger.
const henCost=12
const maxHens=3
type hen struct{ready int64;kind string;listingNonce int;listingPrice int;listingDeadline int64;listingStatus string}
var hens animalTable
var henCount int
func buyHen(owner address)(int,string){
 f:=farms.get(owner)
 if f==nil||f.coins<henCost||f.ownedHens>=maxHens||henCount>=maxBalance{return 0,"hen purchase unavailable"}
 slot:=freeAnimalSlot(f);if slot<0{return 0,"asset capacity"}
 if err:=mintProductive(owner,henCount+1);err!=""{return 0,err}
 f.coins-=henCost;spendCoin(henCost);f.cashFlows[2].investment+=int64(henCost);f.ownedHens++;henCount++
 f.animalIDs[slot]=henCount;f.achievements|=16
 hens.set(henCount,&hen{})
 return henCount,""
}
func feedHen(owner address,id int,now int64)string{
 h:=hens.get(id);f:=farms.get(owner)
 if h==nil||assetKind(h)!="hen"||assetOwner(id)!=owner||f==nil||h.ready!=0||h.listingPrice!=0||f.corn<1{return "hen feed unavailable"}
 if err:=ranchBatch(f,0);err!=""{return err}
 f.corn--;h.ready=now+workDuration(f,60);work(f);return ""
}
func collectHen(owner address,id int,now int64)string{
 h:=hens.get(id);f:=farms.get(owner)
 if h==nil||assetKind(h)!="hen"||assetOwner(id)!=owner||f==nil||h.ready==0||h.ready>now||!canStore(f,2)||f.eggs>maxBalance-2{return "hen collection unavailable"}
 h.ready=0;f.eggs+=2;recordDailyWork(f,now);work(f);award(owner,1,1,now);return ""
}
func transferHen(owner,recipient address,id int)string{
 h:=hens.get(id);a,b:=farms.get(owner),farms.get(recipient)
 if h==nil||assetKind(h)!="hen"||assetOwner(id)!=owner||h.ready!=0||owner==recipient||a==nil||b==nil||a.ownedHens<1||b.ownedHens>=maxHens{return "hen transfer unavailable"}
 return transferNFT(owner,owner,recipient,id)
}
func BuyHen(cur realm)int{owner:=caller(cur);f:=requireFarm(owner);if f.coins<henCost||f.ownedHens>=maxHens||henCount>=maxBalance||freeAnimalSlot(f)<0{panic("hen purchase unavailable")};initProductive(cur);id,err:=buyHen(owner);must(err);return id}
func FeedHen(cur realm,id int){must(feedHen(caller(cur),id,time.Now().Unix()))}
func CollectHen(cur realm,id int){must(collectHen(caller(cur),id,time.Now().Unix()))}
func TransferAsset(cur realm,id int,recipient address){must(transferProductive(caller(cur),recipient,id))}
func AssetCount()int{return henCount}
func Asset(id int)string{
 h:=hens.get(id);if h==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+assetKind(h)+"|"+string(assetOwner(id))+"|"+strconv.FormatInt(h.ready,10)
}

// A generic livestock job and an NFT-backed job consume the same production
// capacity. Owning animals is independent of the license; busy animals count
// until their output is collected, even after the timer elapses.
func ranchActive(f *farm)int{
 n:=0
 for i:=0;i<maxFacility;i++{if f.animalSlots[i]!=0{n++}}
 for i:=0;i<len(f.animalIDs);i++{id:=f.animalIDs[i];h:=hens.get(id);if id>0&&h!=nil&&h.ready!=0{n++}}
 return n
}
func ranchBatch(f *farm,slot int)string{
 active:=ranchActive(f)
 if active>=facility(f,"Rancher"){return "ranch production capacity"}
 // The first/basic slot is free. Starting a simultaneous additional job
 // or using a commercial slot under a secondary license pays once.
 if active>0&&slot==0{slot=1}
 return secondaryFee(f,"Rancher",slot)
}
func RanchCapacity(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 return "v1|"+strconv.Itoa(ranchActive(f))+"|"+strconv.Itoa(facility(f,"Rancher"))+"|"+strconv.Itoa(f.ownedHens)+"|"+strconv.Itoa(f.ownedCows)
}


// Explicit NFT IDs (not mutable portfolio positions). Zero is only a trailing
// sentinel. Mixed hen/cow operations obey the same shared Rancher job cap.
func productiveBatchPreflight(owner address,ids [3]int,feeding bool,now int64)string{
 f:=farms.get(owner);if f==nil{return "claim first"}
 count,feedCost,eggs,milk,fert:=0,0,0,0,0
 ended:=false
 for i:=0;i<len(ids);i++{
  id:=ids[i]
  if id==0{ended=true;continue}
  if ended||id<1{return "invalid productive batch IDs"}
  for j:=0;j<i;j++{if ids[j]==id{return "duplicate productive ID"}}
  h:=hens.get(id);if h==nil||assetOwner(id)!=owner{return "asset unavailable"}
  count++
  kind:=assetKind(h);if kind!="hen"&&kind!="cow"{return "invalid asset kind"}
  if feeding{
   if h.ready!=0||h.listingPrice!=0{return "asset busy or listed"}
   if kind=="hen"{feedCost++}else{feedCost+=2}
  }else{
   if h.ready==0||h.ready>now{return "asset not ready"}
   if kind=="hen"{eggs+=2}else{milk+=2;fert++}
  }
 }
 if count==0{return "empty productive batch"}
 if feeding{
  active:=ranchActive(f);if active+count>facility(f,"Rancher")||f.corn<feedCost{return "ranch feed or shared capacity unavailable"}
  fee:=0;if f.secondary=="Rancher"{fee=count;if active==0{fee--};fee*=secondaryBatchFee}
  if f.coins<fee{return "secondary business maintenance requires Coin"}
 }else if !canStore(f,eggs+milk+fert)||f.eggs>maxBalance-eggs||f.milk>maxBalance-milk||f.fertilizer>maxBalance-fert{return "inventory limit"}
 return ""
}
func applyProductiveBatch(owner address,ids [3]int,feeding bool,now int64)string{
 if err:=productiveBatchPreflight(owner,ids,feeding,now);err!=""{return err}
 for i:=0;i<len(ids)&&ids[i]!=0;i++{
  id:=ids[i];kind:=assetKind(hens.get(id))
  if feeding{if kind=="hen"{must(feedHen(owner,id,now))}else{must(feedCow(owner,id,now))}}else{if kind=="hen"{must(collectHen(owner,id,now))}else{must(collectCow(owner,id,now))}}
 }
 return ""
}
func FeedAssetsBatch(cur realm,first,second,third int){must(applyProductiveBatch(caller(cur),[3]int{first,second,third},true,time.Now().Unix()))}
func CollectAssetsBatch(cur realm,first,second,third int){must(applyProductiveBatch(caller(cur),[3]int{first,second,third},false,time.Now().Unix()))}
