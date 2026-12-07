package fund

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Requests for eligibility (v14). An investor's wallet asks to be screened;
// the screening agent screens it and the compliance officer decides, as for
// any wallet. The request itself decides nothing: it only tells the fund's
// desk that a wallet is waiting. The trail names no wallet; the request is a
// public transaction, so the wallet is visible on chain, as a decision is.

// MaxOpenEligibilityRequests bounds the queue.
const MaxOpenEligibilityRequests = 200

var (
	requests   = avl.NewTree() // address -> *request, open ones only
	requestSeq int64
)

type request struct {
	seq    int64
	height int64
	t      int64
}

// RequestEligibility asks the fund to screen the caller's wallet. Anyone may
// ask once at a time; a wallet already eligible, restricted, a role holder or
// one of the fund's own accounts may not.
func RequestEligibility(cur realm) int64 {
	requireLaunched()
	requireTakingSubscriptions()
	w := cur.Previous().Address()
	if isFundAccount(w) {
		panic("not an investor address")
	}
	if isRole(w) {
		panic("role holders cannot invest")
	}
	refuseSubAccount(w)
	if isRestricted(w) {
		panic("wallet is restricted")
	}
	if isEligible(w) {
		panic("wallet is already eligible")
	}
	if requests.Has(w.String()) {
		panic("this wallet has already asked; the compliance officer has not decided yet")
	}
	if requests.Size() >= MaxOpenEligibilityRequests {
		panic(ufmt.Sprintf("at most %d open requests: try again later", MaxOpenEligibilityRequests))
	}
	requestSeq++
	requests.Set(w.String(), &request{seq: requestSeq, height: heightNow(), t: now()})
	addTrail("investor", ufmt.Sprintf("A wallet asked to be screened (request #%d).", requestSeq))
	return requestSeq
}

// WithdrawEligibilityRequest takes the caller's open request back.
func WithdrawEligibilityRequest(cur realm) {
	w := cur.Previous().Address()
	if !requests.Has(w.String()) {
		panic("no open request for this wallet")
	}
	requests.Remove(w.String())
}

// OpenRequests lists up to max wallets waiting for a decision, oldest
// first, as a comma-separated string (for the fund's desk).
func OpenRequests(max int) string {
	type item struct {
		seq  int64
		addr string
	}
	var all []item
	requests.Iterate("", "", func(k string, v any) bool {
		all = append(all, item{v.(*request).seq, k})
		return false
	})
	// oldest first (insertion sort: the queue is at most 200)
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && all[j].seq < all[j-1].seq; j-- {
			all[j], all[j-1] = all[j-1], all[j]
		}
	}
	out := ""
	for i, it := range all {
		if i >= max {
			break
		}
		if i > 0 {
			out += ","
		}
		out += it.addr
	}
	return out
}

// RequestOpen reports whether a wallet has an open request.
func RequestOpen(wallet address) bool { return requests.Has(wallet.String()) }

func closeRequest(w address) {
	if requests.Has(w.String()) {
		requests.Remove(w.String())
	}
}
