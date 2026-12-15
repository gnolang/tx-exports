package dig

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/grc721/v0"
)

const (
	RedeemCost  int64 = 100 // SHARD burned for one Portal
	RedeemFirst       = 401 // Portals 401..500 are kept for SHARD redeems
	denom             = "ugnot"
)

var (
	// SHARD is earned only by the top 3 of the Challenge of the Day.
	Shard     *grc20.Token
	shardLedg *grc20.PrivateLedger

	// Portals are the 500 Portal NFTs. Their four rule traits are in traits.gno.
	Portals     *grc721.Token
	portalLedg  *grc721.PrivateLedger
	nextRedeem  = RedeemFirst
	forSale     = avl.NewTree() // portal id -> price in ugnot (int64)
	portalSales int64           // ugnot paid to the treasury from sales
)

func initTokens(cur realm) {
	Shard, shardLedg = grc20.NewToken("Dig Shard", "SHARD", 0, 0, cur)
	Portals, portalLedg = grc721.NewToken("Dig Portals", "PORTAL", 0, cur)
}

func mintShard(to address, amount int64) {
	if err := shardLedg.Mint(to, amount); err != nil {
		panic(err.Error())
	}
}

func tid(id int) grc721.TokenID { return grc721.TokenID(strconv.Itoa(id)) }

func portalOwner(id int) (address, bool) {
	a, err := Portals.OwnerOf(tid(id))
	if err != nil {
		return "", false
	}
	return a, true
}

// paid returns the ugnot sent with this call, refusing other coins.
func paid() int64 {
	sent := unsafe.OriginSend()
	var n int64
	for _, c := range sent {
		if c.Denom != denom {
			panic("send ugnot only")
		}
		n += c.Amount
	}
	return n
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

// ---------------------------------------------------------------------------
// SHARD
// ---------------------------------------------------------------------------

func ShardBalance(a address) int64 { return Shard.BalanceOf(a) }

func TransferShard(cur realm, to address, amount int64) {
	if err := shardLedg.CallerTeller().Transfer(0, cur, to, amount); err != nil {
		panic(err.Error())
	}
}

// RedeemPortal burns 100 SHARD and mints you the next Portal from 401..500.
func RedeemPortal(cur realm) int {
	player := cur.Previous().Address()
	if nextRedeem > PortalSupply {
		panic("all redeem Portals are taken")
	}
	if Shard.BalanceOf(player) < RedeemCost {
		panic("you need 100 SHARD to redeem a Portal")
	}
	if err := shardLedg.Burn(player, RedeemCost); err != nil {
		panic(err.Error())
	}
	id := nextRedeem
	for {
		if _, taken := portalOwner(id); !taken {
			break
		}
		id++
		if id > PortalSupply {
			panic("all redeem Portals are taken")
		}
	}
	if err := portalLedg.Mint(player, tid(id)); err != nil {
		panic(err.Error())
	}
	nextRedeem = id + 1
	chain.Emit("PortalRedeemed", "player", player.String(), "portal", strconv.Itoa(id))
	return id
}

// ---------------------------------------------------------------------------
// Portal sale: the operator lists Portals 1..400 at a GNOT price.
// ---------------------------------------------------------------------------

func ListPortal(cur realm, id int, priceUgnot int64) {
	assertOperator(cur)
	if id < 1 || id >= RedeemFirst {
		panic("only Portals 1 to 400 can be sold")
	}
	if _, taken := portalOwner(id); taken {
		panic("that Portal is already owned")
	}
	if priceUgnot <= 0 {
		forSale.Remove(strconv.Itoa(id))
		return
	}
	forSale.Set(strconv.Itoa(id), priceUgnot)
	chain.Emit("PortalListed", "portal", strconv.Itoa(id), "price", strconv.FormatInt(priceUgnot, 10))
}

func PortalPrice(id int) int64 {
	v := forSale.Get(strconv.Itoa(id))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// BuyPortal buys a listed Portal. Send exactly its price in ugnot.
func BuyPortal(cur realm, id int) {
	runtime.AssertOriginCall()
	buyer := cur.Previous().Address()
	price := PortalPrice(id)
	if price == 0 {
		panic("that Portal is not for sale")
	}
	if paid() != price {
		panic("send exactly " + strconv.FormatInt(price, 10) + " ugnot")
	}
	forSale.Remove(strconv.Itoa(id))
	if err := portalLedg.Mint(buyer, tid(id)); err != nil {
		panic(err.Error())
	}
	portalSales += price
	pay(cur, treasury, price)
	chain.Emit("PortalSold", "portal", strconv.Itoa(id), "buyer", buyer.String(), "price", strconv.FormatInt(price, 10))
}

// TransferPortal moves a Portal you own.
func TransferPortal(cur realm, to address, id int) {
	if err := portalLedg.CallerTeller().TransferFrom(0, cur, cur.Previous().Address(), to, tid(id)); err != nil {
		panic(err.Error())
	}
}
