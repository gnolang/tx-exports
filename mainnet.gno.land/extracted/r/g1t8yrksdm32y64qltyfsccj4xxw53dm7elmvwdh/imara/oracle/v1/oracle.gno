package oracle

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

type sample struct {
	price int64
	height int64
	set bool
}

var samples [3]sample

func signerIndex(who address) int {
	switch who {
	case attester1: return 0
	case attester2: return 1
	case attester3: return 2
	}
	return -1
}

func Submit(cur realm, symbol string, price int64) {
	if !cur.Previous().IsUserCall() { panic(ErrNotUserCall) }
	if len(unsafe.OriginSend()) != 0 { panic(ErrBadSend) }
	who := cur.Previous().Address()
	index := signerIndex(who)
	if index < 0 { panic(ErrNotAttester) }
	if symbol != Symbol { panic(ErrBadSymbol) }
	if price < MinPrice || price > MaxPrice { panic(ErrBadPrice) }
	height := runtime.ChainHeight()
	if height <= 0 { panic(ErrBadHeight) }
	samples[index] = sample{price, height, true}
	chain.Emit("oracle_submit", "attester", string(who), "symbol", symbol,
		"price", strconv.FormatInt(price, 10), "height", strconv.FormatInt(height, 10))
}

func fresh(s sample, height int64) bool {
	return s.set && s.price >= MinPrice && s.price <= MaxPrice && s.height > 0 &&
		height >= s.height && height-s.height <= MaxAgeBlocks
}

func GetPrice(symbol string) (price int64, attestersCounted int, ok bool) {
	if symbol != Symbol { return 0, 0, false }
	var prices [3]int64
	height := runtime.ChainHeight()
	for i := 0; i < 3; i++ {
		if fresh(samples[i], height) {
			prices[attestersCounted] = samples[i].price
			attestersCounted++
		}
	}
	if attestersCounted < 2 { return 0, attestersCounted, false }
	for i := 1; i < attestersCounted; i++ {
		for j := i; j > 0 && prices[j] < prices[j-1]; j-- {
			prices[j], prices[j-1] = prices[j-1], prices[j]
		}
	}
	if attestersCounted == 2 { return prices[0] + (prices[1]-prices[0])/2, 2, true }
	return prices[1], 3, true
}

// Return scalar copies; no pointer or mutable container leaves the realm.
func GetAttestation(who address) (price int64, height int64, set bool) {
	index := signerIndex(who)
	if index < 0 { return 0, 0, false }
	s := samples[index]
	return s.price, s.height, s.set
}

func Render(_ string) string {
	price, count, ok := GetPrice(Symbol)
	return "# Imara oracle\n\nFixed team-operated attesters: 3. Quorum: 2. Freshness: 900 blocks.\n\nPrice (8 decimals): " + strconv.FormatInt(price, 10) + "; fresh attesters: " + strconv.Itoa(count) + "; available: " + strconv.FormatBool(ok) + ".\n\nUnaudited. No sample history or admin price setter."
}
