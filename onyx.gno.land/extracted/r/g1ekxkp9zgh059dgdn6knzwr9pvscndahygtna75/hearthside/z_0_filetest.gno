// PKGPATH: gno.land/r/dev/main

package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/dev/hearthside"
)

// End-to-end filetest: open a round with a first chip, top it up past
// the target (excess refunded), settle to the payee, sign and cheer
// the guestbook, and leave a tip in the jar.
func main(cur realm) {
	realmAddr := chain.PackageAddress("gno.land/r/dev/hearthside")
	host := testutils.TestAddress("ft-host")
	payee := testutils.TestAddress("ft-payee")
	alice := testutils.TestAddress("ft-alice")
	b := banker.NewReadonlyBanker()

	testing.SetHeight(1000)

	// Host opens an 8 GNOT round with a 5 GNOT first chip.
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	testing.SetRealm(testing.NewUserRealm(host))
	id := hearthside.OpenRound(cross(cur), "Filetest stew", payee, 8_000_000, 5000)
	println("round id:", id)
	println("after open held:", hearthside.HeldUgnot())

	// Alice chips 4 GNOT; only 3 fit, 1 comes back.
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 4_000_000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 4_000_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	println("chip accepted:", hearthside.ChipIn(cross(cur), id))
	println("alice balance:", b.GetCoin(alice, "ugnot"))

	// Host settles; the payee receives exactly the target.
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(host))
	hearthside.SettleRound(cross(cur), id)
	println("payee balance:", b.GetCoin(payee, "ugnot"))
	println("status:", hearthside.RoundStatus(id))
	println("held after settle:", hearthside.HeldUgnot())

	// Guestbook: Alice signs, the host cheers.
	testing.SetRealm(testing.NewUserRealm(alice))
	entryID := hearthside.SignGuestbook(cross(cur), "Filetest was here")
	println("entry id:", entryID)
	testing.SetRealm(testing.NewUserRealm(host))
	println("cheers:", hearthside.Cheer(cross(cur), entryID))

	// Tip jar: no keeper set in this filetest, so the tip is held.
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	hearthside.TipKeeper(cross(cur))
	println("held tips:", hearthside.HeldTips())
	println("realm balance:", b.GetCoin(realmAddr, "ugnot"))
}

// Output:
// round id: 1
// after open held: 5000000
// chip accepted: 3000000
// alice balance: 1000000
// payee balance: 8000000
// status: settled
// held after settle: 0
// entry id: 1
// cheers: 1
// held tips: 1000000
// realm balance: 1000000
