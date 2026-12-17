package gage

import (
	"chain/banker"
	"chain/runtime"

	pg "gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/gage"
)

// Every getter is read-only and returns a JSON string. Amounts are ugnot.

// Try runs a claim on an input without changing anything. Call it with a
// vm/qeval query to test inputs for free.
func Try(id uint64, input string) string {
	rec := getClaim(id)
	res := rec.claim.Check(input)
	return jobj(
		"broken", jbool(res.Broken),
		"panicked", jbool(res.Panicked),
		"reason", jstr(res.Reason),
	)
}

// CommitHash exposes the hash function so clients can cross-check theirs.
func CommitHash(input, salt string, challenger address, id uint64) string {
	return pg.CommitHash(input, salt, challenger, id)
}

// Params returns the protocol constants.
func Params() string {
	return jobj(
		"denom", jstr(Denom),
		"minStake", jint(MinStake),
		"minDuration", jint(MinDuration),
		"maxDuration", jint(MaxDuration),
		"revealDelay", jint(RevealDelay),
		"revealWindow", jint(RevealWindow),
		"expiringWindow", jint(ExpiringWindow),
		"maxBackers", jint(MaxBackers),
		"maxLiveCommits", jint(MaxLiveCommits),
		"maxInput", jint(pg.MaxInput),
		"minSaltLen", jint(pg.MinSaltLen),
	)
}

// Stats returns registry-wide totals.
func Stats() string {
	return jobj(
		"height", jint(runtime.ChainHeight()),
		"claims", jint(int64(len(claims))),
		"pending", jint(int64(len(claims)-nOpen-nBroken-nHeld)),
		"open", jint(int64(nOpen)),
		"broken", jint(int64(nBroken)),
		"held", jint(int64(nHeld)),
		"locked", jint(totalLocked),
		"paidOut", jint(totalPaidOut),
		"returned", jint(totalReturned),
		"events", jint(int64(len(feed))),
	)
}

// Solvency compares the coins the registry holds with what it owes.
// balance is always >= locked; the difference is coins sent to the realm
// address outside the protocol, which nobody can withdraw.
func Solvency() string {
	bal := banker.NewReadonlyBanker().GetCoin(selfAddr, Denom)
	return jobj("balance", jint(bal), "locked", jint(totalLocked), "solvent", jbool(bal >= totalLocked))
}

// ClaimCount returns the number of registered claims. Ids run 1..count.
func ClaimCount() int { return len(claims) }

// ClaimIDByPath returns the id registered by a claim realm, or 0.
func ClaimIDByPath(path string) uint64 { return byPath[path] }

// GetClaim returns one claim in full.
func GetClaim(id uint64) string { return claimJSON(getClaim(id), true) }

// ListClaims returns claims newest first. state is "" (everything except
// pending), "pending", "open", "expiring", "broken" or "held".
func ListClaims(state string, offset, limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	h := runtime.ChainHeight()
	items := []string{}
	total := 0
	for k := len(claims) - 1; k >= 0; k-- {
		rec := claims[k]
		ds := rec.displayState(h)
		ok := false
		switch state {
		case "":
			ok = rec.state != Pending
		case "open":
			ok = rec.state == Open
		default:
			ok = ds == state
		}
		if !ok {
			continue
		}
		if total >= offset && len(items) < limit {
			items = append(items, claimJSON(rec, false))
		}
		total++
	}
	return jobj("total", jint(int64(total)), "height", jint(h), "items", jarr(items))
}

// GetCommits returns the commit and reveal history of a claim, oldest first.
func GetCommits(id uint64, offset, limit int) string {
	rec := getClaim(id)
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	h := runtime.ChainHeight()
	items := []string{}
	for k := offset; k >= 0 && k < len(rec.commits) && len(items) < limit; k++ {
		items = append(items, commitJSON(id, k, &rec.commits[k], h))
	}
	return jobj("total", jint(int64(len(rec.commits))), "height", jint(h), "items", jarr(items))
}

// PendingCommits returns the commits of addr that can still be revealed.
func PendingCommits(addr address) string {
	h := runtime.ChainHeight()
	items := []string{}
	for _, ref := range pendings[addr] {
		rec := getClaim(ref.claim)
		c := &rec.commits[ref.index]
		if rec.state != Open || c.status != commitLive || h > revealDeadline(c.height) {
			continue
		}
		items = append(items, commitJSON(ref.claim, ref.index, c, h))
	}
	return jobj("height", jint(h), "items", jarr(items))
}

// GetProfile returns everything known about an address: its Standing and
// claims as an author, its breaks as a challenger, and what it backs.
func GetProfile(addr address) string {
	h := runtime.ChainHeight()
	authored := []string{}
	var standing int64
	held, broken := 0, 0
	if a, ok := authors[addr]; ok {
		standing, held, broken = a.standing, a.held, a.broken
		for k := len(a.claims) - 1; k >= 0; k-- {
			authored = append(authored, claimJSON(getClaim(a.claims[k]), false))
		}
	}
	breaks := []string{}
	var earned int64
	if b, ok := breakers[addr]; ok {
		earned = b.earned
		for k := len(b.breaks) - 1; k >= 0; k-- {
			br := b.breaks[k]
			breaks = append(breaks, jobj(
				"claim", juint(br.claim),
				"title", jstr(getClaim(br.claim).meta.Title),
				"height", jint(br.height),
				"amount", jint(br.amount),
			))
		}
	}
	backed := []string{}
	for _, id := range backings[addr] {
		rec := getClaim(id)
		for _, bk := range rec.backers {
			if bk.addr == addr {
				backed = append(backed, jobj(
					"claim", juint(id),
					"title", jstr(rec.meta.Title),
					"state", jstr(rec.displayState(h)),
					"amount", jint(bk.amount),
					"own", jbool(rec.author == addr),
				))
			}
		}
	}
	return jobj(
		"address", jstr(addr.String()),
		"height", jint(h),
		"standing", jint(standing),
		"held", jint(int64(held)),
		"broken", jint(int64(broken)),
		"claims", jarr(authored),
		"earned", jint(earned),
		"breaks", jarr(breaks),
		"backed", jarr(backed),
	)
}

// TopAuthors returns authors by Standing, highest first.
func TopAuthors(limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	idx := sortedBy(len(authorIx), func(a, b int) bool {
		return authors[authorIx[a]].standing > authors[authorIx[b]].standing
	})
	items := []string{}
	for _, k := range idx {
		if len(items) >= limit {
			break
		}
		addr := authorIx[k]
		a := authors[addr]
		items = append(items, jobj(
			"address", jstr(addr.String()),
			"standing", jint(a.standing),
			"claims", jint(int64(len(a.claims))),
			"held", jint(int64(a.held)),
			"broken", jint(int64(a.broken)),
		))
	}
	return jarr(items)
}

// TopBreakers returns challengers by GNOT earned, highest first.
func TopBreakers(limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	idx := sortedBy(len(breakIx), func(a, b int) bool {
		return breakers[breakIx[a]].earned > breakers[breakIx[b]].earned
	})
	items := []string{}
	for _, k := range idx {
		if len(items) >= limit {
			break
		}
		addr := breakIx[k]
		b := breakers[addr]
		items = append(items, jobj(
			"address", jstr(addr.String()),
			"earned", jint(b.earned),
			"breaks", jint(int64(len(b.breaks))),
		))
	}
	return jarr(items)
}

// ListActivity returns the event feed, newest first.
func ListActivity(offset, limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	items := []string{}
	for k := len(feed) - 1 - offset; k >= 0 && len(items) < limit; k-- {
		items = append(items, activityJSON(k, &feed[k]))
	}
	return jobj("total", jint(int64(len(feed))), "items", jarr(items))
}

// ClaimActivity returns the events of one claim, newest first.
func ClaimActivity(id uint64, limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	items := []string{}
	for k := len(feed) - 1; k >= 0 && len(items) < limit; k-- {
		if feed[k].claim == id {
			items = append(items, activityJSON(k, &feed[k]))
		}
	}
	return jarr(items)
}

// ---- encoding ----

func (rec *claimRec) displayState(h int64) string {
	if rec.state == Open && rec.expiry-h <= ExpiringWindow {
		return "expiring"
	}
	return rec.state.String()
}

// projected is the Standing the claim earns if it is held to expiry with
// the current pot.
func (rec *claimRec) projected() int64 {
	if rec.state != Open {
		return rec.standing
	}
	return rec.accrued + stakeBlocks(rec.pot, rec.expiry-rec.accruedAt)
}

func claimJSON(rec *claimRec, full bool) string {
	h := runtime.ChainHeight()
	kv := []string{
		"id", juint(rec.id),
		"path", jstr(rec.path),
		"author", jstr(rec.author.String()),
		"title", jstr(rec.meta.Title),
		"target", jstr(rec.meta.Target),
		"state", jstr(rec.displayState(h)),
		"pot", jint(rec.pot),
		"createdHeight", jint(rec.createdHeight),
		"openedHeight", jint(rec.openedHeight),
		"openedTime", jint(rec.openedTime),
		"expiry", jint(rec.expiry),
		"backers", jint(int64(len(rec.backers))),
		"commits", jint(int64(len(rec.commits))),
		"failedTries", jint(int64(rec.failedTries)),
		"panicsPass", jbool(rec.claim.PanicsPass()),
		"payout", jint(rec.payout),
		"brokenBy", jstr(rec.brokenBy.String()),
		"brokenHeight", jint(rec.brokenHeight),
		"heldHeight", jint(rec.heldHeight),
		"standing", jint(rec.projected()),
		"height", jint(h),
	}
	if full {
		bs := make([]string, 0, len(rec.backers))
		for _, bk := range rec.backers {
			bs = append(bs, jobj("address", jstr(bk.addr.String()), "amount", jint(bk.amount)))
		}
		var settleAt int64
		if rec.state == Open {
			settleAt = rec.settleableAt()
		}
		kv = append(kv,
			"property", jstr(rec.meta.Property),
			"whatBreaks", jstr(rec.meta.WhatBreaks),
			"inputFormat", jstr(rec.meta.InputFormat),
			"backerList", jarr(bs),
			"settleableAt", jint(settleAt),
			"brokenInput", jstr(rec.brokenInput),
			"brokenReason", jstr(rec.brokenReason),
			"brokenPanic", jbool(rec.brokenPanic),
		)
	}
	return jobj(kv...)
}

func commitJSON(id uint64, index int, c *commit, h int64) string {
	status := "pending"
	switch {
	case c.status == commitFailed:
		status = "held"
	case c.status == commitWon:
		status = "broke"
	case h > revealDeadline(c.height):
		status = "expired"
	}
	return jobj(
		"claim", juint(id),
		"index", jint(int64(index)),
		"challenger", jstr(c.challenger.String()),
		"hash", jstr(c.hash),
		"height", jint(c.height),
		"revealFrom", jint(c.height+RevealDelay),
		"revealUntil", jint(revealDeadline(c.height)),
		"revealHeight", jint(c.revealHeight),
		"status", jstr(status),
	)
}

func activityJSON(seq int, a *activity) string {
	title := ""
	if a.claim > 0 {
		title = getClaim(a.claim).meta.Title
	}
	return jobj(
		"seq", jint(int64(seq)),
		"height", jint(a.height),
		"time", jint(a.time),
		"kind", jstr(a.kind),
		"claim", juint(a.claim),
		"title", jstr(title),
		"actor", jstr(a.actor.String()),
		"amount", jint(a.amount),
		"note", jstr(a.note),
	)
}

// sortedBy returns 0..n-1 ordered by less (stable insertion sort; the lists
// it sorts are small and it runs only in queries).
func sortedBy(n int, less func(a, b int) bool) []int {
	idx := make([]int, n)
	for k := range idx {
		idx[k] = k
	}
	for a := 1; a < n; a++ {
		for b := a; b > 0 && less(idx[b], idx[b-1]); b-- {
			idx[b], idx[b-1] = idx[b-1], idx[b]
		}
	}
	return idx
}
