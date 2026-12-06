// PKGPATH: gno.land/r/test
package test

// Golden test of the read-only views on fresh realm state: AllEventIDs
// before any event exists (empty), after one event (single ID) and after a
// second event (ascending IDs), and EventView across the full event lifecycle
// (open -> reserved -> check-in active -> settled). The views are called
// exactly the way the frontend calls them through vm/qeval: as plain
// functions of the realm package, read-only, from an unrelated package.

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

	ids := turnup.AllEventIDs()
	println("ids at start:", len(ids), ids != nil)

	unknown := turnup.EventView(1)
	println("unknown event view id:", unknown.ID)

	now := time.Now().Unix()

	// organizer creates a bonded event (1 GNOT deposit, 1 GNOT bond)
	testing.SetOriginCaller(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	bondCoins := chain.Coins{{"ugnot", 1_000_000}}
	testing.SetOriginSend(bondCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(organizer, realmAddr, bondCoins)
	id1 := turnup.CreateEvent(cross(cur), "View Gala", "views golden test", now+40,
		"Lagos", "", 1_000_000, 2, now+50, now+60, now+70,
		turnup.PolicyAttendees, "", "s3cr3t-qr")

	ids = turnup.AllEventIDs()
	println("ids after first event:", len(ids), ids[0], ids[0] == id1)

	// a second, online-only, unbonded event with the organizer policy
	testing.SetOriginCaller(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	testing.SetOriginSend(chain.Coins{})
	id2 := turnup.CreateEvent(cross(cur), "View Side Event", "", now+40,
		"", "https://meet/views", 1_000_000, 5, now+50, now+60, now+70,
		turnup.PolicyOrganizer, "", "s3cr3t-qr")

	ids = turnup.AllEventIDs()
	println("ids after second event:", len(ids), ids[0], ids[1], ids[0] < ids[1])

	v := turnup.EventView(id1)
	println("initial view:", v.ID, v.Name, v.Status, v.Policy,
		v.DepositAmount, v.BondAmount, v.Capacity, v.ReservedCount, v.AttendeesCount, v.Locked)
	println("initial descriptive:", v.Description == "views golden test", v.Location == "Lagos",
		v.OnlineDetails == "", v.Organizer == organizer, v.Beneficiary == "")
	println("initial schedule:", v.EventTime == now+40, v.ReservationCutoff == now+50,
		v.CheckInOpen == now+60, v.EndTime == now+70)

	v2 := turnup.EventView(id2)
	println("second event view:", v2.ID, v2.Name, v2.Status, v2.Policy, v2.BondAmount,
		v2.Capacity, v2.ReservedCount, v2.AttendeesCount, v2.OnlineDetails == "https://meet/views")

	// guest reserves on the first event
	testing.SetOriginCaller(guest)
	testing.SetRealm(testing.NewUserRealm(guest))
	depCoins := chain.Coins{{"ugnot", 1_000_000}}
	testing.SetOriginSend(depCoins)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(guest, realmAddr, depCoins)
	turnup.Reserve(cross(cur), id1)

	v = turnup.EventView(id1)
	println("after reserve:", v.Status, v.ReservedCount, v.AttendeesCount, v.Locked, v.Capacity)

	rv := turnup.ReservationView(id1, guest)
	println("res view after reserve:", rv.State, rv.DepositAmount, rv.OfferedTo == "", rv.CheckedInAt == 0)
	rvNone := turnup.ReservationView(id2, guest)
	println("res view no reservation:", rvNone.State, rvNone.DepositAmount, rvNone.OfferedTo == "")
	rvMissing := turnup.ReservationView(999999, guest)
	println("res view unknown event:", rvMissing.State, rvMissing.DepositAmount)

	// organizer activates; guest checks in and is refunded
	testing.SkipHeights(12) // +60s: the check-in window opens
	testing.SetOriginCaller(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	testing.SetOriginSend(chain.Coins{})
	turnup.ActivateCheckIn(cross(cur), id1)

	testing.SetOriginCaller(guest)
	testing.SetRealm(testing.NewUserRealm(guest))
	testing.SetOriginSend(chain.Coins{})
	turnup.CheckIn(cross(cur), id1, "s3cr3t-qr")

	v = turnup.EventView(id1)
	println("after check-in:", v.Status, v.ReservedCount, v.AttendeesCount, v.Locked)

	rv = turnup.ReservationView(id1, guest)
	println("res view after check-in:", rv.State, rv.CheckedInAt > 0, rv.OfferedTo == "", rv.DepositAmount)

	// settlement is permissionless; the guest settles
	testing.SkipHeights(4) // +20s: the event ends
	testing.SetOriginCaller(guest)
	testing.SetRealm(testing.NewUserRealm(guest))
	testing.SetOriginSend(chain.Coins{})
	turnup.Settle(cross(cur), id1)

	v = turnup.EventView(id1)
	println("after settle:", v.Status, v.Outcome, v.ReservedCount, v.AttendeesCount, v.Locked)

	rv = turnup.ReservationView(id1, guest)
	println("res view after settle:", rv.State, rv.DepositAmount)

	ids = turnup.AllEventIDs()
	println("ids at end:", len(ids), ids[0], ids[1], id1, id2)
}

// Output:
// ids at start: 0 true
// unknown event view id: 0
// ids after first event: 1 1 true
// ids after second event: 2 1 2 true
// initial view: 1 View Gala 1 1 1000000 1000000 2 0 0 false
// initial descriptive: true true true true true
// initial schedule: true true true true
// second event view: 2 View Side Event 1 2 0 5 0 0 true
// after reserve: 1 1 0 true 2
// res view after reserve: 1 1000000 true true
// res view no reservation: 0 0 true
// res view unknown event: 0 0
// after check-in: 2 1 1 true
// res view after check-in: 2 true true 1000000
// after settle: 4 1 1 1 true
// res view after settle: 2 1000000
// ids at end: 2 1 2 1 2
