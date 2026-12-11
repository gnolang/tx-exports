package pact

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

const maxProofLen = 200

type checkin struct {
	round   int
	at      int64     // unix seconds it was submitted
	proof   string    // short note or link, public
	against []address // members who disputed it
}

const (
	checkinOpen     = "open to dispute"
	checkinCounted  = "counted"
	checkinRejected = "rejected"
)

// CheckIn records that you did the habit in the current round. proof is a short
// note or link. Everything sent here is public and permanent.
func CheckIn(cur realm, id int, proof string) {
	mustBeCurrent(cur)
	refuseCoins()
	caller := cur.Previous().Address()

	g := mustGroup(id)
	m := g.find(caller)
	if m == nil || !m.joined {
		panic("only members who staked can check in")
	}
	now := time.Now().Unix()
	if g.status(now) != statusActive {
		panic("check-ins are only open while the group is active")
	}
	proof = strings.TrimSpace(proof)
	if proof == "" || len(proof) > maxProofLen {
		panic("proof must be 1 to " + strconv.Itoa(maxProofLen) + " bytes")
	}
	round := g.currentRound(now)
	if m.checkinFor(round) != nil {
		panic("you already checked in for round " + strconv.Itoa(round))
	}

	m.checkins = append(m.checkins, &checkin{round: round, at: now, proof: proof})
	chain.Emit("CheckedIn", "id", strconv.Itoa(id), "member", caller.String(), "round", strconv.Itoa(round))
}

// Dispute votes against another member's check-in. It is rejected once two
// thirds of the other members have voted against it.
func Dispute(cur realm, id int, who address, round int) {
	mustBeCurrent(cur)
	refuseCoins()
	caller := cur.Previous().Address()

	g := mustGroup(id)
	voter := g.find(caller)
	if voter == nil || !voter.joined {
		panic("only members who staked can dispute")
	}
	if caller == who {
		panic("you cannot vote on your own check-in")
	}
	m := g.find(who)
	if m == nil {
		panic("that address is not in this group")
	}
	c := m.checkinFor(round)
	if c == nil {
		panic("there is no check-in for that member and round")
	}
	for _, a := range c.against {
		if a == caller {
			panic("you already disputed this check-in")
		}
	}
	switch g.checkinState(c, time.Now().Unix()) {
	case checkinRejected:
		panic("this check-in is already rejected")
	case checkinCounted:
		panic("the dispute window has closed")
	}

	c.against = append(c.against, caller)
	chain.Emit("Disputed", "id", strconv.Itoa(id), "member", who.String(),
		"round", strconv.Itoa(round), "by", caller.String())
}

// votesToReject is two thirds, rounded up, of the members other than the author.
// Membership is fixed once check-ins open, so this does not move.
func (g *group) votesToReject() int {
	others := g.joinedCount() - 1
	return (2*others + 2) / 3
}

// checkinState is worked out on read, so nobody has to send a transaction to
// close a dispute window.
func (g *group) checkinState(c *checkin, now int64) string {
	switch {
	case len(c.against) > 0 && len(c.against) >= g.votesToReject():
		return checkinRejected
	case now < c.at+g.window:
		return checkinOpen
	default:
		return checkinCounted
	}
}

func (g *group) tally(m *member, now int64) (counted, pending, rejected int) {
	for _, c := range m.checkins {
		switch g.checkinState(c, now) {
		case checkinCounted:
			counted++
		case checkinOpen:
			pending++
		case checkinRejected:
			rejected++
		}
	}
	return
}

func (m *member) checkinFor(round int) *checkin {
	for _, c := range m.checkins {
		if c.round == round {
			return c
		}
	}
	return nil
}
