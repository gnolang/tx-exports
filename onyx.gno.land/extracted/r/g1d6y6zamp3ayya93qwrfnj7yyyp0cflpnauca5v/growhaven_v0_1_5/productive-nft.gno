package growhaven_v0_1_5

import ("strconv";"time";"encoding/base64";"gno.land/p/nt/grc721/v0")

// Canonical fresh-state productive ownership. GRC721 owns the sole owner record.
// Productive state stores kind and ready time; counts are derived bookkeeping.
// The Token and PrivateLedger pointers are never exposed to another realm.
// No registry/teller is published until cross-realm and wallet integration is reviewed.
const productiveName="Growhaven productive assets"
const productiveSymbol="GH_ASSET"
var productiveToken *grc721.Token
var productiveLedger *grc721.PrivateLedger

func initProductive(cur realm){
 if productiveToken!=nil{return}
 productiveToken,productiveLedger=grc721.NewToken(productiveName,productiveSymbol,0,cur)
}
func assetID(id int)grc721.TokenID{return grc721.TokenID(strconv.Itoa(id))}
func assetOwner(id int)address{
 if productiveToken==nil{return address("")}
 owner,err:=productiveToken.OwnerOf(assetID(id));if err!=nil{return address("")};return owner
}
func mintProductive(owner address,id int)string{
 if productiveLedger==nil{return "asset ledger unavailable"}
 if err:=productiveLedger.Mint(owner,assetID(id));err!=nil{return err.Error()}
 return ""
}
func transferNFT(spender,from,to address,id int)string{
 return moveProductive(spender,from,to,id,false)
}
// Only the private, fully validated purchase path may move a listed asset.
func moveProductive(spender,from,to address,id int,settlement bool)string{
 h:=hens.get(id);a,b:=farms.get(from),farms.get(to)
 if productiveLedger==nil||h==nil||assetOwner(id)!=from||h.ready!=0||h.care.manureReady!=0||h.bee.hive!=0||animalBreedingLocked(a,id)||(!settlement&&h.listingPrice!=0)||from==to||a==nil||b==nil{return "asset transfer unavailable"}
 sourceSlot,destSlot:=animalSlot(a,id),freeAnimalSlot(b)
 if sourceSlot<0||destSlot<0||animalSlot(b,id)>=0{return "asset index unavailable"}
 kind:=assetKind(h)
 if h.care.enabled&&b.profession!="Rancher"{return "managed livestock requires Rancher recipient"}
 switch kind{case "cow":if a.ownedCows<1||ranchClassUsage(b,1)>=ranchSpeciesCapacity(b,"cow"){return "cow capacity"};case "beeColony":if b.profession!="Rancher"||a.ownedColonies<1||b.ownedColonies>=ranchSpeciesCapacity(b,"beeColony"){return "colony capacity"};default:if a.ownedHens<1||ranchClassUsage(b,0)>=ranchSpeciesCapacity(b,"hen"){return "hen capacity"}}
 // Check every gameplay condition before invoking library mutation. Do not
 // publish raw ledger/tellers or rely on post-write panic hooks for locks.
 if err:=productiveLedger.TransferFrom(spender,from,to,assetID(id));err!=nil{return err.Error()}
 a.animalIDs[sourceSlot]=0;b.animalIDs[destSlot]=id
 switch kind{case "cow":a.ownedCows--;b.ownedCows++;case "beeColony":a.ownedColonies--;b.ownedColonies++;default:a.ownedHens--;b.ownedHens++}
 return ""
}
func approveNFT(owner,to address,id int)string{
 if productiveLedger==nil||hens.get(id)==nil||assetOwner(id)!=owner{return "approval unavailable"}
 if err:=productiveLedger.Approve(owner,to,assetID(id));err!=nil{return err.Error()};return ""
}
func approveAllNFT(owner,operator address,approved bool)string{
 f:=farms.get(owner)
 if productiveLedger==nil||f==nil||!operator.IsValid()||operator==owner{return "approval unavailable"}
 found,free:=-1,-1
 for i:=0;i<len(f.nftOperators);i++{
  if f.nftOperators[i]==operator{found=i}
  if f.nftOperators[i]==address("")&&free<0{free=i}
 }
 if approved&&found>=0{return ""}
 if !approved&&found<0{return ""}
 if approved&&free<0{return "operator approval limit"}
 if err:=productiveLedger.SetApprovalForAll(owner,operator,approved);err!=nil{return err.Error()}
 if approved{f.nftOperators[free]=operator}else{f.nftOperators[found]=address("")}
 return ""
}
func parseTokenID(tid string)int{
 if len(tid)<1||len(tid)>10{panic("invalid token id")}
 id,err:=strconv.Atoi(tid);if err!=nil||id<1||id>maxBalance||strconv.Itoa(id)!=tid{panic("invalid token id")};return id
}
// GRC721-backed query/write facade. A raw pointer is deliberately not exported.
func GetName()string{return productiveName}
func GetSymbol()string{return productiveSymbol}
func CollectionID()string{if productiveToken==nil{return ""};return productiveToken.ID()}
func TotalSupply()int64{if productiveToken==nil{return 0};return productiveToken.TotalSupply()}
func OwnerOf(tid string)address{owner:=assetOwner(parseTokenID(tid));if owner==address(""){panic("asset missing")};return owner}
func BalanceOf(owner address)int64{if productiveToken==nil{return 0};n,err:=productiveToken.BalanceOf(owner);if err!=nil{panic(err.Error())};return n}
func GetApproved(tid string)address{
 id:=parseTokenID(tid);if assetOwner(id)==address(""){panic("asset missing")}
 a,err:=productiveToken.GetApproved(assetID(id));if err!=nil{return address("")};return a
}
func IsApprovedForAll(owner,operator address)bool{if productiveToken==nil{return false};return productiveToken.IsApprovedForAll(owner,operator)}
func Approve(cur realm,to address,tid string){must(approveNFT(caller(cur),to,parseTokenID(tid)))}
func SetApprovalForAll(cur realm,operator address,approved bool){must(approveAllNFT(caller(cur),operator,approved))}
func TransferFrom(cur realm,from,to address,tid string){must(transferNFT(caller(cur),from,to,parseTokenID(tid)))}


// Bounded per-farm enumeration is only an index; the GRC721 owner is authoritative.
func freeAnimalSlot(f *farm)int{for i:=0;i<len(f.animalIDs);i++{if f.animalIDs[i]==0{return i}};return -1}
func animalSlot(f *farm,id int)int{if id<1{return -1};for i:=0;i<len(f.animalIDs);i++{if f.animalIDs[i]==id{return i}};return -1}
func OwnerAssets(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<len(f.animalIDs);i++{
  id:=f.animalIDs[i]
  if id>0&&assetOwner(id)==owner{out+="|"+strconv.Itoa(id)}
 }
 return out
}
func ApprovedOperators(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<len(f.nftOperators);i++{if f.nftOperators[i]!=address(""){out+="|"+string(f.nftOperators[i])}}
 return out
}
func RevokeApproval(cur realm,tid string){must(approveNFT(caller(cur),address(""),parseTokenID(tid)))}
// Deterministic metadata: no external URL, mutable user-provided metadata or raw ledger access.
func AssetMetadata(tid string)string{
 id:=parseTokenID(tid);h:=hens.get(id);if h==nil{return "missing"}
 if assetKind(h)=="beeColony"{return "v1|beeColony|1|flowers,water|75|honey,beeswax"}
 if assetKind(h)=="cow"{return "v1|cow|1|2 corn|120|2 milk,2 cowManure"}
 return "v1|hen|1|1 corn|60|2 eggs"
}


// Immutable class artwork. Exact repository SVG bytes are embedded as base64;
// the browser/IPFS mirror is optional and cannot change this on-chain image.
const henImageBase64="PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMjAgMzIwIiByb2xlPSJpbWciIGFyaWEtbGFiZWw9IkhlbiI+PGRlZnM+PGxpbmVhckdyYWRpZW50IGlkPSJiZyIgeDI9IjAiIHkyPSIxIj48c3RvcCBzdG9wLWNvbG9yPSIjZWRmMGRiIi8+PHN0b3Agb2Zmc2V0PSIxIiBzdG9wLWNvbG9yPSIjYjhjYzlmIi8+PC9saW5lYXJHcmFkaWVudD48L2RlZnM+PHJlY3Qgd2lkdGg9IjMyMCIgaGVpZ2h0PSIzMjAiIHJ4PSIyNCIgZmlsbD0idXJsKCNiZykiLz48Y2lyY2xlIGN4PSIxNjAiIGN5PSIxMzMiIHI9IjEwNyIgZmlsbD0iI2ZmZjJkMCIgb3BhY2l0eT0iLjQiLz48cGF0aCBkPSJNMCAyMjNxNzctMjEgMTYwIDB0MTYwIDB2OTdIMFoiIGZpbGw9IiNhNmJjODciIG9wYWNpdHk9Ii41NSIvPjxyZWN0IHg9IjE2IiB5PSIxNiIgd2lkdGg9IjI4OCIgaGVpZ2h0PSIyODgiIHJ4PSIxMiIgZmlsbD0ibm9uZSIgc3Ryb2tlPSIjNmQ5MDY0IiBzdHJva2Utb3BhY2l0eT0iLjQiLz48ZWxsaXBzZSBjeD0iMTYwIiBjeT0iMjI0IiByeD0iMTAwIiByeT0iMTgiIGZpbGw9IiMyMzQ1MmMiIG9wYWNpdHk9Ii4yIi8+PHBhdGggZD0iTTEyNCAxODR2MjltNDMtMjl2MjltLTQzIDAtMTIgN20xMi03IDEzIDVtMzAtNS0xMCA3bTEwLTcgMTIgNSIgc3Ryb2tlPSIjYTU2YzMyIiBzdHJva2Utd2lkdGg9IjciIHN0cm9rZS1saW5lY2FwPSJyb3VuZCIvPjxwYXRoIGQ9Ik0xMDcgMTUxIDY3IDEwNSA3MyAxNTcgOTkgMTgyWiIgZmlsbD0iI2RjYzk5ZiIvPjxlbGxpcHNlIGN4PSIxNDQiIGN5PSIxNTUiIHJ4PSI2NiIgcnk9IjQ3IiBmaWxsPSIjZmZmNWQ4Ii8+PHBhdGggZD0iTTEwMiAxNDhxNDEtMzIgNjUgNy0xOSAzNy01NSAyM1oiIGZpbGw9IiNlMmQxYWMiLz48ZWxsaXBzZSBjeD0iMTkxIiBjeT0iMTA5IiByeD0iMzQiIHJ5PSI0MCIgZmlsbD0iI2ZmZjhkZiIvPjxwYXRoIGQ9Ik0xNzMgNzdxLTktMjUgNi0yNiAxMCAyIDExIDE2IDktMjUgMjEtMTAgNSA4IDIgMjQiIGZpbGw9IiNiZTUwNDUiLz48cGF0aCBkPSJtMjE5IDEwOCAyOCAxMi0yOCAxMFoiIGZpbGw9IiNlNmFlNGIiLz48Y2lyY2xlIGN4PSIyMDQiIGN5PSIxMDEiIHI9IjQiIGZpbGw9IiMyNjM3MmEiLz48cGF0aCBkPSJNMjA5IDEzMXEtMTAgMTkgNSAxOCA5LTEgOC0xNyIgZmlsbD0iI2M0NWQ0ZSIvPjxwYXRoIGQ9Ik0zNCAyNzBoMjUyIiBzdHJva2U9IiM3MTkyNjQiIHN0cm9rZS1vcGFjaXR5PSIuNiIvPjx0ZXh0IHg9IjE2MCIgeT0iMjg5IiB0ZXh0LWFuY2hvcj0ibWlkZGxlIiBmb250LWZhbWlseT0ic3lzdGVtLXVpLHNhbnMtc2VyaWYiIGZvbnQtc2l6ZT0iMTEiIGxldHRlci1zcGFjaW5nPSIzIiBmaWxsPSIjMzg1YzQwIj5HUk9XSEFWRU48L3RleHQ+PC9zdmc+Cg=="
const cowImageBase64="PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMjAgMzIwIiByb2xlPSJpbWciIGFyaWEtbGFiZWw9IkNvdyI+PGRlZnM+PGxpbmVhckdyYWRpZW50IGlkPSJiZyIgeDI9IjAiIHkyPSIxIj48c3RvcCBzdG9wLWNvbG9yPSIjZWRmMGRiIi8+PHN0b3Agb2Zmc2V0PSIxIiBzdG9wLWNvbG9yPSIjYjhjYzlmIi8+PC9saW5lYXJHcmFkaWVudD48L2RlZnM+PHJlY3Qgd2lkdGg9IjMyMCIgaGVpZ2h0PSIzMjAiIHJ4PSIyNCIgZmlsbD0idXJsKCNiZykiLz48Y2lyY2xlIGN4PSIxNjAiIGN5PSIxMzMiIHI9IjEwNyIgZmlsbD0iI2ZmZjJkMCIgb3BhY2l0eT0iLjQiLz48cGF0aCBkPSJNMCAyMjNxNzctMjEgMTYwIDB0MTYwIDB2OTdIMFoiIGZpbGw9IiNhNmJjODciIG9wYWNpdHk9Ii41NSIvPjxyZWN0IHg9IjE2IiB5PSIxNiIgd2lkdGg9IjI4OCIgaGVpZ2h0PSIyODgiIHJ4PSIxMiIgZmlsbD0ibm9uZSIgc3Ryb2tlPSIjNmQ5MDY0IiBzdHJva2Utb3BhY2l0eT0iLjQiLz48ZWxsaXBzZSBjeD0iMTYwIiBjeT0iMjI0IiByeD0iMTAwIiByeT0iMTgiIGZpbGw9IiMyMzQ1MmMiIG9wYWNpdHk9Ii4yIi8+PHBhdGggZD0iTTkxIDE3NHY0MW0zNS00MHY0Mm02MS00M3Y0Mm0yNy00NHYzOCIgc3Ryb2tlPSIjZGZjZGFlIiBzdHJva2Utd2lkdGg9IjE3IiBzdHJva2UtbGluZWNhcD0icm91bmQiLz48cGF0aCBkPSJNOTEgMjExdjltMzUtN3Y4bTYxLTl2OW0yNy0xM3Y5IiBzdHJva2U9IiM1NTQ5M2UiIHN0cm9rZS13aWR0aD0iMTciIHN0cm9rZS1saW5lY2FwPSJyb3VuZCIvPjxyZWN0IHg9IjY3IiB5PSIxMDAiIHdpZHRoPSIxNTUiIGhlaWdodD0iODgiIHJ4PSIzMSIgZmlsbD0iI2YzZTZjOSIvPjxwYXRoIGQ9Ik04NyAxMTFxMzQtMjQgNDggNmwtOSAzMC00MC04Wm02MSA1OXE3LTM0IDQ0LTMxbDIwIDIyLTE0IDIzWiIgZmlsbD0iIzY5NTg0YiIvPjxlbGxpcHNlIGN4PSIyMTgiIGN5PSIxMjAiIHJ4PSI0MCIgcnk9IjQ4IiBmaWxsPSIjZWVlMWM0Ii8+PHBhdGggZD0iTTE5NSA4MSAxODEgNjAgMTgxIDkxbTUwLTkgMTMtMjMgMSAzNSIgZmlsbD0iI2RmYmM4MCIgc3Ryb2tlPSIjYWI4YjU1IiBzdHJva2Utd2lkdGg9IjIiLz48ZWxsaXBzZSBjeD0iMTg1IiBjeT0iMTAyIiByeD0iMjAiIHJ5PSI5IiBmaWxsPSIjYjA5YjdlIi8+PGVsbGlwc2UgY3g9IjI0OCIgY3k9IjEwMSIgcng9IjIwIiByeT0iOSIgZmlsbD0iI2IwOWI3ZSIvPjxlbGxpcHNlIGN4PSIyMTkiIGN5PSIxMzkiIHJ4PSIyOSIgcnk9IjE5IiBmaWxsPSIjZDZhNTliIi8+PGcgZmlsbD0iIzM0MmQyNSI+PGNpcmNsZSBjeD0iMjA2IiBjeT0iMTEyIiByPSI0Ii8+PGNpcmNsZSBjeD0iMjMyIiBjeT0iMTEyIiByPSI0Ii8+PGNpcmNsZSBjeD0iMjEwIiBjeT0iMTQwIiByPSIzIi8+PGNpcmNsZSBjeD0iMjI4IiBjeT0iMTQwIiByPSIzIi8+PC9nPjxwYXRoIGQ9Ik0zNCAyNzBoMjUyIiBzdHJva2U9IiM3MTkyNjQiIHN0cm9rZS1vcGFjaXR5PSIuNiIvPjx0ZXh0IHg9IjE2MCIgeT0iMjg5IiB0ZXh0LWFuY2hvcj0ibWlkZGxlIiBmb250LWZhbWlseT0ic3lzdGVtLXVpLHNhbnMtc2VyaWYiIGZvbnQtc2l6ZT0iMTEiIGxldHRlci1zcGFjaW5nPSIzIiBmaWxsPSIjMzg1YzQwIj5HUk9XSEFWRU48L3RleHQ+PC9zdmc+Cg=="

// Exists accepts the same canonical decimal token IDs as OwnerOf.
func Exists(tid string)bool{return assetOwner(parseTokenID(tid))!=address("")}
func AssetImageURI(tid string)string{
 id:=parseTokenID(tid);h:=hens.get(id)
 if h==nil||assetOwner(id)==address(""){panic("asset missing")}
 if assetKind(h)=="beeColony"{return "data:image/svg+xml;base64,"+apiaryArtBase64(false)}
 if assetKind(h)=="cow"{return "data:image/svg+xml;base64,"+cowImageBase64}
 return "data:image/svg+xml;base64,"+henImageBase64
}
// All variable text is either validated decimal ID or fixed class literals.
// Ownership, approval, production timer and listing are intentionally excluded:
// metadata must not change when an animal is fed, listed or transferred.
func TokenMetadataJSON(tid string)string{
 id:=parseTokenID(tid);h:=hens.get(id)
 if h==nil||assetOwner(id)==address(""){panic("asset missing")}
 kind,name,feed,seconds,output:="hen","Hen","1 corn","60","2 eggs"
 if assetKind(h)=="cow"{kind,name,feed,seconds,output="cow","Cow","2 corn","120","2 milk,2 cowManure"}
 if assetKind(h)=="beeColony"{kind,name,feed,seconds,output="beeColony","Bee Colony","flowers,water","75","honey,beeswax"}
 return `{"name":"Growhaven `+name+" #"+tid+`","description":"Growhaven productive `+kind+`. Class artwork; production and ownership are governed by the realm.","image":"`+AssetImageURI(tid)+`","properties":{"schema":"growhaven.productive.v1","realm":"gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_5","token_id":"`+tid+`"},"attributes":[{"trait_type":"Kind","value":"`+kind+`"},{"trait_type":"Level","value":1},{"trait_type":"Feed","value":"`+feed+`"},{"trait_type":"Production seconds","value":`+seconds+`},{"trait_type":"Output","value":"`+output+`"}]}`
}
// Read-only URI facade; no arbitrary URI setter, external callback or mutable
// metadata ledger. This does not by itself establish wallet/indexer support.
func TokenURI(tid string)string{
 return "data:application/json;base64,"+base64.StdEncoding.EncodeToString([]byte(TokenMetadataJSON(tid)))
}

// A listing locks the actual NFT in its owner's ledger, without a second owner
// record or custody address. Buyer payment and ownership settle in one call.
// Nonces prevent purchasing a replacement listing with an old signed quote.
const maxAssetPrice = 100000
func listAsset(owner address,id,price int,ttl,now int64)(int,string){
 h:=hens.get(id)
 if h==nil||farms.get(owner)==nil||assetOwner(id)!=owner||h.ready!=0||h.care.manureReady!=0||h.bee.hive!=0||animalBreedingLocked(farms.get(owner),id)||h.listingPrice!=0||price<1||price>maxAssetPrice||ttl<60||ttl>604800||h.listingNonce>=maxBalance{return 0,"asset listing unavailable"}
 h.listingNonce++;h.listingPrice=price;h.listingDeadline=now+ttl;h.listingStatus="OPEN"
 return h.listingNonce,""
}
func closeAssetListing(owner address,id,nonce int,now int64,expire bool)string{
 h:=hens.get(id)
 if h==nil||h.listingPrice==0||h.listingNonce!=nonce{return "listing unavailable"}
 if expire{
  if now<h.listingDeadline{return "listing not expired"}
  h.listingStatus="EXPIRED"
 }else{
  if assetOwner(id)!=owner{return "listing owner required"}
  h.listingStatus="CANCELLED"
 }
 h.listingPrice=0;h.listingDeadline=0
 return ""
}
func buyListedAsset(buyer address,id,nonce,price int,now int64)string{
 h:=hens.get(id);b:=farms.get(buyer)
 if h==nil||b==nil||h.listingPrice==0||h.listingNonce!=nonce||h.listingPrice!=price||now>=h.listingDeadline{return "listing unavailable"}
 owner:=assetOwner(id);s:=farms.get(owner)
 if buyer==owner||s==nil||b.coins<price||s.coins+s.locked>maxBalance-price{return "asset payment unavailable"}
 // All payment and capacity conditions are checked before the single ownership
 // mutation. The ledger uses the real owner only in this locked sale path.
 if err:=moveProductive(owner,owner,buyer,id,true);err!=""{return err}
 b.coins-=price;s.coins+=price;syncWealthRank(b);syncWealthRank(s)
 b.cashFlows[2].playerPurchases+=int64(price);s.cashFlows[2].playerSales+=int64(price)
 h.listingPrice=0;h.listingDeadline=0;h.listingStatus="COMPLETED"
 return ""
}
func ListAsset(cur realm,id,price int,ttl int64)int{
 nonce,err:=listAsset(caller(cur),id,price,ttl,time.Now().Unix());must(err);return nonce
}
func CancelAssetListing(cur realm,id,nonce int){must(closeAssetListing(caller(cur),id,nonce,time.Now().Unix(),false))}
func ExpireAssetListing(cur realm,id,nonce int){must(closeAssetListing(caller(cur),id,nonce,time.Now().Unix(),true))}
func BuyListedAsset(cur realm,id,nonce,price int){must(buyListedAsset(caller(cur),id,nonce,price,time.Now().Unix()))}
// v1|nonce|status|currentOwner|price|deadline. A zero price means no lock.
// Elapsed OPEN listings remain locked until cancelled or explicitly expired.
func AssetListing(id int)string{
 h:=hens.get(id);if h==nil{return "missing"}
 status:=h.listingStatus;if status==""{status="NONE"}
 return "v1|"+strconv.Itoa(h.listingNonce)+"|"+status+"|"+string(assetOwner(id))+"|"+strconv.Itoa(h.listingPrice)+"|"+strconv.FormatInt(h.listingDeadline,10)
}
func AssetMarketTerms()string{return "v1|1|"+strconv.Itoa(maxAssetPrice)+"|60|604800"}

// Scalar alias, not an exported Token or Teller capability.
func ID()string{return CollectionID()}
func AssetTerms(kind string)string{
 switch kind{
 case "hen":return "v1|"+strconv.Itoa(henCost)+"|"+strconv.Itoa(maxHens)+"|1|60|eggs,2"
 case "cow":return "v1|"+strconv.Itoa(cowCost)+"|"+strconv.Itoa(maxCows)+"|2|120|milk,2;cowManure,2"
 case "beeColony":return "v1|"+strconv.Itoa(colonyCost)+"|"+strconv.Itoa(maxApiaryHives)+"|1|75|honey,2;beeswax,1"
 };return "invalid"
}
// v1|id,kind,ready,listingNonce,listingPrice,listingDeadline|...
func AssetPortfolio(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 for i:=0;i<len(f.animalIDs);i++{
  id:=f.animalIDs[i];h:=hens.get(id)
  if id>0&&h!=nil&&assetOwner(id)==owner{
   out+="|"+strconv.Itoa(id)+","+assetKind(h)+","+strconv.FormatInt(h.ready,10)+","+strconv.Itoa(h.listingNonce)+","+strconv.Itoa(h.listingPrice)+","+strconv.FormatInt(h.listingDeadline,10)
  }
 }
 return out
}
// At most 25 consecutive IDs per scan; sparse pages may be empty.
// v1|nextCursor|id,kind,owner,nonce,price,deadline|...; cursor 0 means end.
func assetMarketPage(start,limit int,now int64)string{
 if start<1||start>maxBalance||limit<1||limit>25{return "invalid"}
 if start>henCount{return "v1|0"}
 end:=start+limit-1;if end>henCount{end=henCount}
 next:=0;if end<henCount{next=end+1}
 out:="v1|"+strconv.Itoa(next)
 for id:=start;id<=end;id++{
  h:=hens.get(id)
  if h!=nil&&h.listingPrice>0&&now<h.listingDeadline{
   out+="|"+strconv.Itoa(id)+","+assetKind(h)+","+string(assetOwner(id))+","+strconv.Itoa(h.listingNonce)+","+strconv.Itoa(h.listingPrice)+","+strconv.FormatInt(h.listingDeadline,10)
  }
 }
 return out
}
func AssetMarketPage(start,limit int)string{return assetMarketPage(start,limit,time.Now().Unix())}

// Separate collection: animal IDs and their existing ABI/portfolio stay intact.
// The private GRC721 ledger is the only owner authority for an activated tool.
var toolToken *grc721.Token
var toolLedger *grc721.PrivateLedger
var toolSequence int
const toolImageBase64="PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMjAgMzIwIiByb2xlPSJpbWciIGFyaWEtbGFiZWw9IkZhcm0gdG9vbHMiPjxkZWZzPjxsaW5lYXJHcmFkaWVudCBpZD0iYmciIHgyPSIwIiB5Mj0iMSI+PHN0b3Agc3RvcC1jb2xvcj0iI2VkZjBkYiIvPjxzdG9wIG9mZnNldD0iMSIgc3RvcC1jb2xvcj0iI2I4Y2M5ZiIvPjwvbGluZWFyR3JhZGllbnQ+PC9kZWZzPjxyZWN0IHdpZHRoPSIzMjAiIGhlaWdodD0iMzIwIiByeD0iMjQiIGZpbGw9InVybCgjYmcpIi8+PGNpcmNsZSBjeD0iMTYwIiBjeT0iMTMzIiByPSIxMDciIGZpbGw9IiNmZmYyZDAiIG9wYWNpdHk9Ii40Ii8+PHBhdGggZD0iTTAgMjIzcTc3LTIxIDE2MCAwdDE2MCAwdjk3SDBaIiBmaWxsPSIjYTZiYzg3IiBvcGFjaXR5PSIuNTUiLz48cmVjdCB4PSIxNiIgeT0iMTYiIHdpZHRoPSIyODgiIGhlaWdodD0iMjg4IiByeD0iMTIiIGZpbGw9Im5vbmUiIHN0cm9rZT0iIzZkOTA2NCIgc3Ryb2tlLW9wYWNpdHk9Ii40Ii8+PGVsbGlwc2UgY3g9IjE2MCIgY3k9IjIyNCIgcng9IjEwMCIgcnk9IjE4IiBmaWxsPSIjMjM0NTJjIiBvcGFjaXR5PSIuMiIvPjxnIHRyYW5zZm9ybT0icm90YXRlKDI5IDE2MCAxNTApIj48cmVjdCB4PSIxNTEiIHk9IjY0IiB3aWR0aD0iMTgiIGhlaWdodD0iMTQxIiByeD0iOSIgZmlsbD0iI2E2Nzk0YiIvPjxwYXRoIGQ9Ik0xMzAgNzBoNjB2MjRoLTYweiIgZmlsbD0iIzgxOTM5MSIgc3Ryb2tlPSIjNTY2OTY3IiBzdHJva2Utd2lkdGg9IjMiLz48cGF0aCBkPSJNMTQyIDIwNGgzNnYxNXEtMTggMjctMzYgMFoiIGZpbGw9IiNhYWI3YjAiIHN0cm9rZT0iIzUzNjk2MyIgc3Ryb2tlLXdpZHRoPSIzIi8+PC9nPjxnIHRyYW5zZm9ybT0icm90YXRlKC0zMyAxNjAgMTU1KSI+PHJlY3QgeD0iMTUyIiB5PSI4MCIgd2lkdGg9IjE2IiBoZWlnaHQ9IjEyNiIgcng9IjgiIGZpbGw9IiNhNTc5NGQiLz48cGF0aCBkPSJNMTIxIDc5cTM0LTI1IDc1IDBsLTggMjBoLTU4WiIgZmlsbD0iIzkxYTM5YSIgc3Ryb2tlPSIjNTM2OTYzIiBzdHJva2Utd2lkdGg9IjMiLz48cGF0aCBkPSJNMTMwIDk4djIwbTE2LTIwdjI0bTE2LTI0djI0bTE2LTI0djIwIiBzdHJva2U9IiM1MzY5NjMiIHN0cm9rZS13aWR0aD0iNiIgc3Ryb2tlLWxpbmVjYXA9InJvdW5kIi8+PC9nPjxwYXRoIGQ9Ik0zNCAyNzBoMjUyIiBzdHJva2U9IiM3MTkyNjQiIHN0cm9rZS1vcGFjaXR5PSIuNiIvPjx0ZXh0IHg9IjE2MCIgeT0iMjg5IiB0ZXh0LWFuY2hvcj0ibWlkZGxlIiBmb250LWZhbWlseT0ic3lzdGVtLXVpLHNhbnMtc2VyaWYiIGZvbnQtc2l6ZT0iMTEiIGxldHRlci1zcGFjaW5nPSIzIiBmaWxsPSIjMzg1YzQwIj5HUk9XSEFWRU48L3RleHQ+PC9zdmc+Cg=="
func initTools(cur realm){
 if toolToken!=nil{return}
 toolToken,toolLedger=grc721.NewToken("Growhaven equipped tools","GH_TOOL",0,cur)
}
func toolOwner(id int)address{
 if toolToken==nil||id<1{return address("")}
 a,e:=toolToken.OwnerOf(assetID(id));if e!=nil{return address("")};return a
}
func equipUniqueTool(owner address)string{
 f:=farms.get(owner)
 if f==nil||f.tools<1||f.equippedToolID!=0||f.equippedToolUses!=0||toolSequence>=maxBalance||toolLedger==nil{return "tool unavailable"}
 id:=toolSequence+1
 if e:=toolLedger.Mint(owner,assetID(id));e!=nil{return e.Error()}
 must(equipTool(f));toolSequence=id;f.equippedToolID=id;f.toolListingNonce=0;f.toolListingPrice=0;f.toolListingDeadline=0
 return ""
}
func consumeToolCharge(f *farm){
 if f.equippedToolUses<1||f.toolListingPrice!=0{panic("tool charge unavailable")}
 // Unit-level stock fixtures may call equipTool directly. All public activation
 // paths mint first. A live tool burns at zero, never reuses its ID.
 if f.equippedToolUses==1&&f.equippedToolID!=0{
  if toolLedger==nil||toolOwner(f.equippedToolID)==address(""){panic("tool ledger inconsistent")}
  if e:=toolLedger.Burn(assetID(f.equippedToolID));e!=nil{panic(e.Error())}
  f.equippedToolID=0;f.toolListingNonce=0;f.toolListingPrice=0;f.toolListingDeadline=0
 }
 f.equippedToolUses--
}
func toolFarmIdle(f *farm)bool{
 for i:=0;i<maxLand;i++{if f.plots[i].ready!=0{return false}}
 return idleRole(f,"Farmer")&&idleRole(f,"Rancher")&&idleRole(f,"Chef")&&idleRole(f,"Craftsman")
}
func moveTool(owner,to address,id int)string{return moveToolForSale(owner,to,id,false)}
func moveToolForSale(owner,to address,id int,settlement bool)string{
 if farmToolRecords.get(id)!=nil{return moveFarmTool(owner,to,id,settlement)}
 a,b:=farms.get(owner),farms.get(to)
 if toolLedger==nil||a==nil||b==nil||owner==to||toolOwner(id)!=owner||a.equippedToolID!=id||a.equippedToolUses<1||a.equippedToolUses>toolCharges||b.equippedToolID!=0||b.equippedToolUses!=0||(!settlement&&a.toolListingPrice!=0)||!toolFarmIdle(a)||!toolFarmIdle(b){return "tool transfer unavailable"}
 if e:=toolLedger.TransferFrom(owner,owner,to,assetID(id));e!=nil{return e.Error()}
 b.equippedToolID=id;b.equippedToolUses=a.equippedToolUses;b.toolListingNonce=a.toolListingNonce;b.toolListingPrice=0;b.toolListingDeadline=0
 a.equippedToolID=0;a.equippedToolUses=0;a.toolListingNonce=0;a.toolListingPrice=0;a.toolListingDeadline=0
 return ""
}
func TransferTool(cur realm,to address,tid string){must(moveTool(caller(cur),to,parseTokenID(tid)))}
func ToolCollectionID()string{if toolToken==nil{return ""};return toolToken.ID()}
func ToolTotalSupply()int64{if toolToken==nil{return 0};return toolToken.TotalSupply()}
func ToolOwnerOf(tid string)address{a:=toolOwner(parseTokenID(tid));if a==address(""){panic("tool missing")};return a}
func ToolExists(tid string)bool{return toolOwner(parseTokenID(tid))!=address("")}
func EquippedTool(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 if f.equippedToolID==0{return "none"}
 if toolOwner(f.equippedToolID)!=owner{panic("tool ledger inconsistent")}
 return "v1|"+strconv.Itoa(f.equippedToolID)+"|"+strconv.Itoa(f.equippedToolUses)+"|"+strconv.Itoa(toolCharges)
}
func ToolDurability(tid string)int{
 id:=parseTokenID(tid);owner:=toolOwner(id);f:=farms.get(owner)
 if r:=farmToolRecords.get(id);r!=nil&&owner!=address(""){return r.uses}
 if f==nil||f.equippedToolID!=id{panic("tool missing")}
 return f.equippedToolUses
}
func ToolMetadataJSON(tid string)string{
 if !ToolExists(tid){panic("tool missing")}
 if r:=farmToolRecords.get(parseTokenID(tid));r!=nil{return farmToolMetadata(tid,r)}
 return `{"name":"Growhaven Tool #`+tid+`","description":"Equipped farm tool with consumable durability. Live charges are read from ToolDurability.","image":"data:image/svg+xml;base64,`+toolImageBase64+`","properties":{"schema":"growhaven.tool.v1","realm":"gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_5","collection":"GH_TOOL","token_id":"`+tid+`"},"attributes":[{"trait_type":"Maximum charges","value":10},{"trait_type":"Work reduction seconds","value":10}]}`
}
func ToolTokenURI(tid string)string{return "data:application/json;base64,"+base64.StdEncoding.EncodeToString([]byte(ToolMetadataJSON(tid)))}

// Listings lock the equipped tool, not the rest of the farm. While listed,
// production receives no tool bonus and repair is disabled. Expiry does not
// unlock the tool until cancellation or explicit expiry settlement.
// The nonce follows the NFT through transfers and never resets for a live ID.
func listTool(owner address,id,price int,ttl,now int64)(int,string){
 if r:=farmToolRecords.get(id);r!=nil{return listFarmTool(owner,id,r,price,ttl,now)}
 f:=farms.get(owner)
 if f==nil||toolOwner(id)!=owner||f.equippedToolID!=id||f.equippedToolUses<1||f.toolListingPrice!=0||f.toolListingNonce>=maxBalance||!toolFarmIdle(f)||price<1||price>maxAssetPrice||ttl<60||ttl>604800{return 0,"tool listing unavailable"}
 f.toolListingNonce++;f.toolListingPrice=price;f.toolListingDeadline=now+ttl
 return f.toolListingNonce,""
}
func closeToolListing(actor address,id,nonce int,now int64,expire bool)string{
 if r:=farmToolRecords.get(id);r!=nil{return closeFarmToolListing(actor,id,r,nonce,now,expire)}
 owner:=toolOwner(id);f:=farms.get(owner)
 if f==nil||f.equippedToolID!=id||f.toolListingPrice==0||f.toolListingNonce!=nonce{return "tool listing unavailable"}
 if expire{if now<f.toolListingDeadline{return "tool listing not expired"}}else if actor!=owner{return "tool listing owner required"}
 f.toolListingPrice=0;f.toolListingDeadline=0;return ""
}
func buyListedTool(buyer address,id,nonce,price int,now int64)string{
 if r:=farmToolRecords.get(id);r!=nil{return buyFarmTool(buyer,id,r,nonce,price,now)}
 owner:=toolOwner(id);a,b:=farms.get(owner),farms.get(buyer)
 if a==nil||b==nil||owner==buyer||a.equippedToolID!=id||a.toolListingPrice==0||a.toolListingNonce!=nonce||a.toolListingPrice!=price||now>=a.toolListingDeadline||b.coins<price||a.coins+a.locked>maxBalance-price{return "tool purchase unavailable"}
 if err:=moveToolForSale(owner,buyer,id,true);err!=""{return err}
 b.coins-=price;a.coins+=price;syncWealthRank(b);syncWealthRank(a)
 b.cashFlows[4].playerPurchases+=int64(price);a.cashFlows[4].playerSales+=int64(price)
 return ""
}
func ListTool(cur realm,tid string,price int,ttl int64)int{n,e:=listTool(caller(cur),parseTokenID(tid),price,ttl,time.Now().Unix());must(e);return n}
func CancelToolListing(cur realm,tid string,nonce int){must(closeToolListing(caller(cur),parseTokenID(tid),nonce,time.Now().Unix(),false))}
func ExpireToolListing(cur realm,tid string,nonce int){must(closeToolListing(caller(cur),parseTokenID(tid),nonce,time.Now().Unix(),true))}
func BuyListedTool(cur realm,tid string,nonce,price int){must(buyListedTool(caller(cur),parseTokenID(tid),nonce,price,time.Now().Unix()))}
func ToolMarketTerms()string{return AssetMarketTerms()}
// v1|owner|charges|nonce|price|deadline. Zero price indicates unlocked.
func ToolListing(tid string)string{
 id:=parseTokenID(tid);owner:=toolOwner(id);f:=farms.get(owner)
 if r:=farmToolRecords.get(id);r!=nil&&owner!=address(""){return "v1|"+string(owner)+"|"+strconv.Itoa(r.uses)+"|"+strconv.Itoa(r.nonce)+"|"+strconv.Itoa(r.price)+"|"+strconv.FormatInt(r.deadline,10)}
 if f==nil||f.equippedToolID!=id{return "missing"}
 return "v1|"+string(owner)+"|"+strconv.Itoa(f.equippedToolUses)+"|"+strconv.Itoa(f.toolListingNonce)+"|"+strconv.Itoa(f.toolListingPrice)+"|"+strconv.FormatInt(f.toolListingDeadline,10)
}
// At most 25 consecutive IDs, including burned or unlisted IDs. Cursor 0=end.
func toolMarketPage(start,limit int,now int64)string{
 if start<1||start>maxBalance||limit<1||limit>25{return "invalid"}
 if start>toolSequence{return "v1|0"}
 end:=start+limit-1;if end>toolSequence{end=toolSequence}
 next:=0;if end<toolSequence{next=end+1}
 out:="v1|"+strconv.Itoa(next)
 for id:=start;id<=end;id++{
  owner:=toolOwner(id);f:=farms.get(owner)
  if r:=farmToolRecords.get(id);r!=nil{if f!=nil&&r.price>0&&now<r.deadline{out+="|"+strconv.Itoa(id)+","+string(owner)+","+strconv.Itoa(r.uses)+","+strconv.Itoa(r.nonce)+","+strconv.Itoa(r.price)+","+strconv.FormatInt(r.deadline,10)};continue}
  if f!=nil&&f.equippedToolID==id&&f.toolListingPrice>0&&now<f.toolListingDeadline{
   out+="|"+strconv.Itoa(id)+","+string(owner)+","+strconv.Itoa(f.equippedToolUses)+","+strconv.Itoa(f.toolListingNonce)+","+strconv.Itoa(f.toolListingPrice)+","+strconv.FormatInt(f.toolListingDeadline,10)
  }
 }
 return out
}
func ToolMarketPage(start,limit int)string{return toolMarketPage(start,limit,time.Now().Unix())}

// Paid expansion entitlements only. Base farm land and profession capacity are
// not saleable. The ledger is authoritative; arrays are bounded slot indexes.
var propertyToken *grc721.Token
var propertyLedger *grc721.PrivateLedger
var propertySequence int
var propertyKinds propertyKindTable
const landImageBase64="PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMjAgMzIwIiByb2xlPSJpbWciIGFyaWEtbGFiZWw9IkZhcm1sYW5kIj48ZGVmcz48bGluZWFyR3JhZGllbnQgaWQ9ImJnIiB4Mj0iMCIgeTI9IjEiPjxzdG9wIHN0b3AtY29sb3I9IiNlZGYwZGIiLz48c3RvcCBvZmZzZXQ9IjEiIHN0b3AtY29sb3I9IiNiOGNjOWYiLz48L2xpbmVhckdyYWRpZW50PjwvZGVmcz48cmVjdCB3aWR0aD0iMzIwIiBoZWlnaHQ9IjMyMCIgcng9IjI0IiBmaWxsPSJ1cmwoI2JnKSIvPjxjaXJjbGUgY3g9IjE2MCIgY3k9IjEzMyIgcj0iMTA3IiBmaWxsPSIjZmZmMmQwIiBvcGFjaXR5PSIuNCIvPjxwYXRoIGQ9Ik0wIDIyM3E3Ny0yMSAxNjAgMHQxNjAgMHY5N0gwWiIgZmlsbD0iI2E2YmM4NyIgb3BhY2l0eT0iLjU1Ii8+PHJlY3QgeD0iMTYiIHk9IjE2IiB3aWR0aD0iMjg4IiBoZWlnaHQ9IjI4OCIgcng9IjEyIiBmaWxsPSJub25lIiBzdHJva2U9IiM2ZDkwNjQiIHN0cm9rZS1vcGFjaXR5PSIuNCIvPjxlbGxpcHNlIGN4PSIxNjAiIGN5PSIyMjQiIHJ4PSIxMDAiIHJ5PSIxOCIgZmlsbD0iIzIzNDUyYyIgb3BhY2l0eT0iLjIiLz48cGF0aCBkPSJtNDQgMTU1IDExNS01OCAxMTcgNTd2MzFsLTExNyA2MC0xMTUtNjBaIiBmaWxsPSIjODc2NDQ1Ii8+PHBhdGggZD0ibTQ0IDE1NSAxMTUtNTggMTE3IDU3LTExNyA2MFoiIGZpbGw9IiNhOGJmNzIiLz48cGF0aCBkPSJtNjQgMTU0IDk1LTQ3IDk2IDQ3LTk2IDQ2WiIgZmlsbD0iIzliNzE0OCIvPjxnIHN0cm9rZT0iI2QwYTQ2YiIgc3Ryb2tlLXdpZHRoPSI0Ij48cGF0aCBkPSJtODQgMTQ2IDk2IDQ2bS02OS02MCA5NiA0Nm0tNjktNjAgOTYgNDciLz48L2c+PGcgc3Ryb2tlPSIjNjA4NzQ4IiBzdHJva2Utd2lkdGg9IjQiIGZpbGw9IiM3OGExNTMiPjxwYXRoIGQ9Ik0xMDIgMTQwdi0xOG0wIDlxLTE0LTE4LTE0LTcgMCA4IDE0IDhtMCAwcTE0LTE4IDE0LTcgMCA4LTE0IDgiLz48cGF0aCBkPSJNMTI2IDEyOHYtMThtMCA5cS0xNC0xOC0xNC03IDAgOCAxNCA4bTAgMHExNC0xOCAxNC03IDAgOC0xNCA4Ii8+PHBhdGggZD0iTTE1MCAxMTZ2LTE4bTAgOXEtMTQtMTgtMTQtNyAwIDggMTQgOG0wIDBxMTQtMTggMTQtNyAwIDgtMTQgOCIvPjxwYXRoIGQ9Ik0xMzEgMTU0di0xOG0wIDlxLTE0LTE4LTE0LTcgMCA4IDE0IDhtMCAwcTE0LTE4IDE0LTcgMCA4LTE0IDgiLz48cGF0aCBkPSJNMTU1IDE0MnYtMThtMCA5cS0xNC0xOC0xNC03IDAgOCAxNCA4bTAgMHExNC0xOCAxNC03IDAgOC0xNCA4Ii8+PHBhdGggZD0iTTE3OSAxMzB2LTE4bTAgOXEtMTQtMTgtMTQtNyAwIDggMTQgOG0wIDBxMTQtMTggMTQtNyAwIDgtMTQgOCIvPjxwYXRoIGQ9Ik0xNjAgMTY4di0xOG0wIDlxLTE0LTE4LTE0LTcgMCA4IDE0IDhtMCAwcTE0LTE4IDE0LTcgMCA4LTE0IDgiLz48cGF0aCBkPSJNMTg0IDE1NnYtMThtMCA5cS0xNC0xOC0xNC03IDAgOCAxNCA4bTAgMHExNC0xOCAxNC03IDAgOC0xNCA4Ii8+PHBhdGggZD0iTTIwOCAxNDR2LTE4bTAgOXEtMTQtMTgtMTQtNyAwIDggMTQgOG0wIDBxMTQtMTggMTQtNyAwIDgtMTQgOCIvPjwvZz48cGF0aCBkPSJNMzQgMjcwaDI1MiIgc3Ryb2tlPSIjNzE5MjY0IiBzdHJva2Utb3BhY2l0eT0iLjYiLz48dGV4dCB4PSIxNjAiIHk9IjI4OSIgdGV4dC1hbmNob3I9Im1pZGRsZSIgZm9udC1mYW1pbHk9InN5c3RlbS11aSxzYW5zLXNlcmlmIiBmb250LXNpemU9IjExIiBsZXR0ZXItc3BhY2luZz0iMyIgZmlsbD0iIzM4NWM0MCI+R1JPV0hBVkVOPC90ZXh0Pjwvc3ZnPgo="
const facilityImageBase64="PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMjAgMzIwIiByb2xlPSJpbWciIGFyaWEtbGFiZWw9IlByb2R1Y3Rpb24gZmFjaWxpdHkiPjxkZWZzPjxsaW5lYXJHcmFkaWVudCBpZD0iYmciIHgyPSIwIiB5Mj0iMSI+PHN0b3Agc3RvcC1jb2xvcj0iI2VkZjBkYiIvPjxzdG9wIG9mZnNldD0iMSIgc3RvcC1jb2xvcj0iI2I4Y2M5ZiIvPjwvbGluZWFyR3JhZGllbnQ+PC9kZWZzPjxyZWN0IHdpZHRoPSIzMjAiIGhlaWdodD0iMzIwIiByeD0iMjQiIGZpbGw9InVybCgjYmcpIi8+PGNpcmNsZSBjeD0iMTYwIiBjeT0iMTMzIiByPSIxMDciIGZpbGw9IiNmZmYyZDAiIG9wYWNpdHk9Ii40Ii8+PHBhdGggZD0iTTAgMjIzcTc3LTIxIDE2MCAwdDE2MCAwdjk3SDBaIiBmaWxsPSIjYTZiYzg3IiBvcGFjaXR5PSIuNTUiLz48cmVjdCB4PSIxNiIgeT0iMTYiIHdpZHRoPSIyODgiIGhlaWdodD0iMjg4IiByeD0iMTIiIGZpbGw9Im5vbmUiIHN0cm9rZT0iIzZkOTA2NCIgc3Ryb2tlLW9wYWNpdHk9Ii40Ii8+PGVsbGlwc2UgY3g9IjE2MCIgY3k9IjIyNCIgcng9IjEwMCIgcnk9IjE4IiBmaWxsPSIjMjM0NTJjIiBvcGFjaXR5PSIuMiIvPjxwYXRoIGQ9Im03MiAxMTEgMTAwLTI3IDc2IDM5djg1bC0xMDAgMjctNzYtNDBaIiBmaWxsPSIjZDZjMDk3Ii8+PHBhdGggZD0ibTE3MiA4NCA3NiAzOXY4NWwtNzYtMzlaIiBmaWxsPSIjYjRhMTdlIi8+PHBhdGggZD0ibTU4IDExNCA5Mi02MyAxMTEgNjgtOTAgMzFaIiBmaWxsPSIjYjM2NTQ2Ii8+PHBhdGggZD0ibTE1MCA1MSAxMTEgNjgtMTUgMjAtNzUtNDhaIiBmaWxsPSIjODY0YjM4Ii8+PHBhdGggZD0ibTEwMCAxNjAgMzktMTJ2NjhsLTM5LTIwWiIgZmlsbD0iIzc3NWQ0MCIvPjxwYXRoIGQ9Im0xNzggMTQ3IDI3IDE0djI5bC0yNy0xNFptMzYgMTkgMjEgMTJ2MjZsLTIxLTExWiIgZmlsbD0iIzU5N2I3MyIvPjxwYXRoIGQ9Ik0zNCAyNzBoMjUyIiBzdHJva2U9IiM3MTkyNjQiIHN0cm9rZS1vcGFjaXR5PSIuNiIvPjx0ZXh0IHg9IjE2MCIgeT0iMjg5IiB0ZXh0LWFuY2hvcj0ibWlkZGxlIiBmb250LWZhbWlseT0ic3lzdGVtLXVpLHNhbnMtc2VyaWYiIGZvbnQtc2l6ZT0iMTEiIGxldHRlci1zcGFjaW5nPSIzIiBmaWxsPSIjMzg1YzQwIj5HUk9XSEFWRU48L3RleHQ+PC9zdmc+Cg=="
func initProperty(cur realm){
 if propertyToken!=nil{return}
 propertyToken,propertyLedger=grc721.NewToken("Growhaven expansion rights","GH_PROPERTY",0,cur)
}
func propertyOwner(id int)address{
 if propertyToken==nil||id<1{return address("")}
 a,e:=propertyToken.OwnerOf(assetID(id));if e!=nil{return address("")};return a
}
func propertyBounds(kind string)(int,int){
 if kind=="land"{return 1,maxLand}
 if validRole(kind){return 3,maxFacility}
 return 0,0
}
func propertyCapacity(f *farm,kind string)int{
 if kind=="land"{return landSize(f)}
 if !validRole(kind){return 0}
 // Investment survives a change of profession; only the primary role may
 // use or transfer the invested capacity. Secondary/basic slots stay intact.
 n:=0
 switch kind{case "Farmer":n=f.farmerSlots;case "Rancher":n=f.rancherSlots;case "Chef":n=f.chefSlots;case "Craftsman":n=f.craftSlots}
 if n==0{return 3};return n
}
func setPropertyCapacity(f *farm,kind string,n int){
 switch kind{case "land":f.land=n;case "Farmer":f.farmerSlots=n;case "Rancher":f.rancherSlots=n;case "Chef":f.chefSlots=n;case "Craftsman":f.craftSlots=n;default:panic("invalid property class")}
}
func propertySlot(f *farm,kind string,index int)*int{
 if kind=="land"{if index<0||index>=len(f.landExpansionIDs){return nil};return &f.landExpansionIDs[index]}
 if !validRole(kind)||index<0||index>=maxFacility-3{return nil}
 return &f.facilityExpansionIDs[roleIndex(kind)-1][index]
}
func buyProperty(owner address,kind string)string{
 f:=farms.get(owner);base,limit:=propertyBounds(kind)
 if f==nil||base==0||propertyLedger==nil||propertySequence>=maxBalance{return "property unavailable"}
 n:=propertyCapacity(f,kind)
 if n<base||n>=limit||propertyTailListed(f,kind){return "property capacity"}
 if kind=="land"&&!hasStarterLand(f){return "claim Farmer land NFT first"}
 price:=landCost
 if kind!="land"{price=facilityCost;if f.profession!=kind{return "primary profession required"}}
 if f.coins<price{return "insufficient coin"}
 slot:=propertySlot(f,kind,n-base);if slot==nil||*slot!=0{return "property index unavailable"}
 id:=propertySequence+1
 if e:=propertyLedger.Mint(owner,assetID(id));e!=nil{return e.Error()}
 if kind=="land"{must(expandLand(f))}else{must(upgradeFacility(f,kind))}
 propertySequence=id;propertyKinds.set(id,kind);*slot=id
 return ""
}
func moveProperty(owner,to address,id int)string{return movePropertyForSale(owner,to,id,false)}
func movePropertyForSale(owner,to address,id int,settlement bool)string{
 a,b:=farms.get(owner),farms.get(to);kind:=propertyKinds.get(id);base,limit:=propertyBounds(kind)
 if isStarterProperty(kind){return "starter property non-transferable"}
 if referralCosmeticKind(kind){return "referral cosmetic non-transferable"}
 if kind=="fence"{return moveFenceNFT(owner,to,id,settlement)}
 if kind=="beehive"{return moveBeehive(owner,to,id,settlement)}
 if ranchExpansionIndex(kind)>=0{return moveRanchExpansion(owner,to,id,settlement)}
 if a==nil||b==nil||owner==to||base==0||propertyLedger==nil||propertyOwner(id)!=owner{return "property transfer unavailable"}
 an,bn:=propertyCapacity(a,kind),propertyCapacity(b,kind)
 if an<=base||an>limit||bn<base||bn>=limit||(!settlement&&propertyListings.get(id).price!=0)||propertyTailListed(b,kind){return "property capacity"}
 from,toSlot:=propertySlot(a,kind,an-base-1),propertySlot(b,kind,bn-base)
 if from==nil||toSlot==nil||*from!=id||*toSlot!=0{return "only last expansion may transfer"}
 if kind=="land"{
  // The purchased right represents one portable capacity unit, not land
  // coordinates. The physical tail plot must be empty before removal.
  if !hasStarterLand(a)||!hasStarterLand(b){return "Farmer land title required"}
  if a.plots[an-1].ready!=0||b.plots[bn].ready!=0{return "plot occupied"}
 }else{
  if a.profession!=kind||b.profession!=kind||!idleRole(a,kind)||!idleRole(b,kind){return "facility transfer requires idle primary businesses"}
 }
 if e:=propertyLedger.TransferFrom(owner,owner,to,assetID(id));e!=nil{return e.Error()}
 *from=0;*toSlot=id;setPropertyCapacity(a,kind,an-1);setPropertyCapacity(b,kind,bn+1)
 record:=propertyListings.get(id);if record.price!=0{record.price=0;record.deadline=0;propertyListings.set(id,record)}
 return ""
}
func TransferProperty(cur realm,to address,tid string){must(moveProperty(caller(cur),to,parseTokenID(tid)))}
func PropertyCollectionID()string{if propertyToken==nil{return ""};return propertyToken.ID()}
func PropertyTotalSupply()int64{if propertyToken==nil{return 0};return propertyToken.TotalSupply()}
func PropertyExists(tid string)bool{return propertyOwner(parseTokenID(tid))!=address("")}
func PropertyOwnerOf(tid string)address{a:=propertyOwner(parseTokenID(tid));if a==address(""){panic("property missing")};return a}
// v1|id|class|owner|installed slot (zero-based)|usable under current license.
func PropertyState(tid string)string{
 id:=parseTokenID(tid);owner:=propertyOwner(id);kind:=propertyKinds.get(id);f:=farms.get(owner);base,limit:=propertyBounds(kind)
 if isStarterProperty(kind){if f==nil||!hasStarterProperty(f)||f.workshop.starterLand!=id{panic("starter property index inconsistent")};return "v1|"+tid+"|"+kind+"|"+string(owner)+"|0|true"}
 if referralCosmeticKind(kind){return referralCosmeticState(owner,id,kind)}
 if kind=="fence"{return fencePropertyState(owner,id)}
 if kind=="beehive"{return beehivePropertyState(owner,id)}
 if ranchExpansionIndex(kind)>=0{return ranchExpansionState(owner,id,kind)}
 if f==nil||base==0{return "missing"}
 for i:=0;i<limit-base;i++{
  slot:=propertySlot(f,kind,i)
  if slot!=nil&&*slot==id{
   return "v1|"+tid+"|"+kind+"|"+string(owner)+"|"+strconv.Itoa(base+i)+"|"+strconv.FormatBool((kind=="land"||f.profession==kind)&&propertyListings.get(id).price==0)
  }
 }
 panic("property index inconsistent")
}
func PropertyPortfolio(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 out:="v1"
 if hasStarterProperty(f){out+="|"+strconv.Itoa(f.workshop.starterLand)+","+starterPropertyKind(f.profession)+",0"}
 out+=fencePortfolioRows(owner,f)+referralCosmeticRows(owner,f)
 for k:=0;k<len(ranchExpansionKinds);k++{for i:=0;i<3;i++{id:=f.ranchExpansion[k][i];if id!=0{if propertyOwner(id)!=owner{panic("ranch expansion index inconsistent")};out+="|"+strconv.Itoa(id)+","+ranchExpansionKinds[k]+","+strconv.Itoa(i+2)}}}
 for i:=0;i<len(f.hiveIDs);i++{id:=f.hiveIDs[i];if id!=0{if propertyOwner(id)!=owner{panic("hive index inconsistent")};out+="|"+strconv.Itoa(id)+",beehive,"+strconv.Itoa(i)}}
 for _,kind:=range [5]string{"land","Farmer","Rancher","Chef","Craftsman"}{
  base,limit:=propertyBounds(kind)
  for i:=0;i<limit-base;i++{slot:=propertySlot(f,kind,i);if slot!=nil&&*slot!=0{if propertyOwner(*slot)!=owner{panic("property index inconsistent")};out+="|"+strconv.Itoa(*slot)+","+kind+","+strconv.Itoa(base+i)}}
 }
 return out
}
func PropertyMetadataJSON(tid string)string{
 id:=parseTokenID(tid);if propertyOwner(id)==address(""){panic("property missing")}
 kind:=propertyKinds.get(id);if isStarterProperty(kind){return starterPropertyMetadata(tid,kind)};if kind=="fence"{return fenceMetadata(tid)};if referralCosmeticKind(kind){return referralCosmeticMetadata(tid,kind)};name,image:="Farmland expansion",estateArtBase64("land")
 if kind=="beehive"{name="Beehive";image=apiaryArtBase64(true)}else if ranchExpansionIndex(kind)>=0{name=ranchExpansionName(kind);image=estateArtBase64(kind)}else if kind!="land"{if !validRole(kind){panic("invalid property class")};name=kind+" facility expansion";image=estateArtBase64(kind)}
 return `{"name":"Growhaven `+name+" #"+tid+`","description":"One portable paid expansion right, subject to gameplay capacity and transfer limits.","image":"data:image/svg+xml;base64,`+image+`","properties":{"schema":"growhaven.property.v1","realm":"gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_5","collection":"GH_PROPERTY","token_id":"`+tid+`"},"attributes":[{"trait_type":"Kind","value":"`+kind+`"},{"trait_type":"Capacity units","value":1}]}`
}
func PropertyTokenURI(tid string)string{return "data:application/json;base64,"+base64.StdEncoding.EncodeToString([]byte(PropertyMetadataJSON(tid)))}

// A reserved tail expansion is unavailable for new production or additional
// upgrades until the listing closes. Existing base rights stay usable.
type propertyListing struct{nonce int;price int;deadline int64}
var propertyListings propertyListingTable
func propertyTailListed(f *farm,kind string)bool{
 base,limit:=propertyBounds(kind);n:=propertyCapacity(f,kind)
 if base==0||n<=base||n>limit{return false}
 slot:=propertySlot(f,kind,n-base-1)
 return slot!=nil&&*slot!=0&&propertyListings.get(*slot).price!=0
}
func propertyLandLocked(f *farm,slot int)bool{return slot==landSize(f)-1&&propertyTailListed(f,"land")}
func listProperty(owner address,id,price int,ttl,now int64)(int,string){
 f:=farms.get(owner);kind:=propertyKinds.get(id);base,limit:=propertyBounds(kind);r:=propertyListings.get(id)
 if isStarterProperty(kind){return 0,"starter property non-transferable"}
 if referralCosmeticKind(kind){return 0,"referral cosmetic non-transferable"}
 if kind=="fence"{return listFenceNFT(owner,id,price,ttl,now)}
 if kind=="beehive"{return listBeehive(owner,id,price,ttl,now)}
 if ranchExpansionIndex(kind)>=0{return listRanchExpansion(owner,id,price,ttl,now)}
 if f==nil||base==0||propertyOwner(id)!=owner||r.price!=0||r.nonce>=maxBalance||price<1||price>maxAssetPrice||ttl<60||ttl>604800{return 0,"property listing unavailable"}
 n:=propertyCapacity(f,kind);if n<=base||n>limit{return 0,"property capacity"}
 slot:=propertySlot(f,kind,n-base-1);if slot==nil||*slot!=id{return 0,"only last expansion may list"}
 if kind=="land"{if f.plots[n-1].ready!=0{return 0,"plot occupied"}}else if f.profession!=kind||!idleRole(f,kind){return 0,"facility unavailable"}
 r.nonce++;r.price=price;r.deadline=now+ttl;propertyListings.set(id,r)
 return r.nonce,""
}
func closePropertyListing(actor address,id,nonce int,now int64,expire bool)string{
 owner:=propertyOwner(id);r:=propertyListings.get(id)
 if owner==address("")||r.price==0||r.nonce!=nonce{return "property listing unavailable"}
 if expire{if now<r.deadline{return "property listing not expired"}}else if actor!=owner{return "property listing owner required"}
 r.price=0;r.deadline=0;propertyListings.set(id,r);return ""
}
func buyListedProperty(buyer address,id,nonce,price int,now int64)string{
 owner:=propertyOwner(id);a,b:=farms.get(owner),farms.get(buyer);r:=propertyListings.get(id)
 if a==nil||b==nil||owner==buyer||r.price==0||r.nonce!=nonce||r.price!=price||now>=r.deadline||b.coins<price||a.coins+a.locked>maxBalance-price{return "property purchase unavailable"}
 if err:=movePropertyForSale(owner,buyer,id,true);err!=""{return err}
 b.coins-=price;a.coins+=price;syncWealthRank(b);syncWealthRank(a)
 role:=1;if propertyKinds.get(id)=="fence"{role=1}else if propertyKinds.get(id)=="beehive"||ranchExpansionIndex(propertyKinds.get(id))>=0{role=2}else if propertyKinds.get(id)!="land"{role=roleIndex(propertyKinds.get(id))}
 b.cashFlows[role].playerPurchases+=int64(price);a.cashFlows[role].playerSales+=int64(price)
 return ""
}
func ListProperty(cur realm,tid string,price int,ttl int64)int{n,e:=listProperty(caller(cur),parseTokenID(tid),price,ttl,time.Now().Unix());must(e);return n}
func CancelPropertyListing(cur realm,tid string,nonce int){must(closePropertyListing(caller(cur),parseTokenID(tid),nonce,time.Now().Unix(),false))}
func ExpirePropertyListing(cur realm,tid string,nonce int){must(closePropertyListing(caller(cur),parseTokenID(tid),nonce,time.Now().Unix(),true))}
func BuyListedProperty(cur realm,tid string,nonce,price int){must(buyListedProperty(caller(cur),parseTokenID(tid),nonce,price,time.Now().Unix()))}
func PropertyMarketTerms()string{return AssetMarketTerms()}
// v1|kind|owner|nonce|price|deadline. Zero price means not reserved.
func PropertyListing(tid string)string{
 id:=parseTokenID(tid);owner:=propertyOwner(id);if owner==address(""){return "missing"}
 r:=propertyListings.get(id)
 return "v1|"+propertyKinds.get(id)+"|"+string(owner)+"|"+strconv.Itoa(r.nonce)+"|"+strconv.Itoa(r.price)+"|"+strconv.FormatInt(r.deadline,10)
}
func propertyMarketPage(start,limit int,now int64)string{
 if start<1||start>maxBalance||limit<1||limit>25{return "invalid"}
 if start>propertySequence{return "v1|0"}
 end:=start+limit-1;if end>propertySequence{end=propertySequence}
 next:=0;if end<propertySequence{next=end+1}
 out:="v1|"+strconv.Itoa(next)
 for id:=start;id<=end;id++{
  r:=propertyListings.get(id)
  if r.price>0&&now<r.deadline{
   owner:=propertyOwner(id);if owner!=address(""){out+="|"+strconv.Itoa(id)+","+propertyKinds.get(id)+","+string(owner)+","+strconv.Itoa(r.nonce)+","+strconv.Itoa(r.price)+","+strconv.FormatInt(r.deadline,10)}
  }
 }
 return out
}
func PropertyMarketPage(start,limit int)string{return propertyMarketPage(start,limit,time.Now().Unix())}
// Farm cart: a specialized logistics asset, not a second general speed boost.
// One cart per farm. Crafting consumes existing wood and parts; no Coin grant.
const vehicleWood=8
const vehicleParts=4
const vehicleCharges=10
var vehicleToken *grc721.Token
var vehicleLedger *grc721.PrivateLedger
var vehicleSequence int
const vehicleImageBase64="PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMjAgMzIwIiByb2xlPSJpbWciIGFyaWEtbGFiZWw9IkZhcm0gdmVoaWNsZSI+PGRlZnM+PGxpbmVhckdyYWRpZW50IGlkPSJiZyIgeDI9IjAiIHkyPSIxIj48c3RvcCBzdG9wLWNvbG9yPSIjZWRmMGRiIi8+PHN0b3Agb2Zmc2V0PSIxIiBzdG9wLWNvbG9yPSIjYjhjYzlmIi8+PC9saW5lYXJHcmFkaWVudD48L2RlZnM+PHJlY3Qgd2lkdGg9IjMyMCIgaGVpZ2h0PSIzMjAiIHJ4PSIyNCIgZmlsbD0idXJsKCNiZykiLz48Y2lyY2xlIGN4PSIxNjAiIGN5PSIxMzMiIHI9IjEwNyIgZmlsbD0iI2ZmZjJkMCIgb3BhY2l0eT0iLjQiLz48cGF0aCBkPSJNMCAyMjNxNzctMjEgMTYwIDB0MTYwIDB2OTdIMFoiIGZpbGw9IiNhNmJjODciIG9wYWNpdHk9Ii41NSIvPjxyZWN0IHg9IjE2IiB5PSIxNiIgd2lkdGg9IjI4OCIgaGVpZ2h0PSIyODgiIHJ4PSIxMiIgZmlsbD0ibm9uZSIgc3Ryb2tlPSIjNmQ5MDY0IiBzdHJva2Utb3BhY2l0eT0iLjQiLz48ZWxsaXBzZSBjeD0iMTYwIiBjeT0iMjI0IiByeD0iMTAwIiByeT0iMTgiIGZpbGw9IiMyMzQ1MmMiIG9wYWNpdHk9Ii4yIi8+PGNpcmNsZSBjeD0iMTAzIiBjeT0iMTkwIiByPSI0MCIgZmlsbD0iIzQzNDgzYiIvPjxjaXJjbGUgY3g9IjEwMyIgY3k9IjE5MCIgcj0iMjMiIGZpbGw9IiNkOGJjN2IiLz48Y2lyY2xlIGN4PSIyMjUiIGN5PSIyMDEiIHI9IjI3IiBmaWxsPSIjNDM0ODNiIi8+PGNpcmNsZSBjeD0iMjI1IiBjeT0iMjAxIiByPSIxNSIgZmlsbD0iI2Q4YmM3YiIvPjxwYXRoIGQ9Ik04OCAxNTFoNzBsMjAtMzJoNjNsMTMgNTVoLTk2bC0xMiAyNmgtMTFxLTEtMzctNDctMzhaIiBmaWxsPSIjNzM5NzViIiBzdHJva2U9IiM0ZjcwNDMiIHN0cm9rZS13aWR0aD0iMyIvPjxwYXRoIGQ9Ik0xNDggMTQ4Vjc4aDU0djUwIiBzdHJva2U9IiM1YzcxNTUiIHN0cm9rZS13aWR0aD0iNyIgZmlsbD0ibm9uZSIvPjxwYXRoIGQ9Ik0xNTUgODloNDB2MzRoLTQwWiIgZmlsbD0iI2JjZDRjNSIvPjxwYXRoIGQ9Ik0xMzMgNzNoODF2MTJoLTgxWiIgZmlsbD0iI2MzYWU3NSIvPjxyZWN0IHg9IjIwNSIgeT0iMTQ0IiB3aWR0aD0iMjgiIGhlaWdodD0iMjIiIHJ4PSI0IiBmaWxsPSIjNDY1ZTQwIi8+PHBhdGggZD0iTTM0IDI3MGgyNTIiIHN0cm9rZT0iIzcxOTI2NCIgc3Ryb2tlLW9wYWNpdHk9Ii42Ii8+PHRleHQgeD0iMTYwIiB5PSIyODkiIHRleHQtYW5jaG9yPSJtaWRkbGUiIGZvbnQtZmFtaWx5PSJzeXN0ZW0tdWksc2Fucy1zZXJpZiIgZm9udC1zaXplPSIxMSIgbGV0dGVyLXNwYWNpbmc9IjMiIGZpbGw9IiMzODVjNDAiPkdST1dIQVZFTjwvdGV4dD48L3N2Zz4K"
func initVehicles(cur realm){
 if vehicleToken!=nil{return}
 vehicleToken,vehicleLedger=grc721.NewToken("Growhaven farm carts","GH_VEHICLE",0,cur)
}
func vehicleOwner(id int)address{
 if vehicleToken==nil||id<1{return address("")}
 a,e:=vehicleToken.OwnerOf(assetID(id));if e!=nil{return address("")};return a
}
func craftVehicle(owner address,now int64)string{
 f:=farms.get(owner)
 if f==nil||vehicleLedger==nil||vehicleSequence>=maxBalance||f.vehicleID!=0||f.vehicleUses!=0||f.wood<vehicleWood||f.parts<vehicleParts||now<f.woodReady{return "vehicle craft unavailable"}
 id:=vehicleSequence+1
 if e:=vehicleLedger.Mint(owner,assetID(id));e!=nil{return e.Error()}
 f.wood-=vehicleWood;f.parts-=vehicleParts;vehicleSequence=id
 f.vehicleID=id;f.vehicleUses=vehicleCharges;f.vehicleNonce=0;f.vehiclePrice=0;f.vehicleDeadline=0
 return ""
}
func CraftVehicle(cur realm){
 owner:=caller(cur);f:=requireFarm(owner);now:=time.Now().Unix()
 if f.vehicleID!=0||f.vehicleUses!=0||f.wood<vehicleWood||f.parts<vehicleParts||now<f.woodReady||vehicleSequence>=maxBalance{panic("vehicle craft unavailable")}
 initVehicles(cur);must(craftVehicle(owner,now))
}
// Apply only to a successful wood gathering action. No stacking with tools.
func woodTripDuration(f *farm)int64{
 if f.vehicleID==0||f.vehiclePrice!=0{return workDuration(f,60)}
 if f.vehicleUses<1||f.vehicleUses>vehicleCharges||vehicleOwner(f.vehicleID)==address(""){panic("vehicle ledger inconsistent")}
 duration:=int64(50)
 if f.energy<20||f.satiety<20||f.hydration<20{duration+=10}
 if f.vehicleUses==1{
  if e:=vehicleLedger.Burn(assetID(f.vehicleID));e!=nil{panic(e.Error())}
  f.vehicleID=0;f.vehicleNonce=0;f.vehiclePrice=0;f.vehicleDeadline=0
 }
 f.vehicleUses--
 return duration
}
func repairVehicle(owner address,now int64)string{
 f:=farms.get(owner)
 if f==nil||f.vehicleID==0||vehicleOwner(f.vehicleID)!=owner||f.vehiclePrice!=0||f.vehicleUses<1||f.vehicleUses>5||f.parts<1||now<f.woodReady{return "vehicle repair unavailable"}
 f.parts--;f.vehicleUses+=5;return ""
}
func RepairVehicle(cur realm){must(repairVehicle(caller(cur),time.Now().Unix()))}
func moveVehicle(owner,to address,id int,now int64,settlement bool)string{
 a,b:=farms.get(owner),farms.get(to)
 if a==nil||b==nil||owner==to||vehicleLedger==nil||vehicleOwner(id)!=owner||a.vehicleID!=id||a.vehicleUses<1||a.vehicleUses>vehicleCharges||b.vehicleID!=0||b.vehicleUses!=0||now<a.woodReady||now<b.woodReady||(!settlement&&a.vehiclePrice!=0){return "vehicle transfer unavailable"}
 if e:=vehicleLedger.TransferFrom(owner,owner,to,assetID(id));e!=nil{return e.Error()}
 b.vehicleID=id;b.vehicleUses=a.vehicleUses;b.vehicleNonce=a.vehicleNonce;b.vehiclePrice=0;b.vehicleDeadline=0
 a.vehicleID=0;a.vehicleUses=0;a.vehicleNonce=0;a.vehiclePrice=0;a.vehicleDeadline=0
 return ""
}
func TransferVehicle(cur realm,to address,tid string){must(moveVehicle(caller(cur),to,parseTokenID(tid),time.Now().Unix(),false))}
func listVehicle(owner address,id,price int,ttl,now int64)(int,string){
 f:=farms.get(owner)
 if f==nil||vehicleOwner(id)!=owner||f.vehicleID!=id||f.vehicleUses<1||f.vehiclePrice!=0||f.vehicleNonce>=maxBalance||now<f.woodReady||price<1||price>maxAssetPrice||ttl<60||ttl>604800{return 0,"vehicle listing unavailable"}
 f.vehicleNonce++;f.vehiclePrice=price;f.vehicleDeadline=now+ttl;return f.vehicleNonce,""
}
func closeVehicleListing(actor address,id,nonce int,now int64,expire bool)string{
 owner:=vehicleOwner(id);f:=farms.get(owner)
 if f==nil||f.vehicleID!=id||f.vehiclePrice==0||f.vehicleNonce!=nonce{return "vehicle listing unavailable"}
 if expire{if now<f.vehicleDeadline{return "vehicle listing not expired"}}else if actor!=owner{return "vehicle listing owner required"}
 f.vehiclePrice=0;f.vehicleDeadline=0;return ""
}
func buyListedVehicle(buyer address,id,nonce,price int,now int64)string{
 owner:=vehicleOwner(id);a,b:=farms.get(owner),farms.get(buyer)
 if a==nil||b==nil||owner==buyer||a.vehicleID!=id||a.vehiclePrice==0||a.vehicleNonce!=nonce||a.vehiclePrice!=price||now>=a.vehicleDeadline||b.coins<price||a.coins+a.locked>maxBalance-price{return "vehicle purchase unavailable"}
 if e:=moveVehicle(owner,buyer,id,now,true);e!=""{return e}
 b.coins-=price;a.coins+=price;syncWealthRank(b);syncWealthRank(a)
 b.cashFlows[4].playerPurchases+=int64(price);a.cashFlows[4].playerSales+=int64(price)
 return ""
}
func ListVehicle(cur realm,tid string,price int,ttl int64)int{n,e:=listVehicle(caller(cur),parseTokenID(tid),price,ttl,time.Now().Unix());must(e);return n}
func CancelVehicleListing(cur realm,tid string,nonce int){must(closeVehicleListing(caller(cur),parseTokenID(tid),nonce,time.Now().Unix(),false))}
func ExpireVehicleListing(cur realm,tid string,nonce int){must(closeVehicleListing(caller(cur),parseTokenID(tid),nonce,time.Now().Unix(),true))}
func BuyListedVehicle(cur realm,tid string,nonce,price int){must(buyListedVehicle(caller(cur),parseTokenID(tid),nonce,price,time.Now().Unix()))}
func VehicleCollectionID()string{if vehicleToken==nil{return ""};return vehicleToken.ID()}
func VehicleTotalSupply()int64{if vehicleToken==nil{return 0};return vehicleToken.TotalSupply()}
func VehicleExists(tid string)bool{return vehicleOwner(parseTokenID(tid))!=address("")}
func VehicleOwnerOf(tid string)address{owner:=vehicleOwner(parseTokenID(tid));if owner==address(""){panic("vehicle missing")};return owner}
func VehicleTerms()string{return "v1|8|4|10|5|10"}
func VehicleMarketTerms()string{return AssetMarketTerms()}
func VehicleState(owner address)string{
 f:=farms.get(owner);if f==nil{return "unclaimed"}
 if f.vehicleID==0{return "none"}
 if vehicleOwner(f.vehicleID)!=owner{panic("vehicle ledger inconsistent")}
 return "v1|"+strconv.Itoa(f.vehicleID)+"|"+strconv.Itoa(f.vehicleUses)+"|"+strconv.Itoa(f.vehicleNonce)+"|"+strconv.Itoa(f.vehiclePrice)+"|"+strconv.FormatInt(f.vehicleDeadline,10)+"|"+strconv.FormatInt(f.woodReady,10)
}
func VehicleListing(tid string)string{
 id:=parseTokenID(tid);owner:=vehicleOwner(id);f:=farms.get(owner)
 if f==nil||f.vehicleID!=id{return "missing"}
 return "v1|"+string(owner)+"|"+strconv.Itoa(f.vehicleUses)+"|"+strconv.Itoa(f.vehicleNonce)+"|"+strconv.Itoa(f.vehiclePrice)+"|"+strconv.FormatInt(f.vehicleDeadline,10)
}
func vehicleMarketPage(start,limit int,now int64)string{
 if start<1||start>maxBalance||limit<1||limit>25{return "invalid"}
 if start>vehicleSequence{return "v1|0"}
 end:=start+limit-1;if end>vehicleSequence{end=vehicleSequence}
 next:=0;if end<vehicleSequence{next=end+1}
 out:="v1|"+strconv.Itoa(next)
 for id:=start;id<=end;id++{
  owner:=vehicleOwner(id);f:=farms.get(owner)
  if f!=nil&&f.vehicleID==id&&f.vehiclePrice>0&&now<f.vehicleDeadline{out+="|"+strconv.Itoa(id)+","+string(owner)+","+strconv.Itoa(f.vehicleUses)+","+strconv.Itoa(f.vehicleNonce)+","+strconv.Itoa(f.vehiclePrice)+","+strconv.FormatInt(f.vehicleDeadline,10)}
 }
 return out
}
func VehicleMarketPage(start,limit int)string{return vehicleMarketPage(start,limit,time.Now().Unix())}
func VehicleMetadataJSON(tid string)string{
 if !VehicleExists(tid){panic("vehicle missing")}
 return `{"name":"Growhaven Farm Cart #`+tid+`","description":"A durable cart for wood logistics. Live charges and listing are separate realm reads.","image":"data:image/svg+xml;base64,`+vehicleImageBase64+`","properties":{"schema":"growhaven.vehicle.v1","realm":"gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_5","collection":"GH_VEHICLE","token_id":"`+tid+`"},"attributes":[{"trait_type":"Maximum charges","value":10},{"trait_type":"Wood cooldown reduction seconds","value":10}]}`
}
func VehicleTokenURI(tid string)string{return "data:application/json;base64,"+base64.StdEncoding.EncodeToString([]byte(VehicleMetadataJSON(tid)))}

// V0.1 GROW NFT sale uses canonical ownership and transfer rules.
// Noncustodial snapshot: no Coin listing lock is bypassed. A changed
// owner, listing nonce, tool/vehicle durability or asset readiness rejects.
func GrowNFTQuote(owner address,collection string,id int)string{
 if collection=="GH_COS"{return cosmeticMarketQuote(owner,id)}
 if id<1||id>maxBalance||!owner.IsValid()||farms.get(owner)==nil{return "unavailable"}
 f:=farms.get(owner)
 switch collection{
 case "GH_ASSET":
  h:=hens.get(id)
  if h==nil||assetOwner(id)!=owner||h.listingPrice!=0||h.ready!=0||h.care.manureReady!=0||h.bee.hive!=0||animalBreedingLocked(f,id){return "unavailable"}
  return assetKind(h)+","+strconv.Itoa(h.listingNonce)
 case "GH_TOOL":
  if toolOwner(id)!=owner{return "unavailable"}
  if r:=farmToolRecords.get(id);r!=nil{
   if r.price!=0||r.equipped{return "unavailable"}
   return r.kind+","+strconv.Itoa(r.nonce)+","+strconv.Itoa(r.uses)+","+strconv.Itoa(r.repairNonce)
  }
  if f.equippedToolID!=id||f.toolListingPrice!=0||f.equippedToolUses<1||!toolFarmIdle(f){return "unavailable"}
  return "tool,"+strconv.Itoa(f.toolListingNonce)+","+strconv.Itoa(f.equippedToolUses)
 case "GH_PROPERTY":
  if isStarterProperty(propertyKinds.get(id))||propertyOwner(id)!=owner||propertyListings.get(id).price!=0{return "unavailable"}
  if referralCosmeticKind(propertyKinds.get(id)){return "unavailable"}
  if propertyKinds.get(id)=="fence"&&fenceInstalledSlot(f,id)>=0{return "unavailable"}
  return propertyKinds.get(id)+","+strconv.Itoa(propertyListings.get(id).nonce)
 case "GH_VEHICLE":
  if vehicleOwner(id)!=owner||f.vehicleID!=id||f.vehiclePrice!=0||f.vehicleUses<1||time.Now().Unix()<f.woodReady{return "unavailable"}
  return "vehicle,"+strconv.Itoa(f.vehicleNonce)+","+strconv.Itoa(f.vehicleUses)
 }
 return "unavailable"
}
func MarketDeliverNFT(cur realm,buyer,seller address,collection string,id int,snapshot string){
 if !cur.IsCurrent()||cur.PkgPath()!=growMarketWorld||cur.Previous().PkgPath()!=growMarketRealm{panic("unauthorized GROW market")}
 if buyer==seller||snapshot=="unavailable"||GrowNFTQuote(seller,collection,id)!=snapshot{panic("GROW NFT changed or unavailable")}
 switch collection{
 case "GH_ASSET":must(moveProductive(seller,seller,buyer,id,false))
 case "GH_TOOL":must(moveTool(seller,buyer,id))
 case "GH_PROPERTY":must(moveProperty(seller,buyer,id))
 case "GH_VEHICLE":must(moveVehicle(seller,buyer,id,time.Now().Unix(),false))
 case "GH_COS":moveCosmetic(seller,buyer,id)
 default:panic("invalid NFT collection")
 }
}
