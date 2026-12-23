package susucircle

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

// ResolveRound closes out a round that has missed its deadline without
// being fully funded. Anyone may call it once the deadline has passed:
// nobody gains from it, so there is nothing to protect by restricting who
// pulls the trigger, and a circle can never be held hostage by its
// organiser going quiet.
//
// What happens (the reasoning is in deadline.gno of the pure package):
//
//   - every member who paid into this round gets that payment back;
//   - every member who had not paid is marked as defaulted, which counts
//     against their reliability score;
//   - the circle moves to "defaulted" and takes no more payments.
//
// Pots already collected in earlier rounds stay with their recipients.
func ResolveRound(cur realm, id uint64) {
	who := caller(cur)
	must(susu.CheckNoPayment(unsafe.OriginSend()))

	c := mustGetCircle(id)
	next, err := susu.Next(c.status, susu.EventResolve, len(c.history) > 0)
	must(err)
	now := time.Now()
	must(susu.CanResolve(now, c.deadline, c.paidCount, c.size))

	// Bookkeeping first ...
	var owed []refund
	var defaulters []address
	for i, m := range c.members {
		if c.paid[i] {
			owed = append(owed, refund{member: m, amount: c.contribution})
		} else {
			defaulters = append(defaulters, m)
			recordOf(m).defaulted++
		}
	}
	for _, r := range owed {
		held -= r.amount
	}
	c.refunds = owed
	c.resolved = &resolution{
		round:      c.round,
		by:         who,
		at:         now,
		height:     runtime.ChainHeight(),
		deadline:   c.deadline,
		defaulters: defaulters,
	}
	c.paid = nil
	c.late = nil
	c.paidCount = 0
	c.setStatus(next)

	// ... then the coins.
	self := cur.Address()
	c.payRefunds(cur, self)
	for _, d := range defaulters {
		chain.Emit("MemberDefaulted", "id", c.num(), "member", d.String(),
			"round", strconv.Itoa(c.resolved.round))
	}
	chain.Emit("RoundResolved", "id", c.num(), "round", strconv.Itoa(c.resolved.round),
		"by", who.String(), "refunds", strconv.Itoa(len(owed)),
		"defaulters", strconv.Itoa(len(defaulters)))
	assertSolvent(self)
}
