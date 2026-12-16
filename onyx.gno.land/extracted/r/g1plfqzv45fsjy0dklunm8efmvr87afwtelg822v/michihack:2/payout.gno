package michihack

import (
	"chain"
	"strconv"
)

// due is what a cat can withdraw right now: its prize and deposit when the
// hackathon ended well, or everything it paid when it didn't.
func (c *cat) due(h *hack) int64 {
	if c.claimed {
		return 0
	}
	switch h.status {
	case finished:
		amount := c.prize
		if c.judged == h.round {
			amount += h.deposit
		}
		return amount
	case refunding:
		return c.paid + h.deposit
	}
	return 0
}

// Claim sends a cat's money to its owner. Each cat is paid on its own, so one
// wallet that can't receive coins never blocks the rest. Anyone may call it.
func Claim(cur realm, catID int) int64 {
	noCoins(cur)
	c := mustCat(catID)
	amount := c.due(mustHack(c.hackID))
	if amount == 0 {
		panic("nothing to claim")
	}
	c.claimed = true // before sending, so it can never be paid twice
	owner := ownerOf(catID)
	send(cur, owner, amount)
	chain.Emit("Claimed", "cat", strconv.Itoa(catID), "owner", owner.String(), "amount", strconv.FormatInt(amount, 10))
	return amount
}

// RefundSponsor returns a contribution when the hackathon was cancelled.
func RefundSponsor(cur realm, hackID, sponsorID int) {
	noCoins(cur)
	h := mustHack(hackID)
	if h.status != refunding {
		panic("this hackathon wasn't cancelled")
	}
	v := h.sponsors.Get(pad(sponsorID))
	if v == nil {
		panic("sponsor not found")
	}
	s := v.(*sponsor)
	if s.refunded {
		panic("already refunded")
	}
	s.refunded = true
	send(cur, s.from, s.amount)
}

// --- house ---

func mustAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("only the house can do this")
	}
	noCoins(cur)
}

// SetFee changes the house share for hackathons created from now on.
func SetFee(cur realm, bps int64) {
	mustAdmin(cur)
	mustRange("fee", bps, 0, maxFeeBps)
	feeBps = bps
}

// WithdrawFee sends the house share of one finished hackathon to the admin.
func WithdrawFee(cur realm, hackID int) {
	mustAdmin(cur)
	h := mustHack(hackID)
	amount := h.feeDue
	if amount == 0 {
		panic("nothing to withdraw")
	}
	h.feeDue = 0
	send(cur, admin, amount)
}

// SetAdmin hands the house over to another address.
func SetAdmin(cur realm, to address) {
	mustAdmin(cur)
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
}

// Hiding covers a text that shouldn't be on a page. It can't change votes,
// winners or money. The video of a hidden project is still listed, marked as
// hidden, so judges can always watch what they are voting on. There is no way
// to remove a project: that would let the house choose who is left to win.

func HideHack(cur realm, hackID int, hidden bool) {
	mustAdmin(cur)
	mustHack(hackID).hidden = hidden
}

func HideProject(cur realm, hackID, projectID int, hidden bool) {
	mustAdmin(cur)
	mustHack(hackID).project(projectID).hidden = hidden
}

func HideNote(cur realm, hackID, projectID, round, seat int, hidden bool) {
	mustAdmin(cur)
	if v := mustHack(hackID).notes.Get(ballotKey(round, seat)); v != nil {
		b := v.(*ballot)
		ids := []byte(b.projects)
		for i := 0; i < aliveCount(ids); i++ {
			if aliveAt(ids, i) == projectID {
				b.hidden &^= 1 << uint(i)
				if hidden {
					b.hidden |= 1 << uint(i)
				}
				return
			}
		}
	}
	panic("feedback not found")
}
