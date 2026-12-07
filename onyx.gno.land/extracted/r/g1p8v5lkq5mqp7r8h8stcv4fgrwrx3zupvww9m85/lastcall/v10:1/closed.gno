package lastcall

import "gno.land/p/nt/ufmt/v0"

const (
	closedAcctCap  = 2_500_000000
	closedSideCap  = 25_000_000000
	closedAcctFull = "closed-market account cap"
	closedSideFull = "closed-market side cap"
)

var (
	closedSeq   int64
	sessionSeq  int64
	sessionSide = map[string]int64{}
	sessionAcct = map[string]int64{}
)

func closedSession(ticker string) bool {
	return !marketOpen || !pricedAfter(ticker, openedAt)
}

func heldIntoClose(p *perp) bool { return p.session != closedSeq }

func closeWaitsForOpen(p *perp) bool {
	return closedSession(p.ticker) && heldIntoClose(p)
}

func stopWaitsForOpen(p *perp) bool {
	return closeWaitsForOpen(p) && p.stopsAt >= closedAt
}

func sideKey(ticker string, isLong bool) string { return ticker + "/" + sideOf(isLong) }

func currentSession() {
	if sessionSeq != closedSeq {
		sessionSeq = closedSeq
		sessionSide = map[string]int64{}
		sessionAcct = map[string]int64{}
	}
}

func sessionSideOI(ticker string, isLong bool) int64 {
	if sessionSeq != closedSeq {
		return 0
	}
	return sessionSide[sideKey(ticker, isLong)]
}

func sessionAcctOI(owner address, ticker string, isLong bool) int64 {
	if sessionSeq != closedSeq {
		return 0
	}
	return sessionAcct[acctKey(owner, ticker, isLong)]
}

func overClosedCaps(owner address, ticker string, isLong bool, notional int64) string {
	if !closedSession(ticker) {
		return ""
	}
	if sessionAcctOI(owner, ticker, isLong)+notional > closedAcctCap {
		return closedAcctFull
	}
	if sessionSideOI(ticker, isLong)+notional > closedSideCap {
		return closedSideFull
	}
	return ""
}

func sessionAdd(p *perp) {
	if !closedSession(p.ticker) {
		return
	}
	currentSession()
	p.session = closedSeq
	sessionSide[sideKey(p.ticker, p.isLong)] += p.oi
	sessionAcct[acctKey(p.owner, p.ticker, p.isLong)] += p.oi
}

func sessionSub(p *perp, slice int64) {
	if p.session != closedSeq || sessionSeq != closedSeq {
		return
	}
	sk, ak := sideKey(p.ticker, p.isLong), acctKey(p.owner, p.ticker, p.isLong)
	sessionSide[sk] = floorZero(sessionSide[sk] - slice)
	sessionAcct[ak] = floorZero(sessionAcct[ak] - slice)
}

func closedCapped(o *order) bool {
	if marketOpen {
		return false
	}
	mark, _ := GetPrice(o.ticker)
	_, why := quotePerp(o, mark)
	return why == closedAcctFull || why == closedSideFull
}

func releaseOI(p *perp, sz, slice int64) {
	subOI(p.owner, p.ticker, p.isLong, slice)
	bookSub(p, sz, slice)
	sessionSub(p, slice)
}

// ClosedCapsOf returns, for one account and market, whether the closed-market
// caps apply now and how much of them is taken:
// closed(0/1),acctLong,acctShort,acctCap,sideLong,sideShort,sideCap at 6 dp.
func ClosedCapsOf(owner address, ticker string) string {
	closed := 0
	if closedSession(ticker) {
		closed = 1
	}
	return ufmt.Sprintf("%d,%d,%d,%d,%d,%d,%d", closed,
		sessionAcctOI(owner, ticker, true), sessionAcctOI(owner, ticker, false), closedAcctCap,
		sessionSideOI(ticker, true), sessionSideOI(ticker, false), closedSideCap)
}

// MaxPriceAge is how old, in seconds, the desk price may be before trading stops.
func MaxPriceAge() int64 { return maxPriceAge }

// MaxPendingOrders is how many orders one account may have waiting at once.
func MaxPendingOrders() int { return maxPendingOrders }

func flag(b bool) int {
	if b {
		return 1
	}
	return 0
}
