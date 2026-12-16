package michihack

import (
	"chain"
	"chain/banker"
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
	noCoins(cur.Previous().IsUserCall())
	c := mustCat(catID)
	amount := c.due(mustHack(c.hackID))
	if amount == 0 {
		panic("nothing to claim")
	}
	c.claimed = true // before sending, so it can never be paid twice
	owner := ownerOf(catID)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), owner, coins(amount))
	chain.Emit("Claimed", "cat", strconv.Itoa(catID), "owner", owner.String(), "amount", strconv.FormatInt(amount, 10))
	return amount
}

// RefundSponsor returns a contribution when the hackathon was cancelled.
func RefundSponsor(cur realm, hackID, sponsorID int) {
	noCoins(cur.Previous().IsUserCall())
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
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), s.from, coins(s.amount))
}

// --- house ---

func mustAdmin(who address, user bool) {
	if who != admin {
		panic("only the house can do this")
	}
	noCoins(user)
}

// SetFee changes the house share for hackathons created from now on.
func SetFee(cur realm, bps int64) {
	mustAdmin(cur.Previous().Address(), cur.Previous().IsUserCall())
	mustRange("fee", bps, 0, maxFeeBps)
	feeBps = bps
}

// WithdrawFee sends the house share of one finished hackathon to the admin.
func WithdrawFee(cur realm, hackID int) {
	mustAdmin(cur.Previous().Address(), cur.Previous().IsUserCall())
	h := mustHack(hackID)
	amount := h.feeDue
	if amount == 0 {
		panic("nothing to withdraw")
	}
	h.feeDue = 0
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), admin, coins(amount))
}

// House returns the address that runs the house.
func House() address { return admin }

// SetAdmin hands the house over to another address.
func SetAdmin(cur realm, to address) {
	mustAdmin(cur.Previous().Address(), cur.Previous().IsUserCall())
	mustAddr(to)
	admin = to
}

// Hiding covers a text that shouldn't be on a page. It can't change votes,
// winners or money. The video of a hidden project is still listed, marked as
// hidden, so judges can always watch what they are voting on. There is no way
// to remove a project: that would let the house choose who is left to win.

func HideHack(cur realm, hackID int, hidden bool) {
	mustAdmin(cur.Previous().Address(), cur.Previous().IsUserCall())
	mustHack(hackID).hidden = hidden
}

func HideProject(cur realm, hackID, projectID int, hidden bool) {
	mustAdmin(cur.Previous().Address(), cur.Previous().IsUserCall())
	mustHack(hackID).project(projectID).hidden = hidden
}

func HideSponsor(cur realm, hackID, sponsorID int, hidden bool) {
	mustAdmin(cur.Previous().Address(), cur.Previous().IsUserCall())
	v := mustHack(hackID).sponsors.Get(pad(sponsorID))
	if v == nil {
		panic("sponsor not found")
	}
	v.(*sponsor).hidden = hidden
}

func HideNote(cur realm, hackID, projectID, round, seat int, hidden bool) {
	mustAdmin(cur.Previous().Address(), cur.Previous().IsUserCall())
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
