package ulatbulu

import (
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

// recipient returns whose turn it is in the current round: the first
// member in the locked order who has not received yet and was not
// expelled. Returns "" when everyone remaining has received.
func (c *Circle) recipient() address {
	for _, a := range c.Order {
		m := c.member(a)
		if m != nil && !m.Expelled && !m.Received {
			return a
		}
	}
	return ""
}

func (c *Circle) hasPaid(addr address) bool {
	for _, a := range c.Paid {
		if a == addr {
			return true
		}
	}
	return false
}

// Pay contributes exactly 1x the contribution for the current round
// (attach it as the call's coin payment). When the payment completes
// the pot, the pot is paid out to this round's recipient in the same
// transaction — no keeper, no organizer handling funds.
func Pay(cur realm, circleID int) {
	addr := caller(cur)
	c := mustCircle(circleID)
	require(c.Status == StatusActive, "circle is not active")
	m := c.member(addr)
	require(m != nil, "caller is not a member of this circle")
	require(!m.Expelled, "expelled members cannot pay")
	require(!c.hasPaid(addr), "already paid this round")
	requireExactPayment(c.Contribution)

	c.Paid = append(c.Paid, addr)
	c.Collected += c.Contribution
	c.TotalIn += c.Contribution
	c.log(ufmt.Sprintf("round %d: %s contributed %d%s (%d/%d paid)",
		c.Round, addr, c.Contribution, denom, len(c.Paid), len(c.activeMembers())))

	if len(c.Paid) == len(c.activeMembers()) {
		c.settleRound(0, cur, RoundPaidOut)
	}
}

// CloseRound closes the current round after its block deadline.
// Anyone may call it. Members who did not pay get a public strike;
// their missing contribution is covered from their collateral, and
// any shortfall beyond the collateral becomes a public debt to this
// round's recipient, offset from the debtor's own future payout.
// Two strikes before receiving the pot expel the member.
func CloseRound(cur realm, circleID int) {
	caller(cur)
	c := mustCircle(circleID)
	requireNoPayment()
	require(c.Status == StatusActive, "circle is not active")
	require(runtime.ChainHeight() > c.Deadline, "round deadline has not passed yet")

	recipient := c.recipient()
	var toExpel []*Member
	for _, m := range c.activeMembers() {
		if c.hasPaid(m.Addr) {
			continue
		}
		m.Strikes++
		cover := m.Collateral
		if cover > c.Contribution {
			cover = c.Contribution
		}
		m.Collateral -= cover
		c.Collected += cover
		shortfall := c.Contribution - cover
		c.log(ufmt.Sprintf("round %d: %s missed the contribution, strike #%d, %d%s covered from collateral",
			c.Round, m.Addr, m.Strikes, cover, denom))
		if shortfall > 0 && m.Addr != recipient {
			c.Debts = append(c.Debts, &Debt{From: m.Addr, To: recipient, Amount: shortfall})
			c.log(ufmt.Sprintf("round %d: %s owes %d%s to %s (collateral shortfall)",
				c.Round, m.Addr, shortfall, denom, recipient))
		}
		if m.Strikes >= 2 && !m.Received {
			toExpel = append(toExpel, m)
		}
	}

	c.settleRound(0, cur, RoundClosedShort)

	for _, m := range toExpel {
		c.expel(0, cur, m)
	}
	// Expulsion may have removed the last unpaid recipient.
	c.maybeComplete()
}

// expel removes a member with two strikes before their payout turn:
// remaining collateral first settles their outstanding debts, the
// rest is refunded. The order of the remaining members is unchanged.
func (c *Circle) expel(_ int, rlm realm, m *Member) {
	if m.Expelled {
		return
	}
	m.Expelled = true
	c.log(ufmt.Sprintf("%s expelled after %d strikes before receiving the pot", m.Addr, m.Strikes))
	for _, d := range c.Debts {
		if d.Settled || d.From != m.Addr || m.Collateral <= 0 {
			continue
		}
		pay := d.Amount
		if pay > m.Collateral {
			pay = m.Collateral
		}
		d.Amount -= pay
		if d.Amount == 0 {
			d.Settled = true
		}
		m.Collateral -= pay
		c.log(ufmt.Sprintf("debt offset: %d%s from %s collateral to %s", pay, denom, m.Addr, d.To))
		c.send(0, rlm, d.To, pay)
	}
	if m.Collateral > 0 {
		amt := m.Collateral
		m.Collateral = 0
		c.log(ufmt.Sprintf("collateral refund %d%s to expelled %s", amt, denom, m.Addr))
		c.send(0, rlm, m.Addr, amt)
	}
}

// settleRound pays the collected pot to the current recipient,
// offsetting the recipient's outstanding debts to other members from
// the pot first, then advances to the next round or completes.
func (c *Circle) settleRound(_ int, rlm realm, status string) {
	recipient := c.recipient()
	require(recipient != "", "no recipient left for this round")
	pot := c.Collected

	// Effects before sends: mark round settled and recipient served.
	c.Rounds = append(c.Rounds, RoundRecord{
		N: c.Round, Recipient: recipient, Status: status,
		Collected: pot, Payout: pot, Deadline: c.Deadline,
	})
	rm := c.member(recipient)
	rm.Received = true
	c.Collected = 0
	c.Paid = nil
	c.log(ufmt.Sprintf("round %d %s: pot %d%s to %s", c.Round, status, pot, denom, recipient))

	remaining := pot
	for _, d := range c.Debts {
		if d.Settled || d.From != recipient || remaining <= 0 {
			continue
		}
		pay := d.Amount
		if pay > remaining {
			pay = remaining
		}
		d.Amount -= pay
		if d.Amount == 0 {
			d.Settled = true
		}
		remaining -= pay
		c.log(ufmt.Sprintf("debt offset: %d%s of %s payout redirected to %s", pay, denom, recipient, d.To))
		c.send(0, rlm, d.To, pay)
	}
	c.send(0, rlm, recipient, remaining)

	c.Round++
	c.Deadline = runtime.ChainHeight() + c.RoundBlocks
	c.maybeComplete()
}

// maybeComplete finishes the circle when every remaining member has
// received the pot. Collateral then becomes claimable.
func (c *Circle) maybeComplete() {
	if c.Status != StatusActive {
		return
	}
	if c.recipient() == "" {
		c.Status = StatusCompleted
		c.log("circle completed: every remaining member received the pot; collateral is claimable")
	}
}

// TopUpCollateral refills a member's collateral after it covered a
// missed contribution. Attach the refill amount as coin payment
// (partial refills allowed); total collateral may not exceed 1x the
// contribution.
func TopUpCollateral(cur realm, circleID int) {
	addr := caller(cur)
	c := mustCircle(circleID)
	require(c.Status == StatusActive, "circle is not active")
	m := c.member(addr)
	require(m != nil && !m.Expelled, "caller is not an active member")
	missing := c.Contribution - m.Collateral
	require(missing > 0, "collateral is already full")
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == denom && sent[0].Amount > 0 && sent[0].Amount <= missing,
		ufmt.Sprintf("top-up must be 1-%d%s", missing, denom))
	amt := sent[0].Amount

	m.Collateral += amt
	c.TotalIn += amt
	c.log(ufmt.Sprintf("%s topped collateral up by %d%s (now %d%s)", addr, amt, denom, m.Collateral, denom))
}

// ClaimCollateral withdraws the caller's remaining collateral after
// the circle completed. One claim only; there is no other withdraw.
func ClaimCollateral(cur realm, circleID int) {
	addr := caller(cur)
	c := mustCircle(circleID)
	requireNoPayment()
	require(c.Status == StatusCompleted, "collateral is claimable after the circle completes")
	m := c.member(addr)
	require(m != nil, "caller is not a member of this circle")
	require(m.Collateral > 0, "no collateral left to claim")

	amt := m.Collateral
	m.Collateral = 0
	c.log(ufmt.Sprintf("collateral claim %d%s by %s", amt, denom, addr))
	c.send(0, cur, addr, amt)
}

// CustodyHeld is the ugnot this circle must currently hold:
// held collateral + current round collections. Invariant:
// TotalIn - TotalOut == CustodyHeld, and TotalOut <= TotalIn.
func (c *Circle) CustodyHeld() int64 {
	var sum int64
	for _, m := range c.Members {
		sum += m.Collateral
	}
	return sum + c.Collected
}
