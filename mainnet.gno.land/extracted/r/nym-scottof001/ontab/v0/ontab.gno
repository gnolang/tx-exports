// Package ontab is an on-chain subscription protocol: merchants publish plans,
// users prepay one or more periods in GNOT, and any realm can check whether an
// address has an active subscription.
//
// Payments go straight to the merchant in the same transaction; this realm
// never holds funds. Subscribing again while a subscription is active extends
// it from its current expiry, so nobody loses paid time by renewing early.
//
// Gating an action in another realm takes one line:
//
//	if !ontab.IsActive(planID, cur.Previous().Address()) {
//		panic("members only")
//	}
//
// Plans are immutable once created (price and period never change), so a
// subscriber always gets what they paid for. A merchant can pause a plan to
// stop new subscriptions; existing ones keep running until they expire.
package ontab

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	Denom = "ugnot"

	MinPeriodSeconds = int64(60)
	MaxPeriodSeconds = int64(366 * 24 * 60 * 60)
	MaxPrice         = int64(1_000_000_000_000_000) // 1e9 GNOT, keeps price*periods far from overflow
	MaxPeriodsPerPay = int64(36)
	MaxNameLen       = 64
)

type plan struct {
	id        seqid.ID
	merchant  address
	name      string
	price     int64 // ugnot per period
	period    int64 // seconds
	active    bool
	createdAt int64 // unix seconds

	revenue     int64
	subscribers avl.Tree // address string -> *subscription
}

type subscription struct {
	planID    seqid.ID
	addr      address
	startedAt int64 // first payment, unix seconds
	expiresAt int64 // unix seconds
	paid      int64 // ugnot, all time
	periods   int64 // all time
}

var (
	plans    avl.Tree // seqid string -> *plan
	byOwner  avl.Tree // merchant + "/" + seqid -> *plan
	byUser   avl.Tree // subscriber + "/" + seqid -> *subscription
	nextPlan seqid.ID
)

// CreatePlan publishes a plan billed `priceUgnot` per `periodSeconds`, paid to
// the caller. It returns the new plan's id.
func CreatePlan(cur realm, name string, priceUgnot, periodSeconds int64) uint64 {
	if !validName(name) {
		panic("ontab: name must be 1-64 characters without control characters")
	}
	if priceUgnot < 1 || priceUgnot > MaxPrice {
		panic("ontab: price must be between 1 and " + strconv.FormatInt(MaxPrice, 10) + " ugnot")
	}
	if periodSeconds < MinPeriodSeconds || periodSeconds > MaxPeriodSeconds {
		panic("ontab: period must be between 60 seconds and 366 days")
	}

	merchant := cur.Previous().Address()
	id := nextPlan.Next()
	p := &plan{
		id:        id,
		merchant:  merchant,
		name:      name,
		price:     priceUgnot,
		period:    periodSeconds,
		active:    true,
		createdAt: time.Now().Unix(),
	}
	plans.Set(id.String(), p)
	byOwner.Set(merchant.String()+"/"+id.String(), p)

	chain.Emit("PlanCreated",
		"plan", strconv.FormatUint(uint64(id), 10),
		"merchant", merchant.String(),
		"price", strconv.FormatInt(priceUgnot, 10),
		"period", strconv.FormatInt(periodSeconds, 10),
	)
	return uint64(id)
}

// SetPlanActive pauses (false) or resumes (true) new subscriptions to a plan.
// Only the plan's merchant can call it. Existing subscriptions are unaffected.
func SetPlanActive(cur realm, planID uint64, active bool) {
	p := mustGetPlan(planID)
	if cur.Previous().Address() != p.merchant {
		panic("ontab: only the merchant can change this plan")
	}
	p.active = active
	chain.Emit("PlanStatus", "plan", strconv.FormatUint(planID, 10), "active", strconv.FormatBool(active))
}

// Subscribe pays for `periods` periods of a plan. The call must carry exactly
// price*periods ugnot, which is forwarded to the merchant. An active
// subscription is extended from its current expiry; an expired or new one
// starts now.
func Subscribe(cur realm, planID uint64, periods int64) {
	// OriginSend describes coins that really landed in this realm only for a
	// direct wallet call; a MsgRun script or another realm could attach coins
	// and spend them elsewhere.
	if !cur.Previous().IsUserCall() {
		panic("ontab: Subscribe must be called directly from a wallet")
	}
	p := mustGetPlan(planID)
	if !p.active {
		panic("ontab: plan is paused")
	}
	if periods < 1 || periods > MaxPeriodsPerPay {
		panic("ontab: periods must be between 1 and 36")
	}
	subscriber := cur.Previous().Address()
	if subscriber == p.merchant {
		panic("ontab: merchants cannot subscribe to their own plan")
	}

	due := p.price * periods
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount != due {
		panic("ontab: send exactly " + strconv.FormatInt(due, 10) + Denom)
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), p.merchant, chain.Coins{chain.NewCoin(Denom, due)})

	now := time.Now().Unix()
	s := p.getSub(subscriber)
	if s == nil {
		s = &subscription{planID: p.id, addr: subscriber, startedAt: now, expiresAt: now}
		p.subscribers.Set(subscriber.String(), s)
		byUser.Set(subscriber.String()+"/"+p.id.String(), s)
	}
	if s.expiresAt < now {
		s.expiresAt = now
	}
	s.expiresAt += periods * p.period
	s.paid += due
	s.periods += periods
	p.revenue += due

	chain.Emit("Subscribed",
		"plan", strconv.FormatUint(planID, 10),
		"subscriber", subscriber.String(),
		"periods", strconv.FormatInt(periods, 10),
		"paid", strconv.FormatInt(due, 10),
		"expiresAt", strconv.FormatInt(s.expiresAt, 10),
	)
}

// IsActive reports whether addr has an unexpired subscription to planID.
// Unknown plans report false rather than panicking, so callers can gate on it
// directly.
func IsActive(planID uint64, addr address) bool {
	return ExpiresAt(planID, addr) > time.Now().Unix()
}

// ExpiresAt returns the unix time at which addr's subscription to planID ends,
// or 0 if there is none.
func ExpiresAt(planID uint64, addr address) int64 {
	p := getPlan(planID)
	if p == nil {
		return 0
	}
	s := p.getSub(addr)
	if s == nil {
		return 0
	}
	return s.expiresAt
}

func (p *plan) getSub(addr address) *subscription {
	v := p.subscribers.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*subscription)
}

func getPlan(id uint64) *plan {
	v := plans.Get(seqid.ID(id).String())
	if v == nil {
		return nil
	}
	return v.(*plan)
}

func mustGetPlan(id uint64) *plan {
	p := getPlan(id)
	if p == nil {
		panic("ontab: unknown plan " + strconv.FormatUint(id, 10))
	}
	return p
}

func validName(s string) bool {
	if s == "" || len(s) > MaxNameLen {
		return false
	}
	for _, c := range s {
		if c < 0x20 || c == 0x7f {
			return false
		}
	}
	return true
}
