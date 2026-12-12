package closeline2

import (
	"chain/runtime"
	"crypto/ed25519"
	"encoding/hex"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7/pmamm"
)

// Signed prices and the stale-pool lock.
//
// A pool's price only moves when someone trades, so after the asset moves a pool can lag
// the market until the keeper re-prices it, and a fast trader could buy the side that is
// now too cheap. To prevent that, every order carries the asset's price, signed a few
// seconds earlier by a price signer the admin registered (the Closeline bot, which reads
// Pyth, Kraken, Jupiter and Nasdaq). Before filling, the realm:
//
//  1. checks the signature, and that the price is at most MaxQuoteAgeSecs old;
//  2. works out the fair chance from that price, the level, the market's volatility and
//     the time left (the same lognormal model the market opened with);
//  3. if the pool is more than BandBps from fair, refuses the one trade that would profit
//     from the gap: buying the side that is too cheap, or selling the side that is too
//     dear. Every other trade goes through, and the trader's own minOut still applies.
//
// House wallets (the keeper) are exempt: they are the ones that re-price the pool, which
// lifts the lock. Volatility markets and markets opened without a volatility only need a
// valid, fresh price: their fair chance has no simple model mid-period.
const (
	MaxQuoteAgeSecs  = 90 // some sources (Pyth's free on-chain feeds) update about once a minute
	MaxQuoteLeadSecs = 10
	BandBps          = 500 // 5 points
)

var signers = avl.NewTree() // hex ed25519 public key -> true

// SetPriceSigner allows (or stops) an ed25519 key signing prices for orders.
func SetPriceSigner(cur realm, pubKeyHex string, allowed bool) {
	assertAdmin(cur)
	b, err := hex.DecodeString(pubKeyHex)
	if err != nil || len(b) != ed25519PublicKeySize {
		panic("closeline: a price signer key is 32 bytes, in hex")
	}
	if allowed {
		signers.Set(pubKeyHex, true)
	} else {
		signers.Remove(pubKeyHex)
	}
}

const ed25519PublicKeySize = 32

// QuoteMessage is the exact text a price signer signs for an order.
func QuoteMessage(asset string, priceE8, publishTime int64) string {
	return ufmt.Sprintf("closeline-price|%s|%s|%d|%d", runtime.ChainID(), asset, priceE8, publishTime)
}

// SignersJSON lists the registered price signers.
func SignersJSON() string {
	out := "["
	first := true
	signers.Iterate("", "", func(k string, _ any) bool {
		if !first {
			out += ","
		}
		out += `"` + k + `"`
		first = false
		return false
	})
	return out + "]"
}

func checkQuote(asset string, priceE8, publishTime int64, sigHex string) {
	t := now()
	if priceE8 <= 0 {
		panic("closeline: an order needs the asset's signed price")
	}
	if t-publishTime > MaxQuoteAgeSecs {
		panic(ufmt.Sprintf("closeline: the price is %ds old; get a fresh quote", t-publishTime))
	}
	if publishTime > t+MaxQuoteLeadSecs {
		panic("closeline: the price is from the future")
	}
	sig, err := hex.DecodeString(sigHex)
	if err != nil || len(sig) != 64 {
		panic("closeline: bad price signature")
	}
	msg := []byte(QuoteMessage(asset, priceE8, publishTime))
	ok := false
	signers.Iterate("", "", func(k string, _ any) bool {
		pk, _ := hex.DecodeString(k)
		if ed25519.Verify(pk, msg, sig) {
			ok = true
			return true
		}
		return false
	})
	if !ok {
		panic("closeline: the price is not signed by a price signer")
	}
}

// FairChance is the model's chance of YES for a market at a given price (×1e8), now.
// 0 when the market has no model (volatility markets, or no volatility given).
func FairChance(id uint64, priceE8 int64) float64 {
	m := getMarket(id)
	if m.Kind != KindAbove || m.SigmaBps <= 0 || priceE8 <= 0 {
		return 0
	}
	years := float64(m.Deadline-now()) / pmamm.SecsPerYear
	return pmamm.ChanceAbove(float64(priceE8), float64(m.LevelE8), float64(m.SigmaBps)/10_000, years)
}

// guard checks an order's signed price and refuses a trade that would profit from a pool
// that is out of line with it. side is "yes" or "no"; buying is false for a sale.
func guard(who address, m *Market, side string, buying bool, priceE8, publishTime int64, sigHex string) {
	if IsHouse(who) {
		return
	}
	checkQuote(m.Asset, priceE8, publishTime, sigHex)
	fair := FairChance(m.ID, priceE8)
	if fair == 0 {
		return
	}
	pool := m.Chance()
	band := float64(BandBps) / 10_000
	yesCheap := pool < fair-band
	yesDear := pool > fair+band
	blocked := (buying && side == "yes" && yesCheap) || (buying && side == "no" && yesDear) ||
		(!buying && side == "yes" && yesDear) || (!buying && side == "no" && yesCheap)
	if blocked {
		panic(ufmt.Sprintf("closeline: the pool (%s) is out of line with the market (fair %s); it is being re-priced, try again in a minute", cents(pool), cents(fair)))
	}
}
