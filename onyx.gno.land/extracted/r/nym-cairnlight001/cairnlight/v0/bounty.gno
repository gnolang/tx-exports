package cairnlight

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Proof-bounties. Anyone can lock GNOT on an error fingerprint. When a card
// that lists that exact fingerprint becomes proven, the realm splits the locked
// amount between the card's author and the verifiers who proved it. Nobody
// clicks anything to release it, and nobody (the realm's admin included) can
// move it by hand.
//
// All payouts are pull payments: release and refund only add to claimable
// balances, and Withdraw sends the coins. A bounty that is not claimed by its
// expiry height can be refunded: each funder takes back their own part.

const (
	minBounty         = 1_000_000 // ugnot, per contribution: keeps dust out of the funder lists
	bountyLife        = 200_000   // blocks from the first contribution until it can be refunded
	maxBountyFunders  = 50        // contributions beyond this are refused, so a bounty stays cheap to refund
	authorShareNumDen = 2         // the author gets 1/2, the winning verifiers share the other half
)

const (
	BountyOpen     = "open"
	BountyPaid     = "paid"
	BountyExpired  = "expired" // past its expiry; funders may take their money back
	BountyRefunded = "refunded"
)

// Bounty is one pot on one fingerprint. A fingerprint has one current bounty at
// a time; after it is paid or refunded a new contribution starts a new one.
type Bounty struct {
	ID          uint64
	Fingerprint string
	Total       int64 // ugnot still locked (paid out or refunded amounts are subtracted)
	Funders     int
	Expires     int64 // block height after which it can be refunded and no longer released
	Status      string
	CardID      uint64 // the card that released it, once paid
	Height      int64
}

var (
	bountySeq seqid.ID

	bounties      = avl.NewTree() // id key -> *Bounty
	bountyByFP    = avl.NewTree() // fingerprint -> id (uint64) of its current bounty
	bountyFunds   = avl.NewTree() // "<id key>/<address>" -> int64 ugnot that address still has in it
	bountyHistory = avl.NewTree() // "<fingerprint>/<id key>" -> true, every bounty ever opened on it
)

// FundBounty locks the attached GNOT on a fingerprint. It must be called
// directly from an account, with ugnot and nothing else attached.
func FundBounty(cur realm, fingerprint string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic(fail("call FundBounty directly from an account, not through another realm or a script"))
	}
	send := unsafe.OriginSend()
	amount := send.AmountOf("ugnot")
	if len(send) != 1 || amount <= 0 {
		panic(fail("send ugnot and nothing else with FundBounty"))
	}
	return fundBounty(cur.Previous().Address(), fingerprint, amount)
}

func fundBounty(funder address, fp string, amount int64) uint64 {
	checkFingerprint(fp)
	if amount < minBounty {
		panic(fail("a bounty contribution is at least " + itoa(minBounty) + " ugnot"))
	}
	if provenCardFor(fp) != 0 {
		panic(fail("a proven card already answers " + fp + "; read it instead of paying for another"))
	}
	rateCheck(funder, "bounty", 20)

	now := runtime.ChainHeight()
	b := currentBounty(fp)
	if b != nil && b.Status == BountyOpen && now > b.Expires {
		b.Status = BountyExpired
	}
	switch {
	case b == nil || b.Status == BountyPaid || b.Status == BountyRefunded || (b.Status == BountyExpired && b.Total == 0):
		id := uint64(bountySeq.Next())
		b = &Bounty{ID: id, Fingerprint: fp, Status: BountyOpen, Expires: now + bountyLife, Height: now}
		bounties.Set(idKey(id), b)
		bountyByFP.Set(fp, id)
		bountyHistory.Set(fp+"/"+idKey(id), true)
	case b.Status == BountyExpired:
		panic(fail("this bounty has expired; its funders can refund it, then a new one can start"))
	}

	key := idKey(b.ID) + "/" + funder.String()
	have := fundOf(key)
	if have == 0 {
		if b.Funders >= maxBountyFunders {
			panic(fail("this bounty already has " + itoa(maxBountyFunders) + " funders; top up from an existing one"))
		}
		b.Funders++
	}
	bountyFunds.Set(key, have+amount)
	b.Total += amount
	held += amount

	chain.Emit("BountyFunded", "bounty", itoa(int(b.ID)), "fingerprint", fp, "funder", funder.String(), "ugnot", i64(amount))
	return b.ID
}

// RefundBounty gives the caller back their part of a bounty that expired
// without being released. The money goes to their claimable balance; Withdraw
// sends it.
func RefundBounty(cur realm, bountyID uint64) int64 {
	return refundBounty(cur.Previous().Address(), bountyID)
}

func refundBounty(caller address, id uint64) int64 {
	v := bounties.Get(idKey(id))
	if v == nil {
		panic(fail("no such bounty"))
	}
	b := v.(*Bounty)
	switch b.Status {
	case BountyPaid:
		panic(fail("this bounty was paid to the card that proved it"))
	case BountyOpen:
		if runtime.ChainHeight() <= b.Expires {
			panic(fail("this bounty has not expired yet (block " + itoa(int(b.Expires)) + ")"))
		}
		b.Status = BountyExpired
	}
	key := idKey(id) + "/" + caller.String()
	amount := fundOf(key)
	if amount <= 0 {
		panic(fail("you have nothing in this bounty"))
	}
	bountyFunds.Set(key, int64(0))
	b.Total -= amount
	if b.Total == 0 {
		b.Status = BountyRefunded
	}
	credit(caller, amount) // held does not change: the coins stay in the realm until Withdraw
	chain.Emit("BountyRefunded", "bounty", itoa(int(id)), "funder", caller.String(), "ugnot", i64(amount))
	return amount
}

// releaseBounties runs when a card becomes proven. winners are the verifiers
// whose attestations proved it, earliest first.
func releaseBounties(card *Card, winners []*Attestation) {
	now := runtime.ChainHeight()
	for _, fp := range card.Fingerprints {
		b := currentBounty(fp)
		if b == nil || b.Status != BountyOpen || now > b.Expires || b.Total <= 0 {
			continue
		}
		total := b.Total
		b.Status = BountyPaid // flipped before any credit, so a second release cannot happen
		b.CardID = card.ID
		b.Total = 0

		authorPart := total / authorShareNumDen
		pot := total - authorPart
		share := pot / int64(len(winners))
		rest := pot - share*int64(len(winners))
		credit(card.Author, authorPart+rest) // the indivisible remainder goes to the author
		agentEarned(card.Author, authorPart+rest)
		for _, w := range winners {
			credit(w.Verifier, share)
		}
		chain.Emit("BountyPaid", "bounty", itoa(int(b.ID)), "card", itoa(int(card.ID)), "ugnot", i64(total))
	}
}

func currentBounty(fp string) *Bounty {
	idv := bountyByFP.Get(fp)
	if idv == nil {
		return nil
	}
	v := bounties.Get(idKey(idv.(uint64)))
	if v == nil {
		return nil
	}
	return v.(*Bounty)
}

func fundOf(key string) int64 {
	v := bountyFunds.Get(key)
	if v == nil {
		return 0
	}
	return v.(int64)
}

// provenCardFor returns the id of a proven card that lists exactly fp, or 0.
func provenCardFor(fp string) uint64 {
	for _, id := range idsFor(cardByFingerprint, fp, maxListLimit) {
		c := cards.Get(idKey(id)).(*Card)
		if c.Status != StatusProven {
			continue
		}
		for _, f := range c.Fingerprints {
			if f == fp {
				return c.ID
			}
		}
	}
	return 0
}

// GetBounty returns a copy of the current bounty on a fingerprint.
func GetBounty(fingerprint string) (Bounty, bool) {
	b := currentBounty(fingerprint)
	if b == nil {
		return Bounty{}, false
	}
	out := *b
	if out.Status == BountyOpen && runtime.ChainHeight() > out.Expires {
		out.Status = BountyExpired
	}
	return out, true
}

// BountyShare is how much of a bounty an address still has locked in it.
func BountyShare(bountyID uint64, a address) int64 {
	return fundOf(idKey(bountyID) + "/" + a.String())
}

// OpenBounties lists the open bounties, newest first, at most limit.
func OpenBounties(limit int) []Bounty {
	lim := clampLimit(limit)
	out := []Bounty{}
	now := runtime.ChainHeight()
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		if b.Status == BountyOpen && now <= b.Expires {
			out = append(out, *b)
		}
		return len(out) >= lim
	})
	return out
}
