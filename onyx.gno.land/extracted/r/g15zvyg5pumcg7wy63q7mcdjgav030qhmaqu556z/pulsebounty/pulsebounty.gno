package pulsebounty

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g15zvyg5pumcg7wy63q7mcdjgav030qhmaqu556z/pulsebounty/scoring"
)

const (
	// Denom is the native coin escrowed by PulseBounty.
	Denom = "ugnot"
	// MinBountyUGNOT is the minimum bounty escrow (0.01 GNOT = 10,000 ugnot).
	MinBountyUGNOT int64 = 10_000
	// MinDeadlineBlocks is the minimum duration in blocks for a bounty.
	MinDeadlineBlocks int64 = 10
	// MaxDeadlineBlocks caps bounty duration (~1 year at 2s/block).
	MaxDeadlineBlocks int64 = 15_768_000
	// MaxDescriptionLen caps bounty descriptions.
	MaxDescriptionLen = 1000
	// MaxSummaryLen caps submission summaries.
	MaxSummaryLen = 500
)

// BountyStatus represents the lifecycle state of a bounty.
type BountyStatus string

const (
	StatusOpen      BountyStatus = "OPEN"
	StatusAwarded   BountyStatus = "AWARDED"
	StatusCancelled BountyStatus = "CANCELLED"
)

// Bounty represents an on-chain escrowed task.
type Bounty struct {
	ID              uint64
	Sponsor         address
	Title           string
	Description     string
	Category        string
	RewardUGNOT     int64
	CreatedHeight   int64
	DeadlineHeight  int64
	Status          BountyStatus
	Winner          address
	WinningSubID    uint64
	SubmissionIDs   []uint64
	CoFunderCount   int
}

// Submission represents a builder's work submission against a bounty.
type Submission struct {
	ID            uint64
	BountyID      uint64
	Builder       address
	ProofURL      string
	Summary       string
	CreatedHeight int64
	Accepted      bool
}

// BuilderProfile tracks a builder's on-chain delivery history.
type BuilderProfile struct {
	Address          address
	Wins             int
	Submissions      int
	TotalEarnedUGNOT int64
}

var (
	nextBountyID     uint64 = 1
	nextSubmissionID uint64 = 1

	bounties     = make(map[uint64]*Bounty)
	bountyOrder  []uint64
	submissions  = make(map[uint64]*Submission)
	profiles     = make(map[address]*BuilderProfile)
	builderOrder []address

	totalEscrowedUGNOT int64
	totalPaidUGNOT     int64
	openCount          int
	awardedCount       int
)

// CreateBounty creates a new bounty and locks the attached ugnot in realm escrow.
// Requires a direct user call (MsgCall) to prevent OriginSend phishing.
func CreateBounty(cur realm, title, description, category string, deadlineBlocks int64) uint64 {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("pulsebounty: direct user call required")
	}

	if err := scoring.ValidateTitle(title); err != nil {
		panic("pulsebounty: " + err.Error())
	}
	desc := strings.TrimSpace(description)
	if len(desc) == 0 || len(desc) > MaxDescriptionLen {
		panic("pulsebounty: description must be 1..1000 characters")
	}
	cat := normalizeCategory(category)

	if deadlineBlocks < MinDeadlineBlocks || deadlineBlocks > MaxDeadlineBlocks {
		panic("pulsebounty: deadlineBlocks out of allowed range")
	}

	sent := unsafe.OriginSend().AmountOf(Denom)
	if sent < MinBountyUGNOT {
		panic("pulsebounty: minimum escrow is " + scoring.FormatUGNOT(MinBountyUGNOT))
	}

	// Defense-in-depth: verify realm balance covers existing escrow + new deposit.
	realmBal := banker.NewReadonlyBanker().GetCoin(cur.Address(), Denom)
	if realmBal < totalEscrowedUGNOT+sent {
		panic("pulsebounty: insufficient realm escrow balance")
	}

	sponsor := cur.Previous().Address()
	nowHeight := runtime.ChainHeight()

	id := nextBountyID
	nextBountyID++

	b := &Bounty{
		ID:             id,
		Sponsor:        sponsor,
		Title:          strings.TrimSpace(title),
		Description:    desc,
		Category:       cat,
		RewardUGNOT:    sent,
		CreatedHeight:  nowHeight,
		DeadlineHeight: nowHeight + deadlineBlocks,
		Status:         StatusOpen,
	}

	bounties[id] = b
	bountyOrder = append(bountyOrder, id)
	totalEscrowedUGNOT += sent
	openCount++

	chain.Emit(
		"BountyCreated",
		"bounty_id", strconv.FormatUint(id, 10),
		"sponsor", sponsor.String(),
		"category", cat,
		"reward_ugnot", strconv.FormatInt(sent, 10),
		"deadline_height", strconv.FormatInt(b.DeadlineHeight, 10),
	)

	return id
}

// TopUpBounty allows any user to co-fund an open bounty by attaching additional ugnot.
func TopUpBounty(cur realm, bountyID uint64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("pulsebounty: direct user call required")
	}

	b, ok := bounties[bountyID]
	if !ok {
		panic("pulsebounty: bounty not found")
	}
	if b.Status != StatusOpen {
		panic("pulsebounty: can only top up OPEN bounties")
	}

	sent := unsafe.OriginSend().AmountOf(Denom)
	if sent < MinBountyUGNOT {
		panic("pulsebounty: minimum top-up is " + scoring.FormatUGNOT(MinBountyUGNOT))
	}

	realmBal := banker.NewReadonlyBanker().GetCoin(cur.Address(), Denom)
	if realmBal < totalEscrowedUGNOT+sent {
		panic("pulsebounty: insufficient realm escrow balance")
	}

	b.RewardUGNOT += sent
	b.CoFunderCount++
	totalEscrowedUGNOT += sent

	chain.Emit(
		"BountyToppedUp",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"funder", cur.Previous().Address().String(),
		"added_ugnot", strconv.FormatInt(sent, 10),
		"new_reward_ugnot", strconv.FormatInt(b.RewardUGNOT, 10),
	)
}

// SubmitWork submits verifiable work (GitHub PR, gno.land realm URL, etc.) to an OPEN bounty.
func SubmitWork(cur realm, bountyID uint64, proofURL, summary string) uint64 {
	b, ok := bounties[bountyID]
	if !ok {
		panic("pulsebounty: bounty not found")
	}
	if b.Status != StatusOpen {
		panic("pulsebounty: bounty is not open")
	}
	if runtime.ChainHeight() > b.DeadlineHeight {
		panic("pulsebounty: bounty deadline has passed")
	}

	if err := scoring.ValidateProofURL(proofURL); err != nil {
		panic("pulsebounty: " + err.Error())
	}
	cleanSummary := strings.TrimSpace(summary)
	if len(cleanSummary) == 0 || len(cleanSummary) > MaxSummaryLen {
		panic("pulsebounty: summary must be 1..500 characters")
	}

	builder := cur.Previous().Address()
	if builder == b.Sponsor {
		panic("pulsebounty: sponsor cannot submit to their own bounty")
	}

	subID := nextSubmissionID
	nextSubmissionID++

	sub := &Submission{
		ID:            subID,
		BountyID:      bountyID,
		Builder:       builder,
		ProofURL:      strings.TrimSpace(proofURL),
		Summary:       cleanSummary,
		CreatedHeight: runtime.ChainHeight(),
	}

	submissions[subID] = sub
	b.SubmissionIDs = append(b.SubmissionIDs, subID)

	prof := getOrCreateProfile(builder)
	prof.Submissions++

	chain.Emit(
		"SubmissionCreated",
		"submission_id", strconv.FormatUint(subID, 10),
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"builder", builder.String(),
		"proof_url", sub.ProofURL,
	)

	return subID
}

// AwardBounty releases the escrowed ugnot to the winning submission's builder.
// Only the original bounty sponsor can invoke AwardBounty.
func AwardBounty(cur realm, bountyID, submissionID uint64) {
	b, ok := bounties[bountyID]
	if !ok {
		panic("pulsebounty: bounty not found")
	}
	if b.Status != StatusOpen {
		panic("pulsebounty: bounty is not open")
	}

	caller := cur.Previous().Address()
	if caller != b.Sponsor {
		panic("pulsebounty: only the bounty sponsor can award")
	}

	sub, ok := submissions[submissionID]
	if !ok || sub.BountyID != bountyID {
		panic("pulsebounty: submission does not belong to this bounty")
	}

	// Checks-Effects-Interactions: mutate state before transferring coins.
	payout := b.RewardUGNOT
	b.Status = StatusAwarded
	b.Winner = sub.Builder
	b.WinningSubID = sub.ID
	sub.Accepted = true

	totalEscrowedUGNOT -= payout
	totalPaidUGNOT += payout
	openCount--
	awardedCount++

	prof := getOrCreateProfile(sub.Builder)
	prof.Wins++
	prof.TotalEarnedUGNOT += payout

	// Mint ephemeral realm banker and release escrow to winner.
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), sub.Builder, chain.NewCoins(chain.NewCoin(Denom, payout)))

	chain.Emit(
		"BountyAwarded",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"submission_id", strconv.FormatUint(sub.ID, 10),
		"winner", sub.Builder.String(),
		"payout_ugnot", strconv.FormatInt(payout, 10),
	)
}

// CancelExpiredBounty refunds the escrowed ugnot back to the sponsor once the deadline passes
// without an awarded winner.
func CancelExpiredBounty(cur realm, bountyID uint64) {
	b, ok := bounties[bountyID]
	if !ok {
		panic("pulsebounty: bounty not found")
	}
	if b.Status != StatusOpen {
		panic("pulsebounty: bounty is not open")
	}

	caller := cur.Previous().Address()
	if caller != b.Sponsor {
		panic("pulsebounty: only the bounty sponsor can cancel")
	}
	if runtime.ChainHeight() <= b.DeadlineHeight {
		panic("pulsebounty: cannot cancel before deadline height")
	}

	refund := b.RewardUGNOT
	b.Status = StatusCancelled
	totalEscrowedUGNOT -= refund
	openCount--

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), b.Sponsor, chain.NewCoins(chain.NewCoin(Denom, refund)))

	chain.Emit(
		"BountyCancelled",
		"bounty_id", strconv.FormatUint(bountyID, 10),
		"sponsor", b.Sponsor.String(),
		"refund_ugnot", strconv.FormatInt(refund, 10),
	)
}

// GetBounty returns a copy of a bounty by ID (read-only).
func GetBounty(bountyID uint64) (Bounty, bool) {
	b, ok := bounties[bountyID]
	if !ok {
		return Bounty{}, false
	}
	return *b, true
}

// GetBuilderScore returns a builder's reputation score and tier (read-only).
func GetBuilderScore(addr address) (int64, string) {
	prof, ok := profiles[addr]
	if !ok {
		return 0, scoring.RankTier(0)
	}
	score := scoring.ReputationScore(prof.Wins, prof.Submissions, prof.TotalEarnedUGNOT)
	return score, scoring.RankTier(score)
}

// GetProtocolStats returns (totalEscrowed, totalPaid, openBounties, awardedBounties, builderCount).
func GetProtocolStats() (int64, int64, int, int, int) {
	return totalEscrowedUGNOT, totalPaidUGNOT, openCount, awardedCount, len(builderOrder)
}

func getOrCreateProfile(addr address) *BuilderProfile {
	if prof, ok := profiles[addr]; ok {
		return prof
	}
	prof := &BuilderProfile{Address: addr}
	profiles[addr] = prof
	builderOrder = append(builderOrder, addr)
	return prof
}

func normalizeCategory(raw string) string {
	c := strings.ToLower(strings.TrimSpace(raw))
	switch c {
	case "realm", "package", "tooling", "audit", "docs", "frontend":
		return c
	default:
		return "general"
	}
}
