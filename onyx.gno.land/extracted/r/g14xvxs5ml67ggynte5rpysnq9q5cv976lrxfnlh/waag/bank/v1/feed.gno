package bank

// The frozen-feed gate, generalized from the demo vault (r/demo/v1), which
// proved it live on Onyx: CHECK FIRST, CALL SECOND, NEVER CATCH. A panic
// that crosses a realm boundary cannot be caught in production: plain
// recover() does not see it, and revive() is TEST-MODE ONLY (proven the
// hard way by the M7.3 gnodev rehearsal: a bank render died with "revive()
// not enabled" on a real chain; receipt gfeed-runs/m7_bank_gnodev_rehearsal.log).
// So every price-touching entry point consults feedAnswering() before the
// oracle is ever called. The sufficiency proof (why !paused && fresh>=quorum
// implies GetPrice cannot panic) lives in the demo vault's package doc and
// relies only on the oracle's documented GetSources header contract.
//
// Scope note: the gate covers paused/stale/below-quorum. An asset the
// oracle NEVER heard of sits outside it - GetSources itself panics ("oracle:
// unknown asset") and the entry refuses with that message instead of the
// bank's frozen text. Refusal is the safe direction either way. Render,
// which must never panic, handles that state separately via a probe built
// on oracle.Render (see safeFeedProbe in render.gno).

import (
	"strconv"
	"strings"

	oracle "gno.land/r/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/oracle/v1"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/lendmath/v0"
)

// assetRegistered reports whether the oracle knows Asset at all. This is
// the ONLY registration probe that cannot panic: oracle.Render is
// contractually panic-free in every state (an empty oracle degrades to
// "no assets registered yet." without touching GetSources or GetPrice),
// and oracle v1 is IMMUTABLE on Onyx, so its per-feed header "\n## GNOT"
// is a permanently stable marker. Neither recover() nor revive() is
// available for a cross-realm panic in production, so the only safe design
// is to never make the panicking call in the first place.
func assetRegistered() bool {
	return strings.Contains(oracle.Render(""), "\n## "+Asset+"\n")
}

// feedAnswering reports whether oracle.GetPrice(Asset) will return a price
// right now instead of panicking. CALL ONLY FOR A REGISTERED ASSET: on an
// unregistered one the GetSources read itself panics (see the scope note).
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
// "asset=GNOT fresh=N/M quorum=Q" (the header is that function's documented
// stable contract for consumers).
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

// mustFeedAnswering is the gate every risk-creating, price-touching entry
// calls FIRST. The message states the policy, not just the failure.
func mustFeedAnswering(op string) {
	if !feedAnswering() {
		panic("bank: " + op + " refused while the price feed is frozen (" +
			feedStatusText() + ") - we freeze before we lie")
	}
}

// gnotPrice returns the live oracle median as a lendmath operand. CALL ONLY
// AFTER mustFeedAnswering: GetPrice panics on a frozen feed, and that panic
// crosses realms. The result is validated against lendmath's own ceiling
// (MaxLendPrice): a price above it is not a number the bank will do math on,
// and refusal is always the safe direction (O12).
func gnotPrice() int64 {
	price, _ := oracle.GetPrice(Asset)
	p := int64(price)
	lendmath.MustValidLendPrice(p)
	return p
}
