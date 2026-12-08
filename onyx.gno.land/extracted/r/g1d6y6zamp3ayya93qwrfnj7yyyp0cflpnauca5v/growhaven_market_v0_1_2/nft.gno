package growhaven_market_v0_1_2

import (
 "strconv"
 "time"
 "gno.land/p/nt/avl/v0"
 grow "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/grow"
 world "gno.land/r/g1d6y6zamp3ayya93qwrfnj7yyyp0cflpnauca5v/growhaven_v0_1_2"
)
type nftListing struct{seller address;collection string;tokenID int;snapshot string;amount,deadline int64;status string}
var nftListings avl.Tree
var nftSequence int
func getNFTListing(id int)*nftListing{
 if id<1||id>nftSequence{return nil}
 v:=nftListings.Get(strconv.Itoa(id));if v==nil{return nil};return v.(*nftListing)
}
func endNFT(o *nftListing,status string){
 n:=active(o.seller);if n<1||o.status!="OPEN"{panic("NFT listing invariant")}
 sellerCounts.Set(string(o.seller),n-1);o.status=status
}
func ListNFT(cur realm,collection string,tokenID int,amount,ttl int64)int{
 seller:=wallet(cur)
 if nftSequence>=maxListingID||active(seller)>=maxSellerListings||amount<1||amount>maxListingAmount||ttl<60||ttl>604800{panic("invalid GROW NFT listing")}
 snapshot:=world.GrowNFTQuote(seller,collection,tokenID)
 if snapshot=="unavailable"{panic("GROW NFT unavailable")}
 actor=cur.Address();nftSequence++
 nftListings.Set(strconv.Itoa(nftSequence),&nftListing{seller:seller,collection:collection,tokenID:tokenID,snapshot:snapshot,amount:amount,deadline:time.Now().Unix()+ttl,status:"OPEN"})
 sellerCounts.Set(string(seller),active(seller)+1)
 return nftSequence
}
func BuyNFT(cur realm,id int,seller address,collection string,tokenID int,snapshot string,amount,deadline int64){
 buyer:=wallet(cur);o:=getNFTListing(id)
 if o==nil||o.status!="OPEN"||time.Now().Unix()>=o.deadline||buyer==seller||o.seller!=seller||o.collection!=collection||o.tokenID!=tokenID||o.snapshot!=snapshot||o.amount!=amount||o.deadline!=deadline{panic("GROW NFT quote unavailable")}
 if grow.Allowance(buyer,cur.Address())!=amount||grow.BalanceOf(buyer)<amount{panic("exact GROW allowance required")}
 grow.TransferFrom(cross(cur),buyer,seller,amount)
 world.MarketDeliverNFT(cross(cur),buyer,seller,collection,tokenID,snapshot)
 recordGrowTrade(buyer,seller,amount,1)
 endNFT(o,"SOLD")
}
func CancelNFT(cur realm,id int){
 seller:=wallet(cur);o:=getNFTListing(id)
 if o==nil||o.seller!=seller||o.status!="OPEN"{panic("GROW NFT cancellation unavailable")}
 endNFT(o,"CANCELLED")
}
func ExpireNFT(cur realm,id int){
 _=wallet(cur);o:=getNFTListing(id)
 if o==nil||o.status!="OPEN"||time.Now().Unix()<o.deadline{panic("GROW NFT expiry unavailable")}
 endNFT(o,"EXPIRED")
}
func NFTListingCount()int{return nftSequence}
func NFTListing(id int)string{
 o:=getNFTListing(id);if o==nil{return "missing"}
 return "v1|"+strconv.Itoa(id)+"|"+o.status+"|"+string(o.seller)+"|"+o.collection+"|"+strconv.Itoa(o.tokenID)+"|"+o.snapshot+"|"+strconv.FormatInt(o.amount,10)+"|"+strconv.FormatInt(o.deadline,10)
}
func NFTListings(start,limit int)string{
 if start<1||start>maxListingID||limit<1||limit>25{return "invalid"}
 last:=start+limit-1;if last>nftSequence{last=nftSequence}
 next:=0;if last<nftSequence{next=last+1}
 out:="v1|"+strconv.Itoa(next)
 now:=time.Now().Unix()
 for i:=start;i<=last;i++{o:=getNFTListing(i);if o!=nil&&o.status=="OPEN"&&now<o.deadline{out+="\n"+NFTListing(i)}}
 return out
}
