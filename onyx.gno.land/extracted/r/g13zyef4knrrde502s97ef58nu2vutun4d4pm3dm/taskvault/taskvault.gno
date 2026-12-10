package taskvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl"
	"gno.land/p/nt/ufmt"
)

// BountyStatus represents the lifecycle state of an escrowed task.
type BountyStatus string

const (
	StatusOpen      BountyStatus = "OPEN"
	StatusDisputed  BountyStatus = "DISPUTED"
	StatusCompleted BountyStatus = "COMPLETED"
	StatusCancelled BountyStatus = "CANCELLED"
)

// MinBountyAmount allows small micro-token escrows (0.0001 GNOT = 100 ugnot).
const MinBountyAmount int64 = 100

// Milestone defines a deliverable stage and its escrowed payout amount.
type Milestone struct {
	Index        int
	Title        string
	Amount       int64
	Completed    bool
	SubmissionID uint64
}

// Submission records a participant's proof of work on a specific milestone.
type Submission struct {
	ID           uint64
	MilestoneIdx int
	Builder      address
	ProofURL     string
	Notes        string
	BlockHeight  int64
}

// Dispute tracks an escalated conflict and the arbiter's split resolution.
type Dispute struct {
	RaisedBy        address
	Reason          string
	BlockHeight     int64
	ResolvedBy      address
	ResolutionNote  string
	BuilderAwarded  int64
	CreatorRefunded int64
}

// Bounty stores the complete state of an escrowed task on Gno.land.
type Bounty struct {
	ID              uint64
	Title           string
	Description     string
	Category        string
	Denom           string
	Creator         address
	Arbiter         address
	AssignedBuilder address
	TotalReward     int64
	RemainingAmount int64
	Status          BountyStatus
	Winner          address
	CreatedAt       int64
	Milestones      []Milestone
	Submissions     []Submission
	Dispute         *Dispute
}

// BuilderStats tracks completed tasks and cumulative earnings per participant.
type BuilderStats struct {
	Address       address
	Completed     int
	TotalEarned   int64
	BountiesFixed []uint64
}

var (
	bounties          *avl.Tree // key: zero-padded uint64 ID -> *Bounty
	builderStats      *avl.Tree // key: address.String() -> *BuilderStats
	totalLockedByCoin *avl.Tree // key: denom string -> int64
	totalPaidByCoin   *avl.Tree // key: denom string -> int64
	nextBountyID      uint64
)

func init() {
	bounties = avl.NewTree()
	builderStats = avl.NewTree()
	totalLockedByCoin = avl.NewTree()
	totalPaidByCoin = avl.NewTree()
	nextBountyID = 1
}

// CreateBounty locks sent tokens in escrow across one or more milestones.
// Supports both direct Adena/CLI calls (--send) and cross-realm transfers.
// milestonesSpec format: "Design:2000|Build:3000" (or "" for a single 100% milestone).
func CreateBounty(cur realm, title, description, category, denom, milestonesSpec string, arbiter address) uint64 {
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	denom = strings.TrimSpace(denom)
	if title == "" || description == "" {
		panic("title and description are required")
	}

	realmAddr := runtime.CurrentRealm().Address()
	bnk := banker.NewBanker(banker.BankerTypeReadonly)
	originSent := banker.OriginSend()

	var reward int64
	if len(originSent) > 0 {
		if denom == "" {
			if len(originSent) != 1 {
				panic("attach a single coin denom or specify denom explicitly")
			}
			denom = originSent[0].Denom
		}
		reward = originSent.AmountOf(denom)
		unallocated := bnk.GetCoins(realmAddr).AmountOf(denom) - getCoinTotal(totalLockedByCoin, denom)
		if unallocated < reward {
			panic("realm balance mismatch for sent coins")
		}
	} else {
		if denom == "" {
			denom = "ugnot"
		}
		reward = bnk.GetCoins(realmAddr).AmountOf(denom) - getCoinTotal(totalLockedByCoin, denom)
	}

	if reward < MinBountyAmount {
		panic("reward must be at least 100 micro-units of chosen token")
	}

	milestones := parseMilestones(milestonesSpec, reward)

	caller := runtime.PreviousRealm().Address()
	if arbiter == "" {
		arbiter = caller
	}

	id := nextBountyID
	nextBountyID++

	b := &Bounty{
		ID:              id,
		Title:           title,
		Description:     description,
		Category:        normalizeCategory(category),
		Denom:           denom,
		Creator:         caller,
		Arbiter:         arbiter,
		TotalReward:     reward,
		RemainingAmount: reward,
		Status:          StatusOpen,
		CreatedAt:       runtime.ChainHeight(),
		Milestones:      milestones,
		Submissions:     []Submission{},
	}

	bounties.Set(formatID(id), b)
	addCoinTotal(totalLockedByCoin, denom, reward)
	return id
}

// SubmitWork attaches a participant's proof URL or transaction hash to an open milestone.
func SubmitWork(cur realm, bountyID uint64, milestoneIdx int, proofURL, notes string) uint64 {
	b := mustGetBounty(bountyID)
	if b.Status != StatusOpen {
		panic("bounty is not open for submissions")
	}
	if milestoneIdx < 0 || milestoneIdx >= len(b.Milestones) {
		panic("invalid milestone index")
	}
	if b.Milestones[milestoneIdx].Completed {
		panic("milestone is already completed")
	}

	proofURL = strings.TrimSpace(proofURL)
	if proofURL == "" {
		panic("proofURL is required")
	}

	caller := runtime.PreviousRealm().Address()
	if caller == b.Creator {
		panic("bounty creator cannot submit work to own bounty")
	}
	if b.AssignedBuilder != "" && caller != b.AssignedBuilder {
		panic("bounty is already assigned to another participant")
	}

	subID := uint64(len(b.Submissions) + 1)
	sub := Submission{
		ID:           subID,
		MilestoneIdx: milestoneIdx,
		Builder:      caller,
		ProofURL:     proofURL,
		Notes:        strings.TrimSpace(notes),
		BlockHeight:  runtime.ChainHeight(),
	}
	b.Submissions = append(b.Submissions, sub)
	return subID
}

// ApproveMilestone verifies a submission and releases that milestone's escrowed tokens.
func ApproveMilestone(cur realm, bountyID uint64, submissionID uint64) {
	b := mustGetBounty(bountyID)
	if b.Status != StatusOpen {
		panic("bounty is not open")
	}

	caller := runtime.PreviousRealm().Address()
	if caller != b.Creator {
		panic("only bounty creator can approve milestones")
	}

	chosen := mustGetSubmission(b, submissionID)
	m := &b.Milestones[chosen.MilestoneIdx]
	if m.Completed {
		panic("milestone already paid")
	}
	if b.AssignedBuilder != "" && chosen.Builder != b.AssignedBuilder {
		panic("submission builder does not match assigned builder")
	}

	if b.AssignedBuilder == "" {
		b.AssignedBuilder = chosen.Builder
	}
	m.Completed = true
	m.SubmissionID = chosen.ID

	payout := m.Amount
	b.RemainingAmount -= payout
	addCoinTotal(totalLockedByCoin, b.Denom, -payout)
	addCoinTotal(totalPaidByCoin, b.Denom, payout)

	allDone := b.RemainingAmount == 0
	if allDone {
		b.Status = StatusCompleted
		b.Winner = chosen.Builder
	}
	recordBuilderPayout(chosen.Builder, b.ID, payout, allDone)

	realmAddr := runtime.CurrentRealm().Address()
	bnk := banker.NewBanker(banker.BankerTypeRealmSend)
	bnk.SendCoins(realmAddr, chosen.Builder, coinOf(b.Denom, payout))
}

// RaiseDispute freezes an open bounty for review by the designated arbiter.
func RaiseDispute(cur realm, bountyID uint64, reason string) {
	b := mustGetBounty(bountyID)
	if b.Status != StatusOpen {
		panic("only open bounties can be disputed")
	}
	if b.Arbiter == b.Creator {
		panic("bounty has no independent arbiter")
	}
	if len(b.Submissions) == 0 {
		panic("cannot dispute a bounty with no submissions")
	}

	reason = strings.TrimSpace(reason)
	if reason == "" {
		panic("dispute reason is required")
	}

	caller := runtime.PreviousRealm().Address()
	authorized := caller == b.Creator ||
		(b.AssignedBuilder != "" && caller == b.AssignedBuilder) ||
		(b.AssignedBuilder == "" && hasSubmitted(b, caller))
	if !authorized {
		panic("only creator or participating builder can raise a dispute")
	}

	b.Status = StatusDisputed
	b.Dispute = &Dispute{
		RaisedBy:    caller,
		Reason:      reason,
		BlockHeight: runtime.ChainHeight(),
	}
}

// ResolveDispute lets the arbiter split remaining escrow between participant and creator.
func ResolveDispute(cur realm, bountyID uint64, builderRecipient address, builderShare int64, resolutionNote string) {
	b := mustGetBounty(bountyID)
	if b.Status != StatusDisputed {
		panic("bounty is not in disputed state")
	}

	caller := runtime.PreviousRealm().Address()
	if caller != b.Arbiter {
		panic("only designated arbiter can resolve dispute")
	}
	if builderShare < 0 || builderShare > b.RemainingAmount {
		panic("builderShare out of remaining escrow bounds")
	}

	if builderShare > 0 {
		if builderRecipient == "" {
			panic("builderRecipient required when awarding builder share")
		}
		if b.AssignedBuilder != "" && builderRecipient != b.AssignedBuilder {
			panic("recipient must match assigned builder")
		}
		if b.AssignedBuilder == "" && !hasSubmitted(b, builderRecipient) {
			panic("recipient must be a submitting builder")
		}
	}

	creatorRefund := b.RemainingAmount - builderShare
	b.RemainingAmount = 0
	addCoinTotal(totalLockedByCoin, b.Denom, -(builderShare + creatorRefund))
	addCoinTotal(totalPaidByCoin, b.Denom, builderShare)

	if builderShare > 0 {
		b.Status = StatusCompleted
		b.Winner = builderRecipient
		recordBuilderPayout(builderRecipient, b.ID, builderShare, true)
	} else {
		b.Status = StatusCancelled
	}

	b.Dispute.ResolvedBy = caller
	b.Dispute.ResolutionNote = strings.TrimSpace(resolutionNote)
	b.Dispute.BuilderAwarded = builderShare
	b.Dispute.CreatorRefunded = creatorRefund

	realmAddr := runtime.CurrentRealm().Address()
	bnk := banker.NewBanker(banker.BankerTypeRealmSend)
	if builderShare > 0 {
		bnk.SendCoins(realmAddr, builderRecipient, coinOf(b.Denom, builderShare))
	}
	if creatorRefund > 0 {
		bnk.SendCoins(realmAddr, b.Creator, coinOf(b.Denom, creatorRefund))
	}
}

// CancelBounty refunds 100% of locked tokens if no work has been submitted yet.
func CancelBounty(cur realm, bountyID uint64) {
	b := mustGetBounty(bountyID)
	if b.Status != StatusOpen {
		panic("only open bounties can be cancelled")
	}

	caller := runtime.PreviousRealm().Address()
	if caller != b.Creator {
		panic("only bounty creator can cancel")
	}
	if len(b.Submissions) > 0 {
		panic("cannot cancel bounty with active submissions")
	}

	refund := b.RemainingAmount
	b.RemainingAmount = 0
	b.Status = StatusCancelled
	addCoinTotal(totalLockedByCoin, b.Denom, -refund)

	realmAddr := runtime.CurrentRealm().Address()
	bnk := banker.NewBanker(banker.BankerTypeRealmSend)
	bnk.SendCoins(realmAddr, b.Creator, coinOf(b.Denom, refund))
}

// GetBounty exposes read-only bounty details for external realms and RPC queries.
func GetBounty(id uint64) (title string, denom string, total int64, remaining int64, status string, winner address) {
	b := mustGetBounty(id)
	return b.Title, b.Denom, b.TotalReward, b.RemainingAmount, string(b.Status), b.Winner
}

// Render displays the interactive gnoweb interface and structured Markdown table parsed by the web app.
func Render(path string) string {
	clean := strings.TrimPrefix(path, "/")

	switch {
	case clean == "":
		return renderHome()
	case clean == "builders":
		return renderBuilders()
	case strings.HasPrefix(clean, "bounty/"):
		idStr := strings.TrimPrefix(clean, "bounty/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Invalid Task ID\n\n[← Back to Board](.)"
		}
		return renderBountyDetail(id)
	default:
		return "# 404 — Page Not Found\n\n[← Back to Board](.)"
	}
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# TaskVault — Decentralized Task Escrow\n\n")
	sb.WriteString("Trust-minimized task escrow with user-selected tokens, milestone payouts, and arbiter dispute resolution.\n\n")
	sb.WriteString("[Board](.) | [Participant Leaderboard](:builders) | [+ Post New Task]($help&func=CreateBounty)\n\n")
	sb.WriteString(ufmt.Sprintf("**Total Tasks:** %d\n\n---\n\n", bounties.Size()))

	if bounties.Size() == 0 {
		sb.WriteString("_No tasks posted yet. Click **Post New Task** above or connect Adena Wallet in the web app to fund the first task._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Task | Category | Token | Total Reward | Milestones | Status |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")

	bounties.ReverseIterate("", "", func(key string, value any) bool {
		b := value.(*Bounty)
		done := 0
		for _, m := range b.Milestones {
			if m.Completed {
				done++
			}
		}
		sb.WriteString(ufmt.Sprintf(
			"| #%d | [%s](:bounty/%d) | %s | `%s` | **%s** | %d/%d Paid | `%s` |\n",
			b.ID, b.Title, b.ID, b.Category, b.Denom,
			formatMicroAmount(b.TotalReward, b.Denom), done, len(b.Milestones), string(b.Status),
		))
		return false
	})

	return sb.String()
}

func renderBountyDetail(id uint64) string {
	raw, ok := bounties.Get(formatID(id))
	if !ok {
		return "# Task Not Found\n\n[← Back to Board](..)"
	}
	b := raw.(*Bounty)

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# #%d — %s\n\n", b.ID, b.Title))
	sb.WriteString("[← Back to Board](..) | [Participant Leaderboard](:builders)\n\n")
	sb.WriteString(ufmt.Sprintf("- **Status:** `%s`\n", string(b.Status)))
	sb.WriteString(ufmt.Sprintf("- **Token:** `%s`\n", b.Denom))
	sb.WriteString(ufmt.Sprintf("- **Total Reward:** **%s** (`%d` remaining)\n",
		formatMicroAmount(b.TotalReward, b.Denom), b.RemainingAmount))
	sb.WriteString(ufmt.Sprintf("- **Category:** %s\n", b.Category))
	sb.WriteString(ufmt.Sprintf("- **Creator:** `%s`\n", b.Creator.String()))
	sb.WriteString(ufmt.Sprintf("- **Arbiter:** `%s`\n", b.Arbiter.String()))
	if b.Winner != "" {
		sb.WriteString(ufmt.Sprintf("- **Winner:** `%s`\n", b.Winner.String()))
	}

	sb.WriteString("\n### Instructions\n\n")
	sb.WriteString(b.Description + "\n\n")

	sb.WriteString("### Milestones\n\n")
	sb.WriteString("| # | Deliverable | Payout | State |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- |\n")
	for _, m := range b.Milestones {
		state := "PENDING"
		if m.Completed {
			state = ufmt.Sprintf("PAID (Sub #%d)", m.SubmissionID)
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | **%s** | `%s` |\n",
			m.Index, m.Title, formatMicroAmount(m.Amount, b.Denom), state))
	}
	sb.WriteString("\n")

	if b.Status == StatusOpen {
		sb.WriteString(ufmt.Sprintf(
			"**Actions:** [Submit Work]($help&func=SubmitWork&bountyID=%d) | [Raise Dispute]($help&func=RaiseDispute&bountyID=%d) | [Cancel Task]($help&func=CancelBounty&bountyID=%d)\n\n",
			b.ID, b.ID, b.ID,
		))
	}

	sb.WriteString(ufmt.Sprintf("---\n\n### Submissions (%d)\n\n", len(b.Submissions)))
	if len(b.Submissions) == 0 {
		sb.WriteString("_No submissions yet._\n")
		return sb.String()
	}

	for _, s := range b.Submissions {
		sb.WriteString(ufmt.Sprintf("#### Submission #%d by `%s` (Block %d)\n", s.ID, s.Builder.String(), s.BlockHeight))
		sb.WriteString(ufmt.Sprintf("- **Proof:** %s\n", s.ProofURL))
		if s.Notes != "" {
			sb.WriteString(ufmt.Sprintf("- **Notes:** %s\n", s.Notes))
		}
		if b.Status == StatusOpen && !b.Milestones[s.MilestoneIdx].Completed {
			sb.WriteString(ufmt.Sprintf("- [Approve & Release %s]($help&func=ApproveMilestone&bountyID=%d&submissionID=%d)\n",
				formatMicroAmount(b.Milestones[s.MilestoneIdx].Amount, b.Denom), b.ID, s.ID))
		}
		sb.WriteString("\n")
	}

	return sb.String()
}

func renderBuilders() string {
	var sb strings.Builder
	sb.WriteString("# Participant Leaderboard\n\n")
	sb.WriteString("[← Back to Board](.)\n\n")

	if builderStats.Size() == 0 {
		sb.WriteString("_No rewards disbursed yet._\n")
		return sb.String()
	}

	sb.WriteString("| Participant Address | Tasks Completed | Total Earned (Micro-Units) |\n")
	sb.WriteString("| :--- | :--- | :--- |\n")

	builderStats.Iterate("", "", func(key string, value any) bool {
		st := value.(*BuilderStats)
		sb.WriteString(ufmt.Sprintf("| `%s` | %d | **%d** |\n",
			st.Address.String(), st.Completed, st.TotalEarned))
		return false
	})

	return sb.String()
}

// --- Internal Helper Functions ---

func parseMilestones(spec string, totalReward int64) []Milestone {
	spec = strings.TrimSpace(spec)
	if spec == "" {
		return []Milestone{
			{Index: 0, Title: "Deliverable", Amount: totalReward},
		}
	}

	parts := strings.Split(spec, "|")
	milestones := make([]Milestone, 0, len(parts))
	var sum int64

	for i, part := range parts {
		part = strings.TrimSpace(part)
		sep := strings.LastIndex(part, ":")
		if sep <= 0 || sep == len(part)-1 {
			panic("invalid milestone format; expected Title:amount")
		}
		mTitle := strings.TrimSpace(part[:sep])
		amtStr := strings.TrimSpace(part[sep+1:])
		amt, err := strconv.ParseInt(amtStr, 10, 64)
		if err != nil || amt <= 0 {
			panic("milestone amount must be a positive integer")
		}
		sum += amt
		milestones = append(milestones, Milestone{
			Index:  i,
			Title:  mTitle,
			Amount: amt,
		})
	}

	if sum != totalReward {
		panic("sum of milestone amounts must equal sent reward")
	}
	return milestones
}

func mustGetBounty(id uint64) *Bounty {
	raw, ok := bounties.Get(formatID(id))
	if !ok {
		panic("bounty not found")
	}
	return raw.(*Bounty)
}

func mustGetSubmission(b *Bounty, subID uint64) *Submission {
	for i := range b.Submissions {
		if b.Submissions[i].ID == subID {
			return &b.Submissions[i]
		}
	}
	panic("submission not found")
}

func hasSubmitted(b *Bounty, addr address) bool {
	for _, s := range b.Submissions {
		if s.Builder == addr {
			return true
		}
	}
	return false
}

func formatID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func normalizeCategory(cat string) string {
	c := strings.TrimSpace(cat)
	if c == "" {
		return "General"
	}
	return c
}

func coinOf(denom string, amount int64) chain.Coins {
	return chain.Coins{chain.NewCoin(denom, amount)}
}

func getCoinTotal(tree *avl.Tree, denom string) int64 {
	raw, ok := tree.Get(denom)
	if !ok {
		return 0
	}
	return raw.(int64)
}

func addCoinTotal(tree *avl.Tree, denom string, delta int64) {
	curr := getCoinTotal(tree, denom)
	tree.Set(denom, curr+delta)
}

func recordBuilderPayout(builder address, bountyID uint64, amount int64, bountyFinished bool) {
	key := builder.String()
	raw, ok := builderStats.Get(key)
	if !ok {
		completed := 0
		var fixed []uint64
		if bountyFinished {
			completed = 1
			fixed = []uint64{bountyID}
		}
		builderStats.Set(key, &BuilderStats{
			Address:       builder,
			Completed:     completed,
			TotalEarned:   amount,
			BountiesFixed: fixed,
		})
		return
	}
	stats := raw.(*BuilderStats)
	stats.TotalEarned += amount
	if bountyFinished {
		stats.Completed++
		stats.BountiesFixed = append(stats.BountiesFixed, bountyID)
	}
}

func formatMicroAmount(amount int64, denom string) string {
	if denom == "ugnot" {
		whole := amount / 1_000_000
		frac := (amount % 1_000_000) / 100
		return ufmt.Sprintf("%d ugnot (%d.%04d GNOT)", amount, whole, frac)
	}
	return strconv.FormatInt(amount, 10) + " " + denom
}