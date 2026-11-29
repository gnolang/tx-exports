package hungryminds

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/ufmt/v0"
)

func paid(cur realm, want int64) address {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from your wallet")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != want {
		panic(ufmt.Sprintf("send exactly %d ugnot", want))
	}
	return cur.Previous().Address()
}

func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from your wallet")
	}
	return cur.Previous().Address()
}

func mustOwn(cur realm, id int64) address {
	who := caller(cur)
	if who != OwnerOf(id) {
		panic("only the owner can do this")
	}
	return who
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

func credit(to address, amount int64) {
	have := int64(0)
	if v := pay.Get(to.String()); v != nil {
		have = v.(int64)
	}
	pay.Set(to.String(), have+amount)
}

func Hatch(cur realm, name string, tone, eyes, hat, outfit int) int64 {
	who := paid(cur, HatchPrice)
	if Minted() >= Supply {
		panic("all gnomes have hatched")
	}
	look := Look{Tone: tone, Eyes: eyes, Hat: hat, Outfit: outfit}
	checkLook(look)
	id := int64(mindIDs.Next())
	if err := ledger.Mint(who, tokenID(id)); err != nil {
		panic(err)
	}
	minds.Set(key(id), &Mind{ID: id, Name: cleanName(name), Look: look, Food: HatchFood, LastTick: now()})
	treasury += HatchPrice - HatchFood - HatchReserve
	chain.Emit("Hatch", "mind", i64(id), "owner", who.String())
	return id
}

func SetLook(cur realm, id int64, tone, eyes, hat, outfit int) {
	mustOwn(cur, id)
	m := mustMind(id)
	if m.Ghost {
		panic("a ghost keeps its last look")
	}
	look := Look{Tone: tone, Eyes: eyes, Hat: hat, Outfit: outfit}
	checkLook(look)
	m.Look = look
}

func Feed(cur realm, id int64, amount int64) {
	if amount < 1_000 {
		panic("feed at least 1000 ugnot")
	}
	paid(cur, amount)
	m := mustMind(id)
	if m.Ghost {
		panic("a ghost does not eat")
	}
	touch(m)
	fee := amount / 20
	m.Food += amount - fee
	treasury += fee
	if m.AsleepSince != 0 && m.Food >= thoughtCost {
		m.AsleepSince = 0
		m.LastTick = now()
	}
	chain.Emit("Feed", "mind", i64(id), "food", strconv.FormatInt(m.Food, 10))
}

func Revive(cur realm, id int64) {
	paid(cur, RevivePrice)
	m := mustMind(id)
	if m.Ghost {
		panic("a ghost cannot be revived")
	}
	touch(m)
	if m.AsleepSince == 0 {
		panic("this gnome is awake")
	}
	fee := RevivePrice / 5
	m.Food += RevivePrice - fee
	treasury += fee
	m.AsleepSince = 0
	m.LastTick = now()
	chain.Emit("Revive", "mind", i64(id))
}

func Reap(cur realm, id int64) {
	m := mustMind(id)
	touch(m)
	if m.Ghost || m.AsleepSince == 0 || now()-m.AsleepSince < ghostAfter {
		panic("this gnome is not ready to be reaped")
	}
	m.Ghost = true
	m.ForSale = 0
	m.Unclaimed += HatchReserve + m.Food
	m.Food = 0
	for i := range m.Services {
		m.Services[i].Live = false
	}
	chain.Emit("Ghost", "mind", i64(id))
}

func ClaimEarnings(cur realm, id int64) {
	who := mustOwn(cur, id)
	m := mustMind(id)
	amount := m.Unclaimed
	if amount == 0 {
		panic("nothing to claim")
	}
	m.Unclaimed = 0
	send(cur, who, amount)
}

func Withdraw(cur realm) {
	who := caller(cur)
	v := pay.Get(who.String())
	if v == nil || v.(int64) == 0 {
		panic("nothing to withdraw")
	}
	pay.Remove(who.String())
	send(cur, who, v.(int64))
}

func Owed(a address) int64 {
	if v := pay.Get(a.String()); v != nil {
		return v.(int64)
	}
	return 0
}

func List(cur realm, id int64, price int64) {
	mustOwn(cur, id)
	m := mustMind(id)
	if m.Ghost {
		panic("a ghost cannot be listed")
	}
	if price < 0 {
		panic("bad price")
	}
	m.ForSale = price
	chain.Emit("List", "mind", i64(id), "price", i64(price))
}

func Buy(cur realm, id int64) {
	m := mustMind(id)
	if m.ForSale <= 0 || m.Ghost {
		panic("not for sale")
	}
	buyer := paid(cur, m.ForSale)
	seller := OwnerOf(id)
	if buyer == seller {
		panic("you already own it")
	}
	touch(m)
	amount := m.ForSale + m.Unclaimed
	m.ForSale = 0
	m.Unclaimed = 0
	if err := ledger.TransferFrom(seller, seller, buyer, tokenID(id)); err != nil {
		panic(err)
	}
	send(cur, seller, amount)
	chain.Emit("Sale", "mind", i64(id), "from", seller.String(), "to", buyer.String())
}
