// Package scoped_pay settles a fixed-price purchase to its namespace owner.
package scoped_pay

import (
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	resourceID             = "report-v1"
	price            int64 = 250_000
	maxQuoteLifetime int64 = 600
	accessLifetime   int64 = 86_400
)

type receipt struct {
	buyer       address
	publisher   address
	accessUntil int64
	height      int64
}

var purchases = make(map[string]receipt)

// Buy verifies the signed terms, transfers the exact price and records access.
// commitment is the SHA-256 of a random 32-byte value held by the buyer.
func Buy(cur realm, commitment string, expectedPublisher address, payBy int64) {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("direct user call required")
	}

	now := time.Now().Unix()
	_, expiry, paths, delegated := runtime.GetSessionInfo()
	if !delegated || expiry <= now || len(paths) != 1 || paths[0] != "vm/exec:"+cur.PkgPath() {
		panic("session must expire and be scoped to this realm")
	}
	if payBy <= now || payBy > now+maxQuoteLifetime {
		panic("payment quote expired or outside validity window")
	}
	if !validCommitment(commitment) {
		panic("expected a lowercase SHA-256 commitment")
	}

	publisher := namespaceOwner(cur.PkgPath())
	if expectedPublisher != publisher {
		panic("publisher differs from the realm namespace owner")
	}
	buyer := caller.Address()
	key := buyer.String() + "/" + commitment
	if _, exists := purchases[key]; exists {
		panic("purchase already settled")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != price {
		panic("expected exactly 250000ugnot")
	}

	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	b.SendCoins(cur.Address(), publisher, sent)
	purchases[key] = receipt{buyer, publisher, now + accessLifetime, runtime.ChainHeight()}
}

func namespaceOwner(pkgPath string) address {
	parts := strings.Split(pkgPath, "/")
	if len(parts) != 5 || parts[0] != "gno.land" || parts[1] != "r" {
		panic("realm must be deployed under a publisher address")
	}
	publisher := address(parts[2])
	if !publisher.IsValid() {
		panic("realm must be deployed under a publisher address")
	}
	return publisher
}

func validCommitment(value string) bool {
	if len(value) != 64 {
		return false
	}
	for i := 0; i < len(value); i++ {
		c := value[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// Render publishes terms and a lookup by buyer and commitment for the gateway.
func Render(path string) string {
	if path == "" {
		return "# Scoped payment\n\nResource: " + resourceID + "\n\nPrice: " + strconv.FormatInt(price, 10) +
			"ugnot\n\nSettled purchases: " + strconv.Itoa(len(purchases)) + "\n"
	}
	parts := strings.Split(path, "/")
	if len(parts) != 3 || parts[0] != "receipt" || !address(parts[1]).IsValid() || !validCommitment(parts[2]) {
		return "null"
	}
	redeemed, exists := purchases[parts[1]+"/"+parts[2]]
	if !exists {
		return "null"
	}
	return `{"buyer":` + strconv.Quote(redeemed.buyer.String()) +
		`,"publisher":` + strconv.Quote(redeemed.publisher.String()) +
		`,"resource":` + strconv.Quote(resourceID) +
		`,"amount_ugnot":` + strconv.FormatInt(price, 10) +
		`,"access_until":` + strconv.FormatInt(redeemed.accessUntil, 10) +
		`,"height":` + strconv.FormatInt(redeemed.height, 10) + "}"
}
