package tharaasu

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// Bounties put coins behind a case: anyone may fund it, the filer pays
// confirmers who went back to the shelf, and a funder can take back their
// unspent share once the case has been quiet for reclaimBlocks.
//
// A confirmation cannot be proven (anyone can copy the filed prices), so the
// realm never pays automatically: the filer chooses whom to reward, and the
// page shows every payment next to the reading it paid for.

const (
	denom         = "ugnot"
	minFund       = 100_000      // 0.1 GNOT
	maxFund       = 100_000_000  // 100 GNOT a deposit; with 50 deposits a case the reclaim maths stays far inside int64
	reclaimBlocks = int64(50000) // about three days of quiet before a funder may reclaim
)

// Funding is one deposit into a case's bounty.
type Funding struct {
	By       address
	Amount   int64
	Height   int64
	Refunded bool
}

// Payment is one reward paid from a case's bounty.
type Payment struct {
	To     address
	Amount int64
	Height int64
}

// Fund adds the coins sent with this call to case id's bounty. It must be
// called directly by a user, with ugnot attached.
func Fund(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("fund directly from a user account")
	}
	amt := unsafe.OriginSend().AmountOf(denom)
	if amt < minFund || amt > maxFund {
		panic("send between " + strconv.FormatInt(minFund, 10) + " and " + strconv.FormatInt(maxFund, 10) + denom + " with the call")
	}
	c := mustCase(id)
	if len(c.Fundings) >= 50 {
		panic("case " + strconv.Itoa(id) + " has enough funders")
	}
	by := cur.Previous().Address()
	c.Fundings = append(c.Fundings, Funding{By: by, Amount: amt, Height: runtime.ChainHeight()})
	c.Bounty += amt
	c.Funded += amt
	c.Pool += amt
	c.LastActive = runtime.ChainHeight()
	chain.Emit("BountyFunded", "id", strconv.Itoa(id), "amount", strconv.FormatInt(amt, 10), "bounty", strconv.FormatInt(c.Bounty, 10))
}

// Reward pays amount ugnot from case id's bounty to an address that
// confirmed the case. Only the filer can call it.
func Reward(cur realm, id int, to address, amount int64) {
	c := mustCase(id)
	if cur.Previous().Address() != c.Filer {
		panic("only the filer of case " + strconv.Itoa(id) + " can reward")
	}
	confirmed := false
	for _, x := range c.Confirms {
		if x.By == to {
			confirmed = true
		}
	}
	if !confirmed {
		panic(to.String() + " has not confirmed case " + strconv.Itoa(id))
	}
	if amount <= 0 || amount > c.Bounty {
		panic("amount must be between 1 and the bounty, " + strconv.FormatInt(c.Bounty, 10) + denom)
	}
	c.Bounty -= amount
	if len(c.Payments) >= 100 {
		panic("case " + strconv.Itoa(id) + " has paid enough rewards")
	}
	c.Payments = append(c.Payments, Payment{To: to, Amount: amount, Height: runtime.ChainHeight()})
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, ugnot(amount))
	chain.Emit("BountyPaid", "id", strconv.Itoa(id), "to", to.String(), "amount", strconv.FormatInt(amount, 10))
}

// Reclaim returns a funder's unspent share of case id's bounty, once nothing
// has happened on the case for reclaimBlocks blocks.
func Reclaim(cur realm, id int) {
	c := mustCase(id)
	if h := runtime.ChainHeight(); h-c.LastActive < reclaimBlocks {
		panic("case " + strconv.Itoa(id) + " is still active; reclaim opens at block " + strconv.FormatInt(c.LastActive+reclaimBlocks, 10))
	}
	by := cur.Previous().Address()
	total := int64(0)
	for i := range c.Fundings {
		f := &c.Fundings[i]
		if f.By != by || f.Refunded {
			continue
		}
		// Unspent share, proportional to what this deposit added.
		share := f.Amount * c.Bounty / c.Pool // at most 1e8 * 5e9: no overflow
		c.Bounty -= share
		c.Pool -= f.Amount // keeps the other funders' shares exact
		total += share
		f.Refunded = true
	}
	if total == 0 {
		panic("nothing to reclaim for this address")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), by, ugnot(total))
	chain.Emit("BountyReclaimed", "id", strconv.Itoa(id), "to", by.String(), "amount", strconv.FormatInt(total, 10))
}

func ugnot(n int64) chain.Coins { return chain.Coins{chain.NewCoin(denom, n)} }

// Bounty is the unspent ugnot behind case id, readable by other realms.
func Bounty(id int) int64 {
	v := cases.Get(key(id))
	if v == nil {
		return 0
	}
	return v.(*Case).Bounty
}

func gnot(ugnot int64) string {
	s := strconv.FormatInt(ugnot%1_000_000+1_000_000, 10)[1:]
	for len(s) > 1 && s[len(s)-1] == '0' {
		s = s[:len(s)-1]
	}
	if s == "0" {
		return strconv.FormatInt(ugnot/1_000_000, 10) + " GNOT"
	}
	return strconv.FormatInt(ugnot/1_000_000, 10) + "." + s + " GNOT"
}
