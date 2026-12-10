// Package milestonevault holds ugnot in escrow for grants, bounties and
// freelance contracts and releases it milestone by milestone, once a quorum
// of reviewers approves each deliverable.
//
// The rules live in gno.land/p/nym-khanglvm001/escrow/v0; this realm adds
// custody (a realm banker), events, a solvency check after every coin
// movement, and the gnoweb interface in render.gno.
//
// Lifecycle:
//
//	CreateVault      funder locks the exact milestone total (-send)
//	ClaimVault       builder takes the work (or the pre-assigned builder starts)
//	SubmitMilestone  builder posts proof for the current milestone
//	ApproveMilestone reviewer votes; the payout moves when M of N approve
//	RequestRevision  reviewer sends the submission back with a note
//	CancelUnclaimed  funder takes the full amount back before anyone claims
//	ClawbackExpired  funder recovers what is left after the deadline
//
// Milestone numbers in this API start at 1, matching the gnoweb page.
// Reviewers may be user addresses or realm addresses, so a DAO realm can sit
// on a review panel by calling ApproveMilestone itself.
package milestonevault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-khanglvm001/escrow/v0"
)

const denom = "ugnot"

// Realm-level error messages.
const (
	ErrDirectCall = "milestonevault: CreateVault must be called directly with gnokey maketx call"
	ErrNoCoins    = "milestonevault: this function does not accept coins"
	ErrNotFound   = "milestonevault: vault not found"
	ErrInsolvent  = "milestonevault: invariant violated: realm balance is below the escrowed total"
	maxHours      = 365 * 24
)

var (
	selfPath  = unsafe.CurrentRealm().PkgPath() // fixed at deploy time
	selfAddr  = unsafe.CurrentRealm().Address()
	vaults    avl.Tree // padded id -> *escrow.Vault
	lastID    int
	deposited int64 // every ugnot ever locked
	released  int64 // every ugnot paid to builders
	refunded  int64 // every ugnot returned to funders
)

// CreateVault locks the attached ugnot for a list of milestones and returns
// the new vault ID.
//
//   - builder: an address to assign the work up front, or "" for an open bounty
//   - reviewers: comma-separated addresses, 1 to 7
//   - quorum: approvals needed per milestone, 1 to len(reviewers)
//   - milestones: "Design=1000000|Build=3000000", amounts in ugnot
//   - deadlineHours: 1 to 8760
//
// The attached coins must be exactly the milestone total, in ugnot only.
func CreateVault(cur realm, title, builder, reviewers string, quorum int, milestones string, deadlineHours int) int {
	prev := cur.Previous()
	// OriginSend describes a real deposit to this realm only for a direct
	// EOA call; an intermediate realm could have spent the envelope.
	if !prev.IsUserCall() {
		panic(ErrDirectCall)
	}
	specs, err := escrow.ParseMilestones(milestones)
	must(err)
	revs, err := escrow.ParseReviewers(reviewers)
	must(err)
	total, err := escrow.SumSpecs(specs)
	must(err)
	if deadlineHours < 1 || deadlineHours > maxHours {
		panic(escrow.ErrInvalidDuration.Error())
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != total {
		panic("milestonevault: send exactly " + strconv.FormatInt(total, 10) + "ugnot, the sum of the milestones")
	}

	now := time.Now()
	v, err := escrow.NewVault(escrow.Params{
		ID:         lastID + 1,
		Title:      title,
		Funder:     prev.Address(),
		Builder:    address(strings.TrimSpace(builder)),
		Reviewers:  revs,
		Quorum:     quorum,
		Milestones: specs,
		Now:        now,
		Duration:   time.Duration(deadlineHours) * time.Hour,
	})
	must(err)

	lastID = v.ID
	vaults.Set(key(v.ID), v)
	deposited += total
	settle(0, cur, v)
	chain.Emit("VaultCreated",
		"id", strconv.Itoa(v.ID),
		"funder", v.Funder.String(),
		"total", strconv.FormatInt(total, 10),
		"quorum", strconv.Itoa(quorum),
		"reviewers", strconv.Itoa(len(revs)),
	)
	return v.ID
}

// ClaimVault makes the caller the builder of an open vault. If the vault was
// created with a builder, only that address can claim it.
func ClaimVault(cur realm, id int) {
	noCoins(cur.Previous().IsUserCall())
	v := mustGet(id)
	caller := cur.Previous().Address()
	must(v.Claim(caller, time.Now()))
	settle(0, cur, v)
	chain.Emit("VaultClaimed", "id", strconv.Itoa(id), "builder", caller.String())
}

// SubmitMilestone posts proof (a PR, release or demo link) for the current
// milestone and opens review. Resubmitting after a revision request starts a
// new round with a fresh tally.
func SubmitMilestone(cur realm, id, milestone int, proof string) {
	noCoins(cur.Previous().IsUserCall())
	v := mustGet(id)
	must(v.Submit(cur.Previous().Address(), milestone-1, proof, time.Now()))
	settle(0, cur, v)
	chain.Emit("MilestoneSubmitted", "id", strconv.Itoa(id), "milestone", strconv.Itoa(milestone))
}

// ApproveMilestone records the caller's approval. The vote that reaches the
// quorum pays the milestone to the builder in the same transaction.
func ApproveMilestone(cur realm, id, milestone int) {
	noCoins(cur.Previous().IsUserCall())
	v := mustGet(id)
	caller := cur.Previous().Address()
	payout, err := v.Approve(caller, milestone-1, time.Now())
	must(err)
	if payout > 0 {
		released += payout
		send(0, cur, v.Builder, payout)
		chain.Emit("MilestoneReleased",
			"id", strconv.Itoa(id),
			"milestone", strconv.Itoa(milestone),
			"builder", v.Builder.String(),
			"amount", strconv.FormatInt(payout, 10),
		)
	} else {
		chain.Emit("MilestoneApproved", "id", strconv.Itoa(id), "milestone", strconv.Itoa(milestone), "reviewer", caller.String())
	}
	settle(0, cur, v)
}

// RequestRevision sends the current submission back to the builder with a
// note and clears the approvals collected so far.
func RequestRevision(cur realm, id, milestone int, note string) {
	noCoins(cur.Previous().IsUserCall())
	v := mustGet(id)
	must(v.RequestRevision(cur.Previous().Address(), milestone-1, note, time.Now()))
	settle(0, cur, v)
	chain.Emit("RevisionRequested", "id", strconv.Itoa(id), "milestone", strconv.Itoa(milestone))
}

// ClawbackExpired returns everything still escrowed to the funder once the
// deadline has passed. A milestone submitted before the deadline keeps a
// 72-hour review window first.
func ClawbackExpired(cur realm, id int) {
	noCoins(cur.Previous().IsUserCall())
	v := mustGet(id)
	refund, err := v.Clawback(cur.Previous().Address(), time.Now())
	must(err)
	refunded += refund
	send(0, cur, v.Funder, refund)
	settle(0, cur, v)
	chain.Emit("VaultClawedBack", "id", strconv.Itoa(id), "amount", strconv.FormatInt(refund, 10))
}

// CancelUnclaimed refunds the whole vault to the funder while nobody has
// claimed it yet.
func CancelUnclaimed(cur realm, id int) {
	noCoins(cur.Previous().IsUserCall())
	v := mustGet(id)
	refund, err := v.Cancel(cur.Previous().Address(), time.Now())
	must(err)
	refunded += refund
	send(0, cur, v.Funder, refund)
	settle(0, cur, v)
	chain.Emit("VaultCancelled", "id", strconv.Itoa(id), "amount", strconv.FormatInt(refund, 10))
}

// Escrowed is the total ugnot this realm must hold for all open vaults.
func Escrowed() int64 { return deposited - released - refunded }

// Stats returns lifetime totals in ugnot and the vault count.
func Stats() (lockedNow, totalReleased, totalRefunded int64, count int) {
	return Escrowed(), released, refunded, vaults.Size()
}

// VaultCount returns how many vaults exist.
func VaultCount() int { return vaults.Size() }

// send pays from this realm's address. rlm is the live cur of the crossing
// function that called it.
func send(_ int, rlm realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	b.SendCoins(rlm.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
}

// settle checks the vault's own invariants and that the realm still holds at
// least the escrowed total across every vault. Any failure aborts the
// transaction, coin movements included.
func settle(_ int, rlm realm, v *escrow.Vault) {
	must(v.CheckInvariants())
	if deposited != released+refunded+Escrowed() || Escrowed() < 0 {
		panic(ErrInsolvent)
	}
	bal := banker.NewReadonlyBanker().GetCoins(rlm.Address()).AmountOf(denom)
	if bal < Escrowed() {
		panic(ErrInsolvent)
	}
}

// noCoins rejects coins attached to a direct user call, so nobody loses funds
// by adding -send by mistake. For calls from another realm the envelope
// belongs to that realm's own call, so it is not this function's business.
func noCoins(userCall bool) {
	if userCall && len(unsafe.OriginSend()) > 0 {
		panic(ErrNoCoins)
	}
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func getVault(id int) (*escrow.Vault, bool) {
	if id < 1 {
		return nil, false
	}
	raw := vaults.Get(key(id))
	if raw == nil {
		return nil, false
	}
	return raw.(*escrow.Vault), true
}

func mustGet(id int) *escrow.Vault {
	v, ok := getVault(id)
	if !ok {
		panic(ErrNotFound)
	}
	return v
}
