// Package hookfactory is a permissionless cross-realm Market + Hook Factory for Kestrel DEX.
// Anyone can launch a new CLOB market pre-wired to either VolGuard or LoyaltyVIP Hook Realms
// in a single standard MsgCall transaction.
package hookfactory

import (
	"gno.land/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/v1/dex"
	"gno.land/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/loyaltyhook"
	"gno.land/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/volhook"
)

// LaunchLoyaltyMarket creates a new Kestrel CLOB market and atomically binds the LoyaltyVIP Hook Realm.
func LaunchLoyaltyMarket(cur realm, marketID, baseAsset, quoteAsset string, tickSize, minQty int64) {
	dex.CreateMarket(cross(cur), marketID, baseAsset, quoteAsset, tickSize, minQty, -1, 10)
	dex.AttachHook(cross(cur), marketID, loyaltyhook.Hook())
}

// LaunchVolGuardMarket creates a new Kestrel CLOB market and atomically binds the VolGuard Hook Realm.
func LaunchVolGuardMarket(cur realm, marketID, baseAsset, quoteAsset string, tickSize, minQty int64) {
	dex.CreateMarket(cross(cur), marketID, baseAsset, quoteAsset, tickSize, minQty, -2, 10)
	dex.AttachHook(cross(cur), marketID, volhook.Hook())
}

// Render displays the Kestrel Hook Market Factory status on gnoweb.
func Render(_ string) string {
	return "# Kestrel Hook Market Factory\n\n" +
		"Permissionless 3-way cross-realm factory that deploys new Kestrel CLOB pairs pre-wired to typed Go Hook Realms:\n\n" +
		"- `LaunchLoyaltyMarket(...)` -> binds **LoyaltyVIP Volume-Tier Hook** (`r/kestrel/loyaltyhook`)\n" +
		"- `LaunchVolGuardMarket(...)` -> binds **VolGuard Dynamic-Fee Hook** (`r/kestrel/volhook`)\n"
}
