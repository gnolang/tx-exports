// Package bounty pays people who report cloned packs. It is the only Legit realm that
// holds money, so it is isolated here and nothing imports it.
//
// A claim needs clone evidence in core plus a commit-reveal of the pack's secret code.
// The commitment binds the claimer's address, so copying a revealed code is useless.
// An independent regulator approves every payout.
package bounty

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/core/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

const (
	withdrawDelay = 7 * 86400  // seconds after the last funding before a maker can withdraw
	reviewWindow  = 30 * 86400 // seconds a regulator has before the maker can reject
	fanout        = 8           // small tree nodes keep the first write to each tree cheap
	commitWindow  = 17280      // blocks
)

type pool struct {
	balance  int64 // free funds, excluding reserved
	reserved int64 // held for pending claims
	reward   int64 // per pack
	batchCap int64 // per batch
	fundedAt int64
}

type claim struct {
	id      string
	pack    string // hashed pack key
	batch   string
	maker   address
	claimer address
	amount  int64
	at      int64
	status  string // pending | paid | rejected
}

var (
	pools     = bptree.NewBPTreeN(fanout) // maker -> pool
	commits   = bptree.NewBPTreeN(fanout) // claimer|commit -> height
	claims    = bptree.NewBPTreeN(fanout) // id -> claim
	packs     = bptree.NewBPTreeN(fanout) // hashed pack key -> claim id: one claim per pack, ever
	batchUsed = bptree.NewBPTreeN(fanout) // batch -> ugnot paid or reserved
	seq       int
)

func fail(code string) { panic("legit: " + code) }

func now() int64 { return time.Now().Unix() }

func getPool(maker address) pool {
	if v := pools.Get(string(maker)); v != nil {
		return v.(pool)
	}
	return pool{}
}

func usedFor(batch string) int64 {
	if v := batchUsed.Get(batch); v != nil {
		return v.(int64)
	}
	return 0
}

func send(cur realm, to address, amt int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amt}})
}

// Fund adds the attached coins to the caller's pool and sets the reward per pack and
// the cap per batch.
// @auth maker
// @payable
func Fund(cur realm, rewardUgnot, batchCapUgnot int64) {
	if !cur.Previous().IsUserCall() {
		fail("NOT_ALLOWED")
	}
	by := cur.Previous().Address()
	if !registry.IsIssuer(by, registry.KindMaker) {
		fail("NOT_ALLOWED")
	}
	sent := unsafe.OriginSend()
	amt := sent.AmountOf("ugnot")
	if len(sent) != 1 || amt <= 0 {
		fail("WRONG_AMOUNT")
	}
	if rewardUgnot <= 0 || batchCapUgnot < rewardUgnot {
		fail("BAD_TERMS")
	}
	p := getPool(by)
	p.balance += amt
	p.reward, p.batchCap, p.fundedAt = rewardUgnot, batchCapUgnot, now()
	pools.Set(string(by), p)
	chain.Emit("BountyFunded", "maker", string(by), "amount", strconv.FormatInt(amt, 10))
}

// Withdraw returns unreserved funds once 7 days have passed since the last funding.
// @auth the pool's maker
func Withdraw(cur realm, amountUgnot int64) {
	by := cur.Previous().Address()
	p := getPool(by)
	if amountUgnot <= 0 || amountUgnot > p.balance {
		fail("BAD_AMOUNT")
	}
	if now() < p.fundedAt+withdrawDelay {
		fail("TOO_EARLY")
	}
	p.balance -= amountUgnot
	pools.Set(string(by), p)
	send(cur, by, amountUgnot)
	chain.Emit("BountyWithdrawn", "maker", string(by), "amount", strconv.FormatInt(amountUgnot, 10))
}

// CommitClaim records hex(sha256("legit/commit|" + code + "|" + caller + "|" + nonce)).
// @auth anyone
func CommitClaim(cur realm, commitHex string) {
	if !codeproof.IsHashHex(commitHex) {
		fail("BAD_HASH")
	}
	key := string(cur.Previous().Address()) + "|" + commitHex
	if commits.Has(key) {
		fail("EXISTS")
	}
	commits.Set(key, runtime.ChainHeight())
}

// RevealClaim opens a commitment at least one block later and reserves the reward.
// Registered makers, providers, outlets, collectors and offices can never claim.
// @auth whoever committed
func RevealClaim(cur realm, batchID string, index int, code, nonce string) string {
	by := cur.Previous().Address()
	if by == registry.Admin() || registry.IssuerOf(by) != "" {
		fail("NOT_ALLOWED")
	}
	key := string(by) + "|" + codeproof.Commit(code, string(by), nonce)
	v := commits.Get(key)
	if v == nil {
		fail("NO_COMMIT")
	}
	age := runtime.ChainHeight() - v.(int64)
	if age < 1 {
		fail("TOO_EARLY")
	}
	if age > commitWindow {
		fail("COMMIT_EXPIRED")
	}
	b, ok := core.BatchInfo(batchID)
	if !ok {
		fail("UNKNOWN_BATCH")
	}
	if core.CloneCount(batchID, index) < 1 {
		fail("NO_CLONE")
	}
	if codeproof.HashCode(code) != core.SoldCodeHash(batchID, index) {
		fail("BAD_CODE")
	}
	pack := codeproof.HashCode(batchID + "|" + strconv.Itoa(index))
	if packs.Has(pack) {
		fail("ALREADY_CLAIMED")
	}
	p := getPool(b.Maker)
	if p.reward == 0 || p.balance < p.reward {
		fail("NO_FUNDS")
	}
	used := usedFor(batchID)
	if used+p.reward > p.batchCap {
		fail("BATCH_CAP")
	}
	commits.Remove(key)
	p.balance -= p.reward
	p.reserved += p.reward
	pools.Set(string(b.Maker), p)
	batchUsed.Set(batchID, used+p.reward)
	seq++
	id := "C" + strconv.Itoa(seq)
	packs.Set(pack, id)
	claims.Set(id, claim{id: id, pack: pack, batch: batchID, maker: b.Maker, claimer: by, amount: p.reward, at: now(), status: "pending"})
	chain.Emit("BountyClaimed", "id", id, "batch", batchID)
	return id
}

func pending(id string) claim {
	v := claims.Get(id)
	if v == nil {
		fail("UNKNOWN_CLAIM")
	}
	c := v.(claim)
	if c.status != "pending" {
		fail("NOT_PENDING")
	}
	return c
}

// ApproveClaim pays a pending claim. Makers cannot approve: only a regulator can.
// @auth regulator
func ApproveClaim(cur realm, claimID string) {
	if !registry.IsIssuer(cur.Previous().Address(), registry.KindRegulator) {
		fail("NOT_ALLOWED")
	}
	c := pending(claimID)
	c.status = "paid"
	claims.Set(c.id, c)
	p := getPool(c.maker)
	p.reserved -= c.amount
	pools.Set(string(c.maker), p)
	send(cur, c.claimer, c.amount)
	chain.Emit("BountyPaid", "id", c.id, "amount", strconv.FormatInt(c.amount, 10))
}

// RejectClaim releases the reserved reward. The pack stays closed, because its code is
// public by now. If no regulator acts within 30 days, the maker may reject.
// @auth regulator, or the maker after 30 days
func RejectClaim(cur realm, claimID string) {
	by := cur.Previous().Address()
	c := pending(claimID)
	if !registry.IsIssuer(by, registry.KindRegulator) && !(by == c.maker && now() >= c.at+reviewWindow) {
		fail("NOT_ALLOWED")
	}
	c.status = "rejected"
	claims.Set(c.id, c)
	p := getPool(c.maker)
	p.reserved -= c.amount
	p.balance += c.amount
	pools.Set(string(c.maker), p)
	batchUsed.Set(c.batch, usedFor(c.batch)-c.amount)
	chain.Emit("BountyRejected", "id", c.id)
}

// Pool returns "balance=N|reserved=N|reward=N|batchCap=N".
// @public
func Pool(maker address) string {
	p := getPool(maker)
	return ufmt.Sprintf("balance=%d|reserved=%d|reward=%d|batchCap=%d", p.balance, p.reserved, p.reward, p.batchCap)
}

// ClaimStatus returns pending, paid, rejected or UNKNOWN.
// @public
func ClaimStatus(id string) string {
	if v := claims.Get(id); v != nil {
		return v.(claim).status
	}
	return "UNKNOWN"
}

// Render lists pools and recent claims.
func Render(path string) string {
	if path != "" {
		return "404"
	}
	out := "# Legit clone bounties\n\nFind a cloned pack, prove you hold its secret code, get paid. Claims need a regulator's approval.\n\n" +
		"_This is the only Legit realm that holds funds._\n\n## Pools\n\n"
	if pools.Size() == 0 {
		out += "None yet.\n"
	}
	pools.IterateByOffset(0, 20, func(k string, v any) bool {
		p := v.(pool)
		out += ufmt.Sprintf("- **%s**: %d ugnot per pack, %d available, %d reserved\n", sanitize.InlineText(registry.NameOf(address(k))), p.reward, p.balance, p.reserved)
		return false
	})
	out += "\n## Claims\n\n"
	if claims.Size() == 0 {
		return out + "None yet.\n"
	}
	claims.ReverseIterateByOffset(0, 20, func(k string, v any) bool {
		c := v.(claim)
		out += ufmt.Sprintf("- %s: batch %s, %d ugnot, **%s**\n", c.id, c.batch, c.amount, c.status)
		return false
	})
	return out
}
