package bank

// The frozen-feed gate, the same policy the v1 bank and the demo vault proved
// live: CHECK FIRST, CALL SECOND, NEVER CATCH. A panic that crosses a realm
// boundary cannot be caught in production, so every price-dependent entry
// calls mustFeedAnswering before the oracle is ever asked.
//
// Scope note: the gate covers paused/stale/below-quorum. An asset the oracle
// never heard of sits outside it; that call refuses too, just with the
// oracle's own message. Refusal is the safe direction either way.

import (
	"strconv"
	"strings"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/cdpmath/v0"
	oracle "gno.land/r/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/oracle/v1"
)

// assetRegistered reports whether the oracle knows Asset at all. This is the
// only registration probe that cannot panic: oracle.Render is contractually
// panic-free in every state, and the per-feed header "\n## GNOT\n" is a
// stable marker.
func assetRegistered() bool {
	return strings.Contains(oracle.Render(""), "\n## "+Asset+"\n")
}

// feedAnswering reports whether oracle.GetPrice(Asset) will return a price
// right now instead of panicking. CALL ONLY FOR A REGISTERED ASSET: on an
// unregistered one the GetSources read itself panics.
func feedAnswering() bool {
	_, _, minFresh, paused := oracle.Config()
	if paused {
		return false
	}
	fresh, ok := parseFreshCount(oracle.GetSources(Asset))
	if !ok {
		return false // unparseable header: assume frozen, never guess
	}
	return fresh >= minFresh
}

// feedStatusText renders the feed state as a bare human-readable reason.
func feedStatusText() string {
	_, _, minFresh, paused := oracle.Config()
	if paused {
		return "oracle paused"
	}
	fresh, ok := parseFreshCount(oracle.GetSources(Asset))
	if !ok {
		return "unreadable source snapshot"
	}
	if fresh < minFresh {
		return "only " + strconv.Itoa(fresh) + " of " +
			strconv.Itoa(minFresh) + " required sources fresh"
	}
	return "ANSWERING"
}

// parseFreshCount extracts N from the oracle.GetSources header
// "asset=GNOT fresh=N/M quorum=Q", the documented stable contract.
func parseFreshCount(snapshot string) (int, bool) {
	i := strings.Index(snapshot, "fresh=")
	if i < 0 {
		return 0, false
	}
	rest := snapshot[i+len("fresh="):]
	slash := strings.IndexByte(rest, '/')
	if slash <= 0 {
		return 0, false
	}
	n, err := strconv.Atoi(rest[:slash])
	if err != nil || n < 0 {
		return 0, false
	}
	return n, true
}

// mustFeedAnswering is the gate every price-dependent entry calls FIRST.
func mustFeedAnswering(op string) {
	if !feedAnswering() {
		panic("bank v2: " + op + " refused while the price feed is frozen (" +
			feedStatusText() + ") - we freeze before we lie")
	}
}

// gnotPrice returns the live oracle median as a cdpmath operand. CALL ONLY
// AFTER mustFeedAnswering: GetPrice panics on a frozen feed, and that panic
// crosses realms. The bank refuses any price above cdpmath's own ceiling.
func gnotPrice() int64 {
	price, _ := oracle.GetPrice(Asset)
	p := int64(price)
	cdpmath.MustValidPrice(p)
	return p
}
