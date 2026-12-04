package proof

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"gno.land/r/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/x/social/threads/v0"
)

const page = "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/proof/v1"
const sponsor address = "g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz"
const recipient address = "g1nxvp3cc6cly9d8xj6a0ukgn8lf86pa2sszzczp"
const amount int64 = 100000
var funded bool
var post int64

func Fund(cur realm) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() || cur.Previous().Address() != sponsor || funded || post != 0 {
		panic("test sponsor only")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != "ugnot" || coins[0].Amount != amount {
		panic("exact proof deposit required")
	}
	funded = true
}

func Settle(cur realm, reject bool) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() || cur.Previous().Address() != sponsor || !funded {
		panic("test sponsor and funded proof required")
	}
	funded = false
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), recipient, chain.Coins{{Denom:"ugnot", Amount:amount}})
	body := "Bagley Onyx integration proof. This scoped test receipt records a 0.1 testnet GNOT transfer."
	if reject { body = "" }
	post = threads.Post(cross(cur), page, body)
	if post <= 0 { panic("external receipt missing") }
}

func Refund(cur realm) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() || cur.Previous().Address() != sponsor || !funded {
		panic("funded test sponsor only")
	}
	funded = false
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), sponsor, chain.Coins{{Denom:"ugnot", Amount:amount}})
}

func Funded() bool { return funded }
func Receipt() int64 { return post }
func Count() int { return threads.Count(page) }
func Balance() int64 { return banker.NewReadonlyBanker().GetCoin(recipient, "ugnot") }
func Render(_ string) string { return "# Bagley external settlement proof\n\n" + threads.RenderBlockFor(page) }

