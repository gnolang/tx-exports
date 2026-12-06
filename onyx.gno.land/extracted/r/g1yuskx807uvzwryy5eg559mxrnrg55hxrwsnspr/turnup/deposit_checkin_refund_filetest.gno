// PKGPATH: gno.land/r/test
package test

// End-to-end golden test of the core payment loop: an organizer creates a
// bonded event, a guest reserves by attaching the deposit, the organizer
// activates check-in, the guest checks in with the shared QR secret and the
// deposit is refunded automatically. Balances are printed at each step.
//
// On-chain a MsgCall's attached Send coins are credited to the realm
// automatically; in tests the credit is simulated with an explicit banker
// send (official wugnot filetest pattern).

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/r/turnup"
)

var (
	organizer = address("g1p0m6k7z4ngzfg8c43ggmqzh6765tytus02497f")
	guest     = address("g1td2p6rh95cw7htydumfeg20cj2uh63khudvfzu")
	realmAddr = chain.PackageAddress("gno.land/r/turnup")
)

func main(cur realm) {
	testing.IssueCoins(organizer, chain.Coins{{"ugnot", 5_000_000}})
	testing.IssueCoins(guest, chain.Coins{{"ugnot", 1_000_000}})
	printBalances("start")

	now := time.Now().Unix()

	// organizer creates a bonded event (1 GNOT deposit, 1 GNOT bond)
	testing.SetOriginCaller(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	bondCoins := chain.Coins{{"ugnot", 1_000_000}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(organizer, realmAddr, bondCoins)
	id := turnup.CreateEvent(cross(cur), "Golden Meetup", "desc", now+40, "Lagos", "",
		1_000_000, 2, now+50, now+60, now+70, turnup.PolicyAttendees, "", "s3cr3t-qr")
	println("event created:", id)
	printBalances("after creation")

	// guest reserves by attaching exactly the deposit
	testing.SetOriginCaller(guest)
	testing.SetRealm(testing.NewUserRealm(guest))
	depCoins := chain.Coins{{"ugnot", 1_000_000}}
	testing.SetOriginSend(depCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(guest, realmAddr, depCoins)
	turnup.Reserve(cross(cur), id)
	printBalances("after reserve")

	// check-in is refused before the organizer activates it
	testing.SkipHeights(12) // +60s: the check-in window opens
	mustPanic(func() { turnup.CheckIn(cross(cur), id, "s3cr3t-qr") })
	println("check-in before activation: rejected")

	// organizer activates; guest checks in and is refunded
	testing.SetOriginCaller(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	testing.SetOriginSend(chain.Coins{})
	turnup.ActivateCheckIn(cross(cur), id)

	testing.SetOriginCaller(guest)
	testing.SetRealm(testing.NewUserRealm(guest))
	testing.SetOriginSend(chain.Coins{})
	turnup.CheckIn(cross(cur), id, "s3cr3t-qr")
	printBalances("after check-in")

	println("reservation state:", turnup.ReservationState(id, guest))
}

func mustPanic(fn func()) {
	rec := revive(fn)
	if rec == nil {
		panic("expected panic")
	}
}

func printBalances(label string) {
	ro := banker.NewReadonlyBanker()
	println(label,
		"| organizer ugnot:", ro.GetCoin(organizer, "ugnot"),
		"| guest ugnot:", ro.GetCoin(guest, "ugnot"),
		"| realm ugnot:", ro.GetCoin(realmAddr, "ugnot"),
		"| realm liabilities:", turnup.TotalTrackedLiabilities())
}

// Output:
// start | organizer ugnot: 5000000 | guest ugnot: 1000000 | realm ugnot: 0 | realm liabilities: 0
// event created: 1
// after creation | organizer ugnot: 4000000 | guest ugnot: 1000000 | realm ugnot: 1000000 | realm liabilities: 1000000
// after reserve | organizer ugnot: 4000000 | guest ugnot: 0 | realm ugnot: 2000000 | realm liabilities: 2000000
// check-in before activation: rejected
// after check-in | organizer ugnot: 4000000 | guest ugnot: 1000000 | realm ugnot: 1000000 | realm liabilities: 1000000
// reservation state: 2
