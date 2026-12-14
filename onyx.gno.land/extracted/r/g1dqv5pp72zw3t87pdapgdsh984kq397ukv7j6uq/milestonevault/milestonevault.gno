// Package milestonevault is MilestoneVault, a multi-milestone escrow
// realm for freelance work on Gno.land.
//
// A client opens a contract naming a freelancer, then funds it milestone
// by milestone. Each milestone's ugnot sits in this realm's escrow until
// one of four things happens:
//
//   - the client approves the submitted deliverable  -> freelancer paid
//   - the client rejects it                          -> back to funded,
//     the freelancer can resubmit
//   - the review window lapses with no client action -> anyone may call
//     AutoRelease and the freelancer is paid (ghosting protection)
//   - the client cancels a not-yet-submitted milestone -> client refunded
//
// Money rules:
//   - Payable entry points require a direct user call
//     (runtime.AssertOriginCall inline + cur.Previous().IsUserCall())
//     before unsafe.OriginSend() is read, so an intermediary realm can
//     never present the origin-send envelope as its own payment.
//   - The attached coins must be exactly the milestone amount.
//   - State is updated before any coins move, and payouts use a
//     BankerTypeRealmSend banker created fresh inside the call; it is
//     never stored or passed around.
//   - Non-payable entry points reject attached coins so nothing can be
//     stranded in the realm by accident.
//
// Time is block time (time.Now() in the GnoVM is the deterministic block
// header time). 1 GNOT = 1,000,000 ugnot.
package milestonevault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom = "ugnot"

	// maxMilestones caps one contract so Render pages stay readable.
	maxMilestones = 8
	// minMilestoneUgnot is a dust floor: 0.01 GNOT.
	minMilestoneUgnot = 10_000
	// maxMilestoneUgnot caps a single milestone at 1,000,000 GNOT,
	// far above any testnet balance, as an overflow guard.
	maxMilestoneUgnot = 1_000_000_000_000

	minReviewDays = 1
	maxReviewDays = 30
	secondsPerDay = 86_400
)

// MilestoneStatus is the lifecycle state of one milestone.
type MilestoneStatus int

const (
	StatusFunded MilestoneStatus = iota
	StatusSubmitted
	StatusPaid
	StatusCancelled
)

func (s MilestoneStatus) String() string {
	switch s {
	case StatusFunded:
		return "funded"
	case StatusSubmitted:
		return "submitted"
	case StatusPaid:
		return "paid"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

// Milestone is one funded slice of a contract.
type Milestone struct {
	Label       string
	Amount      int64 // ugnot held in escrow while funded/submitted
	Status      MilestoneStatus
	Deliverable string // link or note set by the freelancer
	SubmittedAt int64  // unix block time of the latest submission
	Rejections  int
	AutoPaid    bool // true when paid via AutoRelease, not approval
}

// Contract is one client/freelancer agreement.
type Contract struct {
	ID         int
	Client     address
	Freelancer address
	Title      string
	ReviewDays int
	Milestones []*Milestone
	CreatedAt  int64
	Tips       int64 // ugnot tipped to the freelancer through this contract
}

var (
	contracts   []*Contract
	totalEscrow int64 // ugnot currently locked across all contracts
	totalPaid   int64 // ugnot released to freelancers, all time
	totalRefund int64 // ugnot refunded to clients, all time

	paidCount   map[address]int   // milestones paid per freelancer
	earnedTotal map[address]int64 // ugnot earned per freelancer
)

func init() {
	paidCount = make(map[address]int)
	earnedTotal = make(map[address]int64)
}

// ---------- helpers ----------

func nowUnix() int64 {
	return time.Now().Unix()
}

func caller(cur realm) address {
	return cur.Previous().Address()
}

// mustDirectUser is inlined by hand in payable entry points instead of
// being called from here: runtime.AssertOriginCall is frame-sensitive.
// This helper only covers the IsUserCall half for non-payable paths.
func mustNoCoins(cur realm) {
	if cur.Previous().IsUserCall() && !unsafe.OriginSend().IsZero() {
		panic("milestonevault: do not attach coins to this call")
	}
}

func mustExactPayment(want int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != want {
		panic("milestonevault: attach exactly " + strconv.FormatInt(want, 10) + " ugnot")
	}
}

// cleanText validates user text that Render will echo as Markdown.
// Markdown/HTML metacharacters are rejected rather than escaped, so a
// title can never break out of the rendered page.
func cleanText(s string, maxLen int, field string) string {
	s = strings.TrimSpace(s)
	if len(s) == 0 {
		panic("milestonevault: " + field + " must not be empty")
	}
	if len(s) > maxLen {
		panic("milestonevault: " + field + " is too long (max " + strconv.Itoa(maxLen) + " chars)")
	}
	for _, c := range s {
		if c < 0x20 || c == 0x7f {
			panic("milestonevault: " + field + " contains control characters")
		}
		switch c {
		case '<', '>', '[', ']', '(', ')', '#', '*', '`', '|', '\\', '{', '}':
			panic("milestonevault: " + field + " contains a forbidden character")
		}
	}
	return s
}

func mustContract(id int) *Contract {
	if id < 1 || id > len(contracts) {
		panic("milestonevault: unknown contract id")
	}
	return contracts[id-1]
}

func mustMilestone(c *Contract, idx int) *Milestone {
	if idx < 0 || idx >= len(c.Milestones) {
		panic("milestonevault: unknown milestone index")
	}
	return c.Milestones[idx]
}

func mustClient(cur realm, c *Contract) {
	if caller(cur) != c.Client {
		panic("milestonevault: only the client may do this")
	}
}

func mustFreelancer(cur realm, c *Contract) {
	if caller(cur) != c.Freelancer {
		panic("milestonevault: only the freelancer may do this")
	}
}

// payOut releases escrowed ugnot from this realm to `to`. Callers must
// have already updated state (status, totals) before calling this.
func payOut(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), to, chain.Coins{{Denom: denom, Amount: amount}})
}

// releaseMilestone settles a submitted milestone to the freelancer.
// State changes happen before coins move.
func releaseMilestone(cur realm, c *Contract, m *Milestone, auto bool) {
	m.Status = StatusPaid
	m.AutoPaid = auto
	totalEscrow -= m.Amount
	totalPaid += m.Amount
	paidCount[c.Freelancer]++
	earnedTotal[c.Freelancer] += m.Amount
	payOut(cur, c.Freelancer, m.Amount)
}

// ---------- entry points ----------

// CreateContract opens a contract between the caller (client) and a
// freelancer. reviewDays is how long the client has to approve or
// reject a submitted milestone before AutoRelease unlocks.
func CreateContract(cur realm, freelancer address, title string, reviewDays int) int {
	mustNoCoins(cur)
	client := caller(cur)
	if !freelancer.IsValid() {
		panic("milestonevault: invalid freelancer address")
	}
	if freelancer == client {
		panic("milestonevault: client and freelancer must differ")
	}
	if reviewDays < minReviewDays || reviewDays > maxReviewDays {
		panic("milestonevault: reviewDays must be 1-30")
	}
	c := &Contract{
		ID:         len(contracts) + 1,
		Client:     client,
		Freelancer: freelancer,
		Title:      cleanText(title, 80, "title"),
		ReviewDays: reviewDays,
		CreatedAt:  nowUnix(),
	}
	contracts = append(contracts, c)
	return c.ID
}

// AddMilestone funds a new milestone. Attach exactly `amount` ugnot
// with the call; the coins stay in this realm's escrow.
func AddMilestone(cur realm, contractID int, label string, amount int64) int {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("milestonevault: payable calls must come directly from a user")
	}
	c := mustContract(contractID)
	mustClient(cur, c)
	if len(c.Milestones) >= maxMilestones {
		panic("milestonevault: contract already has the maximum of 8 milestones")
	}
	if amount < minMilestoneUgnot || amount > maxMilestoneUgnot {
		panic("milestonevault: amount out of range (10000 to 1000000000000 ugnot)")
	}
	mustExactPayment(amount)
	c.Milestones = append(c.Milestones, &Milestone{
		Label:  cleanText(label, 80, "label"),
		Amount: amount,
		Status: StatusFunded,
	})
	totalEscrow += amount
	return len(c.Milestones) - 1
}

// SubmitMilestone records the freelancer's deliverable (a link or short
// note) and starts the client's review window.
func SubmitMilestone(cur realm, contractID int, milestoneIdx int, deliverable string) {
	mustNoCoins(cur)
	c := mustContract(contractID)
	mustFreelancer(cur, c)
	m := mustMilestone(c, milestoneIdx)
	if m.Status != StatusFunded {
		panic("milestonevault: milestone is not awaiting submission")
	}
	m.Deliverable = cleanText(deliverable, 200, "deliverable")
	m.SubmittedAt = nowUnix()
	m.Status = StatusSubmitted
}

// ApproveMilestone pays the freelancer for a submitted milestone.
func ApproveMilestone(cur realm, contractID int, milestoneIdx int) {
	mustNoCoins(cur)
	c := mustContract(contractID)
	mustClient(cur, c)
	m := mustMilestone(c, milestoneIdx)
	if m.Status != StatusSubmitted {
		panic("milestonevault: milestone has no submission to approve")
	}
	releaseMilestone(cur, c, m, false)
}

// RejectMilestone sends a submitted milestone back to funded so the
// freelancer can fix and resubmit. The escrow stays locked.
func RejectMilestone(cur realm, contractID int, milestoneIdx int) {
	mustNoCoins(cur)
	c := mustContract(contractID)
	mustClient(cur, c)
	m := mustMilestone(c, milestoneIdx)
	if m.Status != StatusSubmitted {
		panic("milestonevault: milestone has no submission to reject")
	}
	m.Status = StatusFunded
	m.Deliverable = ""
	m.SubmittedAt = 0
	m.Rejections++
}

// AutoRelease pays the freelancer when the review window has lapsed
// with no client decision. Anyone may call it; the money can only go
// to the contract's freelancer.
func AutoRelease(cur realm, contractID int, milestoneIdx int) {
	mustNoCoins(cur)
	c := mustContract(contractID)
	m := mustMilestone(c, milestoneIdx)
	if m.Status != StatusSubmitted {
		panic("milestonevault: milestone has no submission to release")
	}
	deadline := m.SubmittedAt + int64(c.ReviewDays)*secondsPerDay
	if nowUnix() < deadline {
		panic("milestonevault: review window has not lapsed yet")
	}
	releaseMilestone(cur, c, m, true)
}

// CancelMilestone refunds a milestone the freelancer has not submitted
// yet. Once work is submitted, the client must approve, reject, or let
// the review window lapse.
func CancelMilestone(cur realm, contractID int, milestoneIdx int) {
	mustNoCoins(cur)
	c := mustContract(contractID)
	mustClient(cur, c)
	m := mustMilestone(c, milestoneIdx)
	if m.Status != StatusFunded {
		panic("milestonevault: only an unsubmitted milestone can be cancelled")
	}
	m.Status = StatusCancelled
	totalEscrow -= m.Amount
	totalRefund += m.Amount
	payOut(cur, c.Client, m.Amount)
}

// TipFreelancer forwards attached ugnot straight to the contract's
// freelancer as a bonus, recorded on the contract. An OriginSend
// banker can only move this message's own coins, so a tip can never
// touch escrowed milestone funds.
func TipFreelancer(cur realm, contractID int, amount int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("milestonevault: payable calls must come directly from a user")
	}
	c := mustContract(contractID)
	if amount <= 0 || amount > maxMilestoneUgnot {
		panic("milestonevault: tip amount out of range")
	}
	mustExactPayment(amount)
	c.Tips += amount
	banker.NewBanker(banker.BankerTypeOriginSend, cur).SendCoins(
		cur.Address(), c.Freelancer, chain.Coins{{Denom: denom, Amount: amount}})
}

// ---------- read API ----------

// ContractCount returns how many contracts exist.
func ContractCount() int {
	return len(contracts)
}

// GetContract returns a copy of one contract (milestones included).
func GetContract(id int) Contract {
	c := mustContract(id)
	out := *c
	out.Milestones = make([]*Milestone, len(c.Milestones))
	for i, m := range c.Milestones {
		cp := *m
		out.Milestones[i] = &cp
	}
	return out
}

// Stats returns (contracts, escrowUgnot, paidUgnot, refundedUgnot).
func Stats() (int, int64, int64, int64) {
	return len(contracts), totalEscrow, totalPaid, totalRefund
}

// Reputation returns (milestonesPaid, ugnotEarned) for a freelancer.
func Reputation(who address) (int, int64) {
	return paidCount[who], earnedTotal[who]
}

// EscrowBalance is the realm's actual ugnot balance, for solvency
// checks against Stats().escrow.
func EscrowBalance(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoin(cur.Address(), denom)
}
