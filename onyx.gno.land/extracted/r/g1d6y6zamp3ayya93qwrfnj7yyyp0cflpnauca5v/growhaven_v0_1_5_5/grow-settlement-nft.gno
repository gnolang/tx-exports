package growhaven_v0_1_5_5

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
)
type growSettlementNftListing struct{seller address;collection string;tokenID int;snapshot string;amount,deadline int64;status string}
var growSettlementNftListings avl.Tree
var growSettlementNftSequence int
func growSettlementGetNFTListing(id int)*growSettlementNftListing{
 if id<1||id>growSettlementNftSequence{return nil}
 v:=growSettlementNftListings.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*growSettlementNftListing)
}
func growSettlementEndNFT(o *growSettlementNftListing,status string){
 n:=growSettlementActive(o.seller);if n<1||o.status!="OPEN"{panic("NFT listing invariant")}
 growSettlementSellerCounts.Set(string(o.seller),n-1);o.status=status
}
func ListNFT(cur realm,collection string,tokenID int,amount,ttl int64)int{
 seller:=growSettlementWallet(cur)
 if growSettlementNftSequence>=growSettlementMaxListingID||growSettlementActive(seller)>=growSettlementMaxSellerListings||amount<1||amount>growSettlementMaxListingAmount||ttl<60||ttl>604800{panic("invalid GROW NFT listing")}
 snapshot:=GrowNFTQuote(seller,collection,tokenID)
 if snapshot=="unavailable"{panic("GROW NFT unavailable")}
 growSettlementActor=cur.Address();growSettlementNftSequence++
 growSettlementNftListings.Set(strconv.Itoa(growSettlementNftSequence),&growSettlementNftListing{seller:seller,collection:collection,tokenID:tokenID,snapshot:snapshot,amount:amount,deadline:time.Now().Unix()+ttl,status:"OPEN"})
 growSettlementSellerCounts.Set(string(seller),growSettlementActive(seller)+1)
 return growSettlementNftSequence
}
func BuyNFT(cur realm,id int,seller address,collection string,tokenID int,snapshot string,amount,deadline int64){
 buyer:=growSettlementWallet(cur);o:=growSettlementGetNFTListing(id)
 if o==nil||o.status!="OPEN"||time.Now().Unix()>=o.deadline||buyer==seller||o.seller!=seller||o.collection!=collection||o.tokenID!=tokenID||o.snapshot!=snapshot||o.amount!=amount||o.deadline!=deadline{panic("GROW NFT quote unavailable")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance required")}
 grow.TransferFrom(cross(cur),buyer,seller,amount)
 settleGrowDeliverNFT(buyer,seller,collection,tokenID,snapshot)
 growSettlementRecordGrowTrade(buyer,seller,amount,1)
 growSettlementEndNFT(o,"SOLD")
}
func CancelNFT(cur realm,id int){
 seller:=growSettlementWallet(cur);o:=growSettlementGetNFTListing(id)
 if o==nil||o.seller!=seller||o.status!="OPEN"{panic("GROW NFT cancellation unavailable")}
 growSettlementEndNFT(o,"CANCELLED")
}
func ExpireNFT(cur realm,id int){
 _=growSettlementWallet(cur);o:=growSettlementGetNFTListing(id)
 if o==nil||o.status!="OPEN"||time.Now().Unix()<o.deadline{panic("GROW NFT expiry unavailable")}
 growSettlementEndNFT(o,"EXPIRED")
}
func NFTListingCount()int{return growSettlementNftSequence}
func NFTListing(id int)string{
 o:=growSettlementGetNFTListing(id);if o==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+o.status+"|"+string(o.seller)+"|"+o.collection+"|"+strconv.Itoa(o.tokenID)+"|"+o.snapshot+"|"+strconv.FormatInt(o.amount,10)+"|"+strconv.FormatInt(o.deadline,10)
}
func NFTListings(start,limit int)string{
 if start<1||start>growSettlementMaxListingID||limit<1||limit>25{return "invalid"}
 last:=start+limit-1;if last>growSettlementNftSequence{last=growSettlementNftSequence}
 next:=0;if last<growSettlementNftSequence{next=last+1}
 out:="v1|"+strconv.Itoa(next)
 now:=time.Now().Unix()
 for i:=start;i<=last;i++{o:=growSettlementGetNFTListing(i);if o!=nil&&o.status=="OPEN"&&now<o.deadline{out+="\n"+NFTListing(i)}}
 return out
}
