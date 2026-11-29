package ontab

import "time"

// Read views. They return plain copies so vm/qeval_json can encode them inline.

type PlanView struct {
	ID          uint64
	Merchant    string
	Name        string
	Price       int64 // ugnot per period
	Period      int64 // seconds
	Active      bool
	CreatedAt   int64
	Subscribers int
	Revenue     int64
}

type SubscriptionView struct {
	PlanID    uint64
	PlanName  string
	Merchant  string
	Price     int64
	Period    int64
	Address   string
	StartedAt int64
	ExpiresAt int64
	Paid      int64
	Periods   int64
	Active    bool
}

// Now returns the current block time in unix seconds, so clients can compare
// expiries against chain time rather than their own clock.
func Now() int64 { return time.Now().Unix() }

func PlanCount() int { return plans.Size() }

func GetPlan(planID uint64) PlanView {
	return mustGetPlan(planID).view()
}

// ListPlans returns plans newest first.
func ListPlans(offset, limit int) []PlanView {
	out := []PlanView{}
	if offset < 0 || limit <= 0 {
		return out
	}
	if limit > 50 {
		limit = 50
	}
	plans.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v.(*plan).view())
		return false
	})
	return out
}

// PlansOf returns the plans published by merchant.
func PlansOf(merchant address) []PlanView {
	out := []PlanView{}
	prefix := merchant.String() + "/"
	byOwner.Iterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		out = append(out, v.(*plan).view())
		return len(out) >= 100
	})
	return out
}

// SubscriptionsOf returns every subscription addr ever paid for, active or not.
func SubscriptionsOf(addr address) []SubscriptionView {
	out := []SubscriptionView{}
	prefix := addr.String() + "/"
	byUser.Iterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		out = append(out, v.(*subscription).view())
		return len(out) >= 100
	})
	return out
}

// Subscribers returns a page of a plan's subscribers, active or not.
func Subscribers(planID uint64, offset, limit int) []SubscriptionView {
	p := mustGetPlan(planID)
	out := []SubscriptionView{}
	if offset < 0 || limit <= 0 {
		return out
	}
	if limit > 50 {
		limit = 50
	}
	p.subscribers.IterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v.(*subscription).view())
		return false
	})
	return out
}

// ActiveCount returns how many subscribers of planID are active right now.
// It walks every subscriber, so it is meant for reads, not transactions.
func ActiveCount(planID uint64) int {
	p := mustGetPlan(planID)
	now := time.Now().Unix()
	n := 0
	p.subscribers.Iterate("", "", func(_ string, v any) bool {
		if v.(*subscription).expiresAt > now {
			n++
		}
		return false
	})
	return n
}

func (p *plan) view() PlanView {
	return PlanView{
		ID:          uint64(p.id),
		Merchant:    p.merchant.String(),
		Name:        p.name,
		Price:       p.price,
		Period:      p.period,
		Active:      p.active,
		CreatedAt:   p.createdAt,
		Subscribers: p.subscribers.Size(),
		Revenue:     p.revenue,
	}
}

func (s *subscription) view() SubscriptionView {
	p := getPlan(uint64(s.planID))
	return SubscriptionView{
		PlanID:    uint64(s.planID),
		PlanName:  p.name,
		Merchant:  p.merchant.String(),
		Price:     p.price,
		Period:    p.period,
		Address:   s.addr.String(),
		StartedAt: s.startedAt,
		ExpiresAt: s.expiresAt,
		Paid:      s.paid,
		Periods:   s.periods,
		Active:    s.expiresAt > time.Now().Unix(),
	}
}
