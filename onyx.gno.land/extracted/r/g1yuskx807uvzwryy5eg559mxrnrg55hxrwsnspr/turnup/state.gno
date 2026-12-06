package turnup

import (
	"strconv"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// events holds every event ever created, keyed by ID. IDs come from
// nextEventID, so they are unique and never reused.
var events = map[uint64]*Event{}

// nextEventID is the ID assigned to the next created event.
var nextEventID uint64 = 1

// organizerIndex lists each organizer's event IDs, in creation order.
var organizerIndex = map[address][]uint64{}

// nowSec returns the current block time in unix seconds. All event time
// parameters and stored timestamps use unix seconds.
func nowSec() int64 {
	return time.Now().Unix()
}

// mustGetEvent returns the event or panics with a descriptive message.
func mustGetEvent(eventID uint64) *Event {
	ev, ok := events[eventID]
	if !ok {
		panic("turnup: event not found: " + strconv.FormatUint(eventID, 10))
	}
	return ev
}

// attachedUGNOT parses the coins attached to the current call. It returns
// the ugnot amount and accepts at most one attached coin. Any other coin
// combination is rejected.
//
// On-chain, the coins attached to a MsgCall are credited to this realm's
// account automatically before the realm function runs; this function only
// verifies the envelope. The sender's exact deposit amount must be attached.
func attachedUGNOT() int64 {
	sent := unsafe.OriginSend()
	switch len(sent) {
	case 0:
		return 0
	case 1:
		if sent[0].Denom != ugnotDenom {
			panic("turnup: only ugnot can be attached")
		}
		return sent[0].Amount
	default:
		panic("turnup: attach at most one ugnot coin")
	}
}

// sendUGNOT moves ugnot from this realm's account to a wallet. Amounts <= 0
// are ignored (zero-value sends are skipped so dust distributions never
// attempt invalid coin sends). Panics on failure, which aborts the whole
// transaction on-chain.
func sendUGNOT(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(ugnotDenom, amount)))
}

// ugnotBalance reads a wallet's ugnot balance without any capability.
func ugnotBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, ugnotDenom)
}

// totalTrackedLiabilities returns the sum of all outstanding guest deposit
// liabilities plus all unreturned organizer bonds tracked in realm state.
// It must always equal the realm account's ugnot balance (accounting
// invariant; verified by tests).
func totalTrackedLiabilities() int64 {
	total := int64(0)
	for _, id := range eventsMapOrderedIDs() {
		ev := events[id]
		for _, res := range ev.Reservations {
			if res.Status == ResActive {
				total += res.DepositAmount
			}
		}
		switch {
		case ev.Status == StatusOpen || ev.Status == StatusCheckInActive:
			total += ev.BondAmount
		}
	}
	return total
}

// eventsMapOrderedIDs returns all event IDs in ascending order, so
// totalTrackedLiabilities is deterministic.
func eventsMapOrderedIDs() []uint64 {
	ids := make([]uint64, 0, len(events))
	for id := range events {
		ids = append(ids, id)
	}
	// insertion sort by ID (small, deterministic, no sort import needed)
	for i := 1; i < len(ids); i++ {
		for j := i; j > 0 && ids[j] < ids[j-1]; j-- {
			ids[j], ids[j-1] = ids[j-1], ids[j]
		}
	}
	return ids
}
