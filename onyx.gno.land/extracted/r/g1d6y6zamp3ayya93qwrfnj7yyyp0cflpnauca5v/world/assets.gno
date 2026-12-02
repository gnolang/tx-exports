package world

import ("strconv"; "time")

// One productive asset class with unique realm-local IDs; NOT an NFT standard.
const henCost=12
const maxHens=3
type hen struct{owner address;ready int64}
var hens=make(map[int]*hen)
var henCount int
func buyHen(owner address)(int,string){
 f:=farms[owner]
 if f==nil||f.coins<henCost||f.ownedHens>=maxHens||henCount>=maxBalance{return 0,"hen purchase unavailable"}
 f.coins-=henCost;f.ownedHens++;henCount++
 hens[henCount]=&hen{owner:owner}
 return henCount,""
}
func feedHen(owner address,id int,now int64)string{
 h:=hens[id];f:=farms[owner]
 if h==nil||h.owner!=owner||f==nil||h.ready!=0||f.corn<1{return "hen feed unavailable"}
 f.corn--;h.ready=now+60;work(f);return ""
}
func collectHen(owner address,id int,now int64)string{
 h:=hens[id];f:=farms[owner]
 if h==nil||h.owner!=owner||f==nil||h.ready==0||h.ready>now||f.eggs>maxBalance-2{return "hen collection unavailable"}
 h.ready=0;f.eggs+=2;work(f);award(owner,1,1,now);return ""
}
func transferHen(owner,recipient address,id int)string{
 h:=hens[id];a,b:=farms[owner],farms[recipient]
 if h==nil||h.owner!=owner||h.ready!=0||owner==recipient||a==nil||b==nil||a.ownedHens<1||b.ownedHens>=maxHens{return "hen transfer unavailable"}
 a.ownedHens--;b.ownedHens++;h.owner=recipient;return ""
}
func BuyHen(cur realm)int{id,err:=buyHen(caller(cur));must(err);return id}
func FeedHen(cur realm,id int){must(feedHen(caller(cur),id,time.Now().Unix()))}
func CollectHen(cur realm,id int){must(collectHen(caller(cur),id,time.Now().Unix()))}
func TransferAsset(cur realm,id int,recipient address){must(transferHen(caller(cur),recipient,id))}
func AssetCount()int{return henCount}
func Asset(id int)string{
 h:=hens[id];if h==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|hen|"+string(h.owner)+"|"+strconv.FormatInt(h.ready,10)
}
