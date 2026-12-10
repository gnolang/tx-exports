package balablu

// Settling claims without trusting one party.
//
//   1. Anyone challenges an open claim: they say FACT or BALABLU, attach
//      evidence and post a bond (50 points). Trading pauses.
//   2. During the window (10 minutes to 24 hours, longer when more is bet),
//      anyone may object by posting double the last bond. That flips the
//      proposed outcome and restarts the window.
//   3. The third objection sends the ruling to the council, whose majority
//      decides. Otherwise, once a window passes, anyone may finalize it.
//   4. At settlement, bonds on the losing side pay the bonds on the winning
//      side, in proportion to their size. A BALABLU ruling that came with a
//      corrected sentence opens that sentence as a new claim.
//
// Forecasts (claims with a settle date) can be challenged only once their
// date has passed, when the named source has the answer.

import "strings"

func outcomeOf(fact bool) int {
	if fact {
		return StatusFact
	}
	return StatusBalablu
}

func challenge(who address, id int, fact bool, url, quote, correction string, now int64) string {
	c := getClaim(id)
	if c == nil {
		return "no such claim"
	}
	if c.Status != StatusOpen {
		return "this claim already has a ruling or is settled"
	}
	if c.Settles != 0 && now < c.Settles {
		return "this forecast can be challenged once its settle date has passed"
	}
	correction = strings.TrimSpace(correction)
	if correction != "" {
		if fact {
			return "a correction only goes with a BALABLU challenge"
		}
		if err := checkClaimText(correction, ""); err != "" {
			return "correction: " + err
		}
	}
	if err := attachEvidence(c, who, url, quote); err != "" {
		return err
	}
	if err := spend(who, BaseBond); err != "" {
		return err
	}
	c.Status = StatusChallenged
	c.Ruling = &Ruling{
		Proposed: outcomeOf(fact),
		Bonds:    []*Bond{{Who: who, Fact: fact, Amount: BaseBond, Correction: correction}},
		Started:  now,
		Deadline: now + window(c.Volume),
	}
	return ""
}

// attachEvidence requires a source for a challenge or objection; if the claim
// already holds the maximum, the evidence still has to be a valid link.
func attachEvidence(c *Claim, who address, url, quote string) string {
	if !joined[who] {
		return "join first"
	}
	err := attachSource(c, who, url, quote)
	if err == "this claim already has 8 sources" {
		return ""
	}
	return err
}

func lastBond(r *Ruling) int64 {
	if len(r.Bonds) == 0 {
		return 0
	}
	return r.Bonds[len(r.Bonds)-1].Amount
}

func object(who address, id int, url, quote, correction string, now int64) string {
	c := getClaim(id)
	if c == nil {
		return "no such claim"
	}
	if c.Status != StatusChallenged || c.Ruling == nil {
		return "there is no open ruling to object to"
	}
	r := c.Ruling
	if now >= r.Deadline {
		return "the objection window has closed; the ruling can be finalized"
	}
	if n := len(r.Bonds); n > 0 && r.Bonds[n-1].Who == who {
		return "you made the last move; someone else has to object"
	}
	fact := r.Proposed != StatusFact // an objection argues the other side
	correction = strings.TrimSpace(correction)
	if correction != "" {
		if fact {
			return "a correction only goes with a BALABLU objection"
		}
		if err := checkClaimText(correction, ""); err != "" {
			return "correction: " + err
		}
	}
	if err := attachEvidence(c, who, url, quote); err != "" {
		return err
	}
	amount := lastBond(r) * 2
	if amount < BaseBond {
		amount = BaseBond
	}
	if err := spend(who, amount); err != "" {
		return err
	}
	r.Bonds = append(r.Bonds, &Bond{Who: who, Fact: fact, Amount: amount, Correction: correction})
	r.Proposed = outcomeOf(fact)
	r.Objections++
	if r.Objections >= MaxObjects {
		c.Status = StatusEscalated
		r.Deadline = 0
	} else {
		r.Deadline = now + window(c.Volume)
	}
	return ""
}

// finalize settles a ruling whose window passed with no objection. Anyone may
// call it: it needs no judgement, only the clock.
func finalize(id int, now int64) string {
	c := getClaim(id)
	if c == nil {
		return "no such claim"
	}
	if c.Status != StatusChallenged || c.Ruling == nil {
		return "there is no ruling waiting to be finalized"
	}
	if now < c.Ruling.Deadline {
		return "the objection window is still open"
	}
	settle(c, c.Ruling.Proposed, now)
	return ""
}

// vote is the council's part. On an escalated ruling, a majority decides.
// On an open claim, a council member may start a ruling without a bond; it
// then runs the same window, and anyone can object.
func vote(who address, id int, fact bool, now int64) string {
	if !council[who] {
		return "council only"
	}
	c := getClaim(id)
	if c == nil {
		return "no such claim"
	}
	switch c.Status {
	case StatusEscalated:
		c.Votes[who] = outcomeOf(fact)
		f, b := c.tally()
		need := councilNeed()
		if f >= need {
			settle(c, StatusFact, now)
		} else if b >= need {
			settle(c, StatusBalablu, now)
		}
		return ""
	case StatusOpen:
		if c.Settles != 0 && now < c.Settles {
			return "this forecast can be ruled on once its settle date has passed"
		}
		c.Status = StatusChallenged
		c.Ruling = &Ruling{Proposed: outcomeOf(fact), Started: now, Deadline: now + window(c.Volume), ByCouncil: true}
		return ""
	}
	return "this claim has a ruling running or is settled"
}

func (c *Claim) tally() (fact, bla int) {
	for _, v := range c.Votes {
		if v == StatusFact {
			fact++
		} else if v == StatusBalablu {
			bla++
		}
	}
	return
}

// settle closes a claim: pays the bonds, scores everyone who held a side,
// frees the proposer's slot and opens a correction if one was proposed.
func settle(c *Claim, outcome int, now int64) {
	c.Status = outcome
	c.Resolved = now
	if openBy[c.Author] > 0 && c.Corrects == 0 && c.Kind != KindCheck {
		openBy[c.Author]--
	}
	factWon := outcome == StatusFact
	correction := ""
	var corrector address
	if r := c.Ruling; r != nil {
		var win, lose int64
		for _, b := range r.Bonds {
			if b.Fact == factWon {
				win += b.Amount
			} else {
				lose += b.Amount
			}
		}
		for _, b := range r.Bonds {
			st := statsOf(b.Who)
			if b.Fact != factWon {
				st.RulingsLost++
				addProfit(b.Who, -b.Amount, now)
				continue
			}
			share := int64(0)
			if win > 0 {
				share = lose * b.Amount / win
			}
			b.Paid = b.Amount + share
			balances[b.Who] += b.Paid
			st.RulingsWon++
			addProfit(b.Who, share, now)
			if !factWon && b.Correction != "" && correction == "" {
				correction, corrector = b.Correction, b.Who
			}
		}
	}
	for _, a := range c.Traders {
		p := c.Pos[a]
		if p.Yes == p.No {
			continue
		}
		st := statsOf(a)
		st.Settled++
		if (p.Yes > p.No) == factWon {
			st.Correct++
		}
	}
	if correction != "" {
		n := newClaim(corrector, KindFact, correction,
			"FACT if the evidence on claim #"+itoa(int64(c.ID))+" supports this corrected line. BALABLU if not.",
			c.PageSlug, 70, 0, "", now)
		n.Corrects = c.ID
		c.CorrectedBy = n.ID
		for _, s := range c.Sources {
			n.Sources = append(n.Sources, s)
		}
	}
}

// void withdraws a broken claim (ambiguous, duplicate, unanswerable). Every
// stake comes back: positions refund what they cost, bonds return in full.
func void(who address, id int, now int64) string {
	if !council[who] {
		return "council only"
	}
	c := getClaim(id)
	if c == nil {
		return "no such claim"
	}
	if c.Settled() {
		return "this claim is already settled"
	}
	if r := c.Ruling; r != nil {
		for _, b := range r.Bonds {
			b.Paid = b.Amount
			balances[b.Who] += b.Amount
		}
	}
	c.Status = StatusVoid
	c.Resolved = now
	if openBy[c.Author] > 0 && c.Kind != KindCheck && c.Corrects == 0 {
		openBy[c.Author]--
	}
	return ""
}
