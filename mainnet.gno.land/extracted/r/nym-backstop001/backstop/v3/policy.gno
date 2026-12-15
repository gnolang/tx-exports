package backstop

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-backstop001/solvency/v1"
)

var (
	policies            = avl.NewTree() // pid -> *Policy
	byOwner             = avl.NewTree() // owner:vault:pid -> uint64
	nextPolicyID uint64 = 1
)

// Quote returns the premium for covering amount for days on vault.
func Quote(vault string, amount int64, days int) int64 {
	l := mustListing(vault)
	return solvency.Premium(amount, l.Params.RateBpsPerYear, days)
}

// BuyCover buys deposit cover (SPEC §7.5). Send at least Quote(...) ugnot;
// the excess is refunded. Cover can never exceed the caller's verified
// deposit, and can only be bought while the vault is fully backed.
func BuyCover(cur realm, vault string, amount int64, days int) uint64 {
	who := signer()
	l := mustListing(vault)
	p := l.Pool
	now := time.Now()
	process(l, now)

	if p.Phase != PhaseOpen {
		panic("backstop: pool is not open")
	}
	if solvency.BackingBps(holdsOf(vault), l.OwesTotal) < solvency.BpsDenom {
		panic("backstop: vault is not fully backed; cover unavailable")
	}
	if amount < MinPolicy {
		panic("backstop: cover below minimum")
	}
	if days < l.Params.MinDays || days > l.Params.MaxDays {
		panic("backstop: duration out of range")
	}
	active, count := activeCoverOf(l, who, now)
	if count >= MaxPoliciesPerAccount {
		panic("backstop: too many active policies on this vault")
	}
	if active+amount > getInt(l.Ledger, who.String()) {
		panic("backstop: cover exceeds your verified deposit")
	}
	if p.OutstandingCover+amount > p.Coins {
		panic("backstop: pool capacity exceeded")
	}
	premium := solvency.Premium(amount, l.Params.RateBpsPerYear, days)
	if unsafe.OriginSend().AmountOf(denom) < premium {
		panic("backstop: premium not paid, need " + strconv.FormatInt(premium, 10) + " ugnot")
	}

	id := nextPolicyID
	nextPolicyID++
	end := now.Add(time.Duration(days) * 24 * time.Hour)
	pol := &Policy{
		ID: id, Vault: vault, Owner: who,
		Cover: amount, Premium: premium,
		Start: now, ActiveAt: now.Add(l.Params.ActivationDelay), ExpiresAt: end,
	}
	got := takeIn(cur, p, premium)
	pol.Rate = p.Accrual.Add(premium, now.Unix(), end.Unix())
	p.OutstandingCover += amount
	p.PolicyCount++
	policies.Set(pid(id), pol)
	byOwner.Set(who.String()+":"+vault+":"+pid(id), id)
	p.ExpiryIndex.Set(padInt(end.Unix())+":"+pid(id), id)
	l.note("cover", who, amount, id)
	if refund := got - premium; refund > 0 {
		send(cur, who, refund) // never entered tracked: not pool money
	}
	chain.Emit("CoverBought",
		"vault", vault, "who", who.String(), "id", strconv.FormatUint(id, 10),
		"cover", strconv.FormatInt(amount, 10), "premium", strconv.FormatInt(premium, 10),
		"activeAt", strconv.FormatInt(pol.ActiveAt.Unix(), 10),
		"expiresAt", strconv.FormatInt(end.Unix(), 10))
	return id
}

// activeCoverOf sums the caller's live (not expired, not claimed) cover.
func activeCoverOf(l *Listing, who address, now time.Time) (int64, int) {
	var total int64
	count := 0
	prefix := who.String() + ":" + l.Path + ":"
	byOwner.Iterate(prefix, prefix+"~", func(_ string, v any) bool {
		pol := mustPolicy(v.(uint64))
		if !pol.Expired && !pol.Claimed && pol.Cover > 0 && now.Before(pol.ExpiresAt) {
			total += pol.Cover
			count++
		}
		return false
	})
	return total, count
}

// shrinkCover keeps cover <= deposit after a withdrawal (newest first).
// The premium is not refunded (SPEC §7.5).
func shrinkCover(l *Listing, who address, newBal int64, now time.Time) {
	active, _ := activeCoverOf(l, who, now)
	excess := active - newBal
	if excess <= 0 {
		return
	}
	prefix := who.String() + ":" + l.Path + ":"
	byOwner.ReverseIterate(prefix, prefix+"~", func(_ string, v any) bool {
		pol := mustPolicy(v.(uint64))
		if pol.Expired || pol.Claimed || pol.Cover == 0 || !now.Before(pol.ExpiresAt) {
			return false
		}
		cut := min64(pol.Cover, excess)
		pol.Cover -= cut
		l.Pool.OutstandingCover -= cut
		excess -= cut
		chain.Emit("CoverShrunk",
			"vault", l.Path, "who", who.String(), "id", strconv.FormatUint(pol.ID, 10),
			"newCover", strconv.FormatInt(pol.Cover, 10))
		return excess <= 0
	})
}

func mustPolicy(id uint64) *Policy {
	v := policies.Get(pid(id))
	if v == nil {
		panic("backstop: unknown policy " + strconv.FormatUint(id, 10))
	}
	return v.(*Policy)
}

// GetPolicy returns a copy of a policy for display.
func GetPolicy(id uint64) Policy { return *mustPolicy(id) }
