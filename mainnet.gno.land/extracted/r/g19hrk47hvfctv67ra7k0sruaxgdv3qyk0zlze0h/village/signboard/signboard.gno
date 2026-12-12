// Package signboard is the Signboard over the Tavern Deeds tavern door: six
// hanging signs, each held under a Harberger tax. Buy a sign at its price,
// write a line on it, and keep it for as long as you pay tax on the price you
// named. Anyone may buy it from you at that price. The tax, and the fee for
// an empty sign, are shared by everyone holding a sign.
//
// Every money rule comes from the harberger package (the same engine as Tavern
// Deeds), imported unchanged. This realm only adds the messages and the page,
// to show the package is reusable as it stands.
package signboard

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g19hrk47hvfctv67ra7k0sruaxgdv3qyk0zlze0h/harberger/v1"
)

const (
	Signs      = 6
	MaxMessage = 48
	Denom      = "ugnot"
)

// Cheaper than a village lot: a sign is a line of text, not land.
var market = harberger.New(harberger.Config{
	TaxBps:            500, // 5% of the price per period
	PeriodBlocks:      23_400,
	MinPrice:          100_000, // 0.1 GNOT
	MaxPrice:          10_000_000_000,
	ClaimFee:          100_000, // 0.1 GNOT for an empty sign
	MinDepositPeriods: 1,
}, Signs)

// A message belongs to the holder who wrote it: when the sign changes hands,
// the old line comes down.
var (
	messages [Signs]string
	writers  [Signs]address
	txCount  int
)

// ---- entry points ----

// Buy takes an empty sign for the claim fee, or a held one at its price, and
// writes your line on it. Send the cost plus a tax deposit. maxCost is the most
// you will pay (pass the price you saw): if the holder raises it first, the buy
// fails and nothing is spent.
func Buy(cur realm, sign int, newPrice, maxCost int64, message string) {
	caller := userCaller(cur)
	out, err := market.Buy(caller, sign-1, newPrice, maxCost, sentUgnot(), runtime.ChainHeight())
	must(err)
	pay(cur, out)
	setMessage(sign-1, caller, message)
	chain.Emit("Buy", "sign", strconv.Itoa(sign), "buyer", caller.String(), "price", strconv.FormatInt(newPrice, 10))
	txCount++
}

// Write changes the line on a sign you hold.
func Write(cur realm, sign int, message string) {
	caller := userCaller(cur)
	requireNoSend()
	market.Settle(runtime.ChainHeight())
	l := market.Lot(sign - 1)
	if l == nil || l.Owner != caller {
		panic("you do not hold sign " + strconv.Itoa(sign))
	}
	setMessage(sign-1, caller, message)
	txCount++
}

// SetPrice changes your sign's price. Higher is safer from buyers but costs more tax.
func SetPrice(cur realm, sign int, newPrice int64) {
	caller := userCaller(cur)
	requireNoSend()
	must(market.SetPrice(caller, sign-1, newPrice, runtime.ChainHeight()))
	txCount++
}

// TopUp adds the coins sent to your sign's tax deposit.
func TopUp(cur realm, sign int) {
	caller := userCaller(cur)
	must(market.TopUp(caller, sign-1, sentUgnot(), runtime.ChainHeight()))
	txCount++
}

// Withdraw takes part of your sign's deposit back.
func Withdraw(cur realm, sign int, amount int64) {
	caller := userCaller(cur)
	requireNoSend()
	out, err := market.Withdraw(caller, sign-1, amount, runtime.ChainHeight())
	must(err)
	pay(cur, out)
	txCount++
}

// Abandon gives your sign up and returns what is left of its deposit.
func Abandon(cur realm, sign int) {
	caller := userCaller(cur)
	requireNoSend()
	out, err := market.Abandon(caller, sign-1, runtime.ChainHeight())
	must(err)
	pay(cur, out)
	txCount++
}

// Claim pays out your share of the tax and fees.
func Claim(cur realm) {
	caller := userCaller(cur)
	requireNoSend()
	out, err := market.Claim(caller, runtime.ChainHeight())
	must(err)
	pay(cur, out)
	txCount++
}

// ---- reads ----

// Sign returns a sign's holder, price and line ("" when empty).
func Sign(sign int) (holder address, price int64, message string) {
	l := market.Lot(sign - 1)
	if l == nil {
		return "", 0, ""
	}
	return l.Owner, l.Price, messageOf(sign - 1)
}

// Pending is what addr can claim now.
func Pending(addr address) int64 { return market.Pending(addr) }

// Owes is everything the realm is liable for; it should hold exactly this.
func Owes() int64 { return market.Owes() }

// ---- helpers ----

func setMessage(i int, who address, msg string) {
	messages[i] = cleanMessage(msg)
	writers[i] = who
}

// messageOf shows a line only while the holder who wrote it still holds the sign.
func messageOf(i int) string {
	l := market.Lot(i)
	if l == nil || l.Owner != writers[i] {
		return ""
	}
	return messages[i]
}

// cleanMessage keeps letters, digits and plain punctuation, so a line is safe
// in both the markdown page and the SVG picture.
func cleanMessage(s string) string {
	out := ""
	n := 0
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == ' ' || r == '-' || r == '.' || r == ',' || r == '!' || r == '?' || r == ':'
		if !ok {
			continue
		}
		out += string(r)
		n++
		if n >= MaxMessage {
			break
		}
	}
	return strings.TrimSpace(out)
}

func userCaller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("the Signboard only accepts direct calls from a user wallet")
	}
	return prev.Address()
}

func sentUgnot() int64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != Denom {
			panic("only " + Denom + " is accepted")
		}
		total += c.Amount
	}
	return total
}

func requireNoSend() {
	if sentUgnot() != 0 {
		panic("this action takes no coins; do not send any")
	}
}

func pay(cur realm, out []harberger.Transfer) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	self := cur.Address()
	for _, t := range out {
		if t.Amount > 0 {
			bk.SendCoins(self, t.To, chain.NewCoins(chain.NewCoin(Denom, t.Amount)))
		}
	}
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}
