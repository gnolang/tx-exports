// PKGPATH: gno.land/r/test
package test

// End-to-end golden test of no-show settlement: two guests reserve, only one
// checks in, the no-show's deposit is forfeited to the organizer (organizer
// policy), the bond is returned, and the realm's liabilities return to zero.

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/r/turnup"
)

var (
	organizer = address("g1p0m6k7z4ngzfg8c43ggmqzh6765tytus02497f")
	attendee  = address("g1td2p6rh95cw7htydumfeg20cj2uh63khudvfzu")
	noshow    = address("g1tfpvua6na0gms8w226t0tr4tl4lflhqs4s3lkj")
	realmAddr = chain.PackageAddress("gno.land/r/turnup")
)

func main(cur realm) {
	testing.IssueCoins(organizer, chain.Coins{{"ugnot", 5_000_000}})
	testing.IssueCoins(attendee, chain.Coins{{"ugnot", 1_000_000}})
	testing.IssueCoins(noshow, chain.Coins{{"ugnot", 1_000_000}})
	printBalances("start")

	now := time.Now().Unix()

	// organizer creates a bonded event with the organizer no-show policy
	testing.SetOriginCaller(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	bondCoins := chain.Coins{{"ugnot", 1_000_000}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(organizer, realmAddr, bondCoins)
	id := turnup.CreateEvent(cross(cur), "NoShow Gala", "desc", now+40, "Lagos", "",
		1_000_000, 2, now+50, now+60, now+70, turnup.PolicyOrganizer, "", "s3cr3t-qr")

	for _, w := range []address{attendee, noshow} {
		testing.SetOriginCaller(w)
		testing.SetRealm(testing.NewUserRealm(w))
		coins := chain.Coins{{"ugnot", 1_000_000}}
		testing.SetOriginSend(coins)
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(w, realmAddr, coins)
		turnup.Reserve(cross(cur), id)
	}
	printBalances("after reservations")

	testing.SkipHeights(12) // +60s: the check-in window opens
	testing.SetOriginCaller(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	testing.SetOriginSend(chain.Coins{})
	turnup.ActivateCheckIn(cross(cur), id)

	testing.SetOriginCaller(attendee)
	testing.SetRealm(testing.NewUserRealm(attendee))
	testing.SetOriginSend(chain.Coins{})
	turnup.CheckIn(cross(cur), id, "s3cr3t-qr")
	printBalances("after check-in")

	testing.SkipHeights(4) // +20s: the event ends
	// settlement is permissionless; the attendee settles
	testing.SetOriginCaller(attendee)
	testing.SetRealm(testing.NewUserRealm(attendee))
	testing.SetOriginSend(chain.Coins{})
	turnup.Settle(cross(cur), id)
	printBalances("after settle")

	println("status:", turnup.EventStatus(id), "outcome:", turnup.EventOutcome(id))
}

func printBalances(label string) {
	ro := banker.NewReadonlyBanker()
	println(label,
		"| organizer ugnot:", ro.GetCoin(organizer, "ugnot"),
		"| attendee ugnot:", ro.GetCoin(attendee, "ugnot"),
		"| noshow ugnot:", ro.GetCoin(noshow, "ugnot"),
		"| realm ugnot:", ro.GetCoin(realmAddr, "ugnot"),
		"| realm liabilities:", turnup.TotalTrackedLiabilities())
}

// Output:
// start | organizer ugnot: 5000000 | attendee ugnot: 1000000 | noshow ugnot: 1000000 | realm ugnot: 0 | realm liabilities: 0
// after reservations | organizer ugnot: 4000000 | attendee ugnot: 0 | noshow ugnot: 0 | realm ugnot: 3000000 | realm liabilities: 3000000
// after check-in | organizer ugnot: 4000000 | attendee ugnot: 1000000 | noshow ugnot: 0 | realm ugnot: 2000000 | realm liabilities: 2000000
// after settle | organizer ugnot: 6000000 | attendee ugnot: 1000000 | noshow ugnot: 0 | realm ugnot: 0 | realm liabilities: 0
// status: 4 outcome: 1
