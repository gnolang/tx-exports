// SPDX-License-Identifier: GPL-3.0-or-later

package demo_store

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/policy"
	"gno.land/r/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/paykit"
)

const (
	pkgPath      = "gno.land/r/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/demo_store"
	paykitPath   = "gno.land/r/g1j0gmyw5lfum8766mugujdkkl49ctl8wlghsp3l/pact/paykit"
	registryName = "demo_store"
)

// Item is one catalog row. Price is the exact ugnot amount the buyer must pay.
type Item struct {
	ID    string
	Name  string
	Price int64
	Denom string
}

// ClaimRecord is a value snapshot of one fulfilled claim.
type ClaimRecord struct {
	ItemID   string
	Buyer    address
	Nonce    string
	Height   int64
	TimeUnix int64
}

var (
	configured  bool
	claims      avl.Tree
	claimLedger *policy.Ledger
)

// KitVersion is polled with vm/qeval after GPAS enables this realm.
func KitVersion() string { return "1" }

// StoreAddress is the receiver that PayRegistry must use for this catalog.
func StoreAddress() string {
	return chain.PackageAddress(pkgPath).String()
}

// Ready reports whether Setup has finished.
func Ready() bool { return configured }

func catalog() []Item {
	return []Item{
		{ID: "tea", Name: "Tavern tea", Price: 1000000, Denom: "ugnot"},
		{ID: "bread", Name: "Brown bread", Price: 2000000, Denom: "ugnot"},
		{ID: "stew", Name: "Hearth stew", Price: 5000000, Denom: "ugnot"},
	}
}

// Items returns copies of the catalog.
func Items() []Item {
	src := catalog()
	out := make([]Item, len(src))
	copy(out, src)
	return out
}

// FindItem returns a copy of one catalog row.
func FindItem(id string) (Item, bool) {
	for _, item := range catalog() {
		if item.ID == id {
			return item, true
		}
	}
	return Item{}, false
}

// Setup creates the paykit registry owned by this realm and installs its policy.
// Call it once after both realms are enabled.
func Setup(cur realm, expiryBlocks int64) {
	if configured {
		panic("demo_store: already configured")
	}
	if expiryBlocks < 0 {
		panic("demo_store: bad expiry")
	}
	paykit.CreateRegistry(cross(cur), registryName, false, expiryBlocks)
	spec := policy.AllSpec(
		policy.PauseSpec(),
		policy.AmountSpec("ugnot", 1000000, 5000000),
		policy.AllowSpec(policy.PartyReceiver, cur.Address().String()),
		policy.RateSpec("registry-pay", policy.PartyPayer, 20, 3600),
	)
	paykit.SetPolicy(cross(cur), registryName, spec.Canonical())
	configured = true
}

// Claim checks the paykit receipt, then a per-address policy, then records the claim.
// The nonce must start with itemID + "-". The receipt payer must be the caller.
// Each address can claim at most one item per 86400-second bucket.
func Claim(cur realm, itemID, nonce string) {
	if !cur.Previous().IsUserCall() {
		panic("demo_store: user call required")
	}
	if !configured {
		panic("demo_store: not configured")
	}
	item, ok := FindItem(itemID)
	if !ok {
		panic("demo_store: unknown item")
	}
	if !boundNonce(itemID, nonce) {
		panic("demo_store: bad nonce")
	}
	buyer := cur.Previous().Address()
	store := cur.Address()
	if !paykit.HasReceipt(registryName, nonce, item.Price, item.Denom, store) {
		panic("demo_store: receipt not found")
	}
	rc, found := paykit.GetReceipt(registryName, nonce, item.Price, item.Denom, store)
	if !found || rc.Payer != buyer {
		panic("demo_store: receipt payer mismatch")
	}
	key := claimKey(itemID, buyer)
	if claims.Has(key) {
		panic("demo_store: already claimed")
	}
	ctx := policy.Context{
		RegistryID: registryName,
		Payer:      buyer,
		Receiver:   store,
		Amount:     item.Price,
		Denom:      item.Denom,
		Nonce:      nonce,
		Now:        time.Now(),
		Height:     runtime.ChainHeight(),
		Paused:     false,
	}
	rules := claimRules(item)
	led := ledger()
	if err := rules.Evaluate(ctx, led); err != nil {
		panic("demo_store: " + err.Error())
	}
	policy.Commit(rules, ctx, led)
	claims.Set(key, ClaimRecord{
		ItemID:   itemID,
		Buyer:    buyer,
		Nonce:    nonce,
		Height:   runtime.ChainHeight(),
		TimeUnix: time.Now().Unix(),
	})
	chain.Emit(
		"ItemClaimed",
		"item", itemID,
		"buyer", buyer.String(),
		"nonce", nonce,
		"amount", strconv.FormatInt(item.Price, 10),
		"denom", item.Denom,
	)
}

// Claimed reports whether this buyer already took the item.
func Claimed(itemID string, buyer address) bool {
	return claims.Has(claimKey(itemID, buyer))
}

// GetClaim returns a copy of the claim record.
func GetClaim(itemID string, buyer address) (ClaimRecord, bool) {
	v := claims.Get(claimKey(itemID, buyer))
	if v == nil {
		return ClaimRecord{}, false
	}
	rc, ok := v.(ClaimRecord)
	return rc, ok
}

func claimRules(item Item) policy.Policy {
	price, err := policy.NewAmountLimit("price", item.Denom, item.Price, item.Price)
	if err != nil {
		panic(err.Error())
	}
	rate, err := policy.NewRateLimit("claim", policy.PartyPayer, 1, 86400)
	if err != nil {
		panic(err.Error())
	}
	return policy.All(price, rate)
}

func ledger() *policy.Ledger {
	if claimLedger == nil {
		claimLedger = policy.NewLedger()
	}
	return claimLedger
}

func claimKey(itemID string, buyer address) string {
	return itemID + "|" + buyer.String()
}

func boundNonce(itemID, nonce string) bool {
	prefix := itemID + "-"
	if !strings.HasPrefix(nonce, prefix) {
		return false
	}
	rest := nonce[len(prefix):]
	if len(rest) < 8 || len(nonce) > 64 {
		return false
	}
	for i := 0; i < len(rest); i++ {
		c := rest[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' {
			continue
		}
		return false
	}
	return true
}
